import Foundation

enum RoktDownloadOptions: CaseIterable {
    case removePreviousFile
    case createIntermediateDirectories
}

// Protocol to hide implementation details
protocol HTTPClientAdapter {
    /// - Parameter timeout: seconds. Callers holding a millisecond-based config value, such as the
    ///   client timeout from init, must convert before calling.
    func updateTimeout(timeout: Double)

    @discardableResult
    func startRequestWith(
        urlAddress: String,
        method: RoktHTTPMethod,
        parameters: RoktHTTPParameters?,
        parameterArray: RoktHTTPParameterArray?,
        headers: RoktHTTPHeaders?,
        onRequestStart: (() -> Void)?,
        requestTimeout: TimeInterval?,
        completionQueue: DispatchQueue,
        completionHandler: ((RoktHTTPRequestResult) -> Void)?
    ) -> URLRequest?

    func downloadFile(
        source urlAddress: String,
        destinationURL: URL,
        options: [RoktDownloadOptions],
        parameters: RoktHTTPParameters?,
        headers: RoktHTTPHeaders?,
        requestTimeout: TimeInterval?,
        completionQueue: DispatchQueue,
        completionHandler: ((RoktDownloadResult) -> Void)?
    )
}

internal final class RoktHTTPClient: HTTPClientAdapter {

    enum RoktDownloadError: Error {
        case downloadLocationError(RoktDownloadLocationError)
        case downloadFailed(error: Error)
    }

    enum RoktDownloadLocationError: Error {
        case temporaryURLMissing
        case targetDirectoryInvalid(error: Error)
    }

    enum RoktHTTPClientError: Error {
        case responseSerializationError(RoktResponseSerializationError)

        case requestInvalid

        case cannotCastToHTTPResponse

        case responseSerializationFailed(reason: RoktResponseSerializationError)

        case unacceptableStatusCode(code: Int)
    }

    enum RoktResponseSerializationError: Error {
        case inputDataMissing
        case serializationFailed(error: Error)
    }

    private let acceptableStatusCodes = Array(200..<300)
    private let emptyDataStatusCodes: Set<Int> = [204, 205]
    private let makeAPISession: (URLSessionConfiguration) -> URLSession

    private static let maxCustomTimeoutSessions = 8

    private(set) var session: URLSession = .shared
    // Serialises `session` and `customTimeoutSessions`.
    private let sessionLock = NSLock()
    // Per-timeout API sessions keyed by timeout in seconds, guarded by `sessionLock`.
    // Keeps per-request `timeoutIntervalForResource` aligned with `requestTimeout`
    // without mutating the shared `session` on the request hot path.
    private var customTimeoutSessions: [TimeInterval: URLSession] = [:]
    private var customTimeoutSessionOrder: [TimeInterval] = []
    private(set) var downloadSession: URLSession = .shared
    private(set) var encoders: [RoktHTTPParameterEncoder] = []

    /// How long a download may sit without receiving data before it is abandoned. This, rather
    /// than a cap on the total transfer, is what should fail a download: a large file on a slow
    /// connection is still making progress, whereas one receiving nothing is not.
    static let downloadIdleTimeoutSeconds: TimeInterval = 30

    /// Ceiling on an entire download. Deliberately far larger than the API client timeout: it
    /// exists to stop a pathological trickle running forever, not to bound a healthy transfer.
    static let downloadResourceTimeoutSeconds: TimeInterval = 300

    init(
        sessionConfiguration: URLSessionConfiguration = .default,
        encoders: [RoktHTTPParameterEncoder] = [RoktHTTPURLEncoder(), RoktHTTPBodyEncoder()],
        makeAPISession: @escaping (URLSessionConfiguration) -> URLSession = { URLSession(configuration: $0) }
    ) {
        let configuration = (sessionConfiguration.copy() as? URLSessionConfiguration) ?? sessionConfiguration
        Self.disableCookieHandling(on: configuration)
        self.makeAPISession = makeAPISession
        self.session = makeAPISession(configuration)
        self.downloadSession = URLSession(
            configuration: Self.downloadConfiguration(from: configuration)
        )

        self.encoders = encoders
    }

    /// `timeoutIntervalForResource` caps a whole transfer rather than idle time, so applying
    /// the API client timeout to it cancels any download that cannot finish inside that
    /// budget no matter how healthy the connection is. Font files are orders of magnitude
    /// larger than API payloads, so downloads get their own session bounded by idle time.
    ///
    /// Both intervals are set explicitly rather than inherited: the incoming configuration is
    /// sized for API calls, so leaving either in place would silently reimpose an API-shaped
    /// budget on file transfers. Everything else is copied so injected protocol classes and
    /// cache policy still apply.
    private static func downloadConfiguration(
        from configuration: URLSessionConfiguration
    ) -> URLSessionConfiguration {
        let downloadConfiguration = (configuration.copy() as? URLSessionConfiguration) ?? configuration
        downloadConfiguration.timeoutIntervalForRequest = downloadIdleTimeoutSeconds
        downloadConfiguration.timeoutIntervalForResource = downloadResourceTimeoutSeconds
        disableCookieHandling(on: downloadConfiguration)

        return downloadConfiguration
    }

    // Match Android behaviour: the SDK does not store or send cookies.
    private static func disableCookieHandling(on configuration: URLSessionConfiguration) {
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
    }

    /// Applies to API requests only. Downloads keep their own budget, since the client timeout
    /// is sized for small JSON payloads and would cancel large files mid-transfer.
    ///
    /// - Parameter timeout: seconds.
    func updateTimeout(timeout: Double) {
        sessionLock.lock()
        defer { sessionLock.unlock() }

        let currentConfiguration = session.configuration
        if currentConfiguration.timeoutIntervalForRequest == timeout,
           currentConfiguration.timeoutIntervalForResource == timeout {
            return
        }

        currentConfiguration.timeoutIntervalForRequest = timeout
        currentConfiguration.timeoutIntervalForResource = timeout
        Self.disableCookieHandling(on: currentConfiguration)

        let previousSession = session
        session = makeAPISession(currentConfiguration)
        previousSession.finishTasksAndInvalidate()
    }

    // Runs `body` under the lock; callers create and resume the task inside, binding it
    // to a live session rather than a reference used after a concurrent swap.
    private func withSession<T>(
        forRequestTimeout requestTimeout: TimeInterval? = nil,
        _ body: (URLSession) -> T
    ) -> T {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        guard let requestTimeout, requestTimeout.isFinite, requestTimeout > 0 else {
            return body(session)
        }
        let currentConfiguration = session.configuration
        if currentConfiguration.timeoutIntervalForRequest == requestTimeout,
           currentConfiguration.timeoutIntervalForResource == requestTimeout {
            return body(session)
        }
        if let existing = customTimeoutSessions[requestTimeout] {
            return body(existing)
        }
        let customConfiguration = (currentConfiguration.copy() as? URLSessionConfiguration) ?? currentConfiguration
        customConfiguration.timeoutIntervalForRequest = requestTimeout
        customConfiguration.timeoutIntervalForResource = requestTimeout
        Self.disableCookieHandling(on: customConfiguration)
        let customSession = makeAPISession(customConfiguration)
        if customTimeoutSessionOrder.count >= Self.maxCustomTimeoutSessions,
           let evictedTimeout = customTimeoutSessionOrder.first {
            customTimeoutSessionOrder.removeFirst()
            let evictedSession = customTimeoutSessions.removeValue(forKey: evictedTimeout)
            evictedSession?.finishTasksAndInvalidate()
        }
        customTimeoutSessions[requestTimeout] = customSession
        customTimeoutSessionOrder.append(requestTimeout)
        return body(customSession)
    }

    @discardableResult
    func startRequestWith(
        urlAddress: String,
        method: RoktHTTPMethod,
        parameters: RoktHTTPParameters? = nil,
        parameterArray: RoktHTTPParameterArray? = nil,
        headers: RoktHTTPHeaders? = nil,
        onRequestStart: (() -> Void)? = nil,
        requestTimeout: TimeInterval? = nil,
        completionQueue: DispatchQueue = .main,
        completionHandler: ((RoktHTTPRequestResult) -> Void)? = nil
    ) -> URLRequest? {
        guard let request = createURLRequestWith(
            urlAddress: urlAddress,
            method: method,
            parameters: parameters,
            parameterArray: parameterArray,
            headers: headers,
            requestTimeout: requestTimeout
        ) else {
            let requestResult = RoktHTTPRequestResult(
                httpURLResponse: nil,
                responseData: nil,
                responseError: nil,
                jsonSerialisedResponseData: .failure(RoktHTTPClientError.requestInvalid)
            )

            completionQueue.async { completionHandler?(requestResult) }

            return nil
        }

        onRequestStart?()
        withSession(forRequestTimeout: requestTimeout) { session in
            session.dataTask(with: request) { [weak self] (data, response, error) in
                guard let self else { return }

                let anyJSONSerialisationResult = self.serializeAsJSON(
                    data: data,
                    response: response,
                    error: error
                )

                let requestResult = RoktHTTPRequestResult(
                    httpURLResponse: response as? HTTPURLResponse,
                    responseData: data,
                    responseError: error,
                    jsonSerialisedResponseData: anyJSONSerialisationResult
                )

                completionQueue.async { completionHandler?(requestResult) }
            }.resume()
        }

        return request
    }

    private func createURLRequestWith(
        urlAddress: String,
        method: RoktHTTPMethod,
        parameters: RoktHTTPParameters? = nil,
        parameterArray: RoktHTTPParameterArray? = nil,
        headers: RoktHTTPHeaders? = nil,
        requestTimeout: TimeInterval? = nil
    ) -> URLRequest? {
        guard var components = URLComponents(string: urlAddress) else { return nil }

        if let urlEncoder = encoders.first(where: { $0.id == String(describing: RoktHTTPURLEncoder.self) }),
           let encodedComponents = urlEncoder.encode(
               parameterEncodable: components,
               parameters: parameters,
               parameterArray: parameterArray,
               httpMethod: method
           ) as? URLComponents {
            components = encodedComponents
        }

        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)

        request.httpMethod = method.asURLHTTPMethod

        if let customTimeout = requestTimeout, customTimeout.isFinite, customTimeout > 0 {
            request.timeoutInterval = customTimeout
        }

        headers?.forEach { (headerKey, headerValue) in
            request.setValue(headerValue, forHTTPHeaderField: headerKey)
        }

        if let jsonBodyEncoder = encoders.first(where: { $0.id == String(describing: RoktHTTPBodyEncoder.self) }),
           let encodedRequest = jsonBodyEncoder.encode(
               parameterEncodable: request,
               parameters: parameters,
               parameterArray: parameterArray,
               httpMethod: method
           ) as? URLRequest {
            request = encodedRequest
        }

        // Session config already disables cookies; this keeps a replacement URLRequest
        // from the body encoder from restoring URLSession's default cookie handling.
        request.httpShouldHandleCookies = false

        return request
    }

    private func serializeAsJSON(
        data: Data?,
        response: URLResponse?,
        error: Error?,
        options: JSONSerialization.ReadingOptions = .allowFragments
    ) -> Swift.Result<Any, Error> {
        guard error == nil else { return .failure(error!) }

        guard let response,
              let httpURLResponse = response as? HTTPURLResponse
        else { return .failure(RoktHTTPClientError.cannotCastToHTTPResponse) }

        if !acceptableStatusCodes.contains(httpURLResponse.statusCode) {
            return .failure(RoktHTTPClientError.unacceptableStatusCode(code: httpURLResponse.statusCode))
        }

        if emptyDataStatusCodes.contains(httpURLResponse.statusCode) {
            return .success(NSNull())
        }

        guard let data, !data.isEmpty
        else {
            return .failure(RoktHTTPClientError.responseSerializationFailed(reason: .inputDataMissing))
        }

        do {
            let anyJSON = try JSONSerialization.jsonObject(with: data, options: options)
            return .success(anyJSON)
        } catch {
            return .failure(RoktHTTPClientError.responseSerializationError(
                RoktHTTPClient.RoktResponseSerializationError.serializationFailed(error: error)
            ))
        }
    }

    deinit {
        session.finishTasksAndInvalidate()
        for customSession in customTimeoutSessions.values {
            customSession.finishTasksAndInvalidate()
        }
        downloadSession.finishTasksAndInvalidate()
    }
}

// MARK: - File download

extension RoktHTTPClient {
    func downloadFile(
        source urlAddress: String,
        destinationURL: URL,
        options: [RoktDownloadOptions] = RoktDownloadOptions.allCases,
        parameters: RoktHTTPParameters? = nil,
        headers: RoktHTTPHeaders? = nil,
        requestTimeout: TimeInterval? = nil,
        completionQueue: DispatchQueue = .main,
        completionHandler: ((RoktDownloadResult) -> Void)? = nil
    ) {

        func sendDownloadResultCallback(downloadResponse: URLResponse? = nil,
                                        downloadedFileLocalURL: URL? = nil,
                                        downloadError: Error? = nil) {
            completionQueue.async {
                completionHandler?(RoktDownloadResult(
                    httpURLResponse: downloadResponse as? HTTPURLResponse,
                    downloadedFileLocalURL: downloadedFileLocalURL,
                    downloadError: downloadError
                ))
            }
        }

        guard let downloadRequest = createURLRequestWith(
            urlAddress: urlAddress,
            method: .get,
            parameters: parameters,
            headers: headers,
            requestTimeout: requestTimeout
        ) else {

            sendDownloadResultCallback(downloadResponse: nil, downloadedFileLocalURL: nil,
                                       downloadError: RoktHTTPClientError.requestInvalid)
            return
        }

        downloadSession.downloadTask(with: downloadRequest) { [weak self] temporaryURL, downloadResponse, downloadError in
            guard let self else { return }

            if let downloadError {

                sendDownloadResultCallback(downloadResponse: downloadResponse, downloadedFileLocalURL: nil,
                                           downloadError: RoktDownloadError.downloadFailed(error: downloadError))

                return
            }

            if let downloadResponseStatusCode = (downloadResponse as? HTTPURLResponse)?.statusCode,
               !self.acceptableStatusCodes.contains(downloadResponseStatusCode) {

                sendDownloadResultCallback(
                    downloadResponse: downloadResponse, downloadedFileLocalURL: nil,
                    downloadError: RoktHTTPClientError.unacceptableStatusCode(code: downloadResponseStatusCode)
                )

                return
            }

            guard let temporaryURL else {

                sendDownloadResultCallback(
                    downloadResponse: downloadResponse, downloadedFileLocalURL: nil,
                    downloadError: RoktDownloadError.downloadLocationError(
                        RoktDownloadLocationError.temporaryURLMissing
                    )
                )

                return
            }

            saveFileToDestination(temporaryURL: temporaryURL,
                                  destinationURL: destinationURL,
                                  downloadResultCallback: sendDownloadResultCallback,
                                  downloadResponse: downloadResponse)
        }
        .resume()
    }

    private func saveFileToDestination(
        temporaryURL: URL,
        destinationURL: URL,
        options: [RoktDownloadOptions] = RoktDownloadOptions.allCases,
        downloadResultCallback: (URLResponse?, URL?, Error?) -> Void,
        downloadResponse: URLResponse?
    ) {
        do {
            if options.contains(.removePreviousFile), FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }

            if options.contains(.createIntermediateDirectories) {
                let directory = destinationURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }

            try FileManager.default.moveItem(at: temporaryURL, to: destinationURL)

            downloadResultCallback(downloadResponse, destinationURL, nil)

        } catch {
            downloadResultCallback(downloadResponse, nil,
                                   RoktDownloadError.downloadLocationError(
                                       RoktDownloadLocationError.targetDirectoryInvalid(error: error)
                                   ))
        }
    }
}
