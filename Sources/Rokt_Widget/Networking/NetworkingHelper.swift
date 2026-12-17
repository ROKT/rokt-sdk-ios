import UIKit
internal import RoktUXHelper

typealias ResponseHeaders = [AnyHashable: Any]

/// Networking helper class that makes HTTP requests
class NetworkingHelper {
    private static let apiErrorComment = "API error: No response"
    private static let noResponseMessage = "No response from API"
    private static let emptyResponseMessage = "Empty response from API"
    private static let networkErrorComment = "Network connection error"
    private static let unauthorizedComment = "Unauthorized"
    private static let apiResponseComment = "API response"
    private static let bundleShortVersionKey = "CFBundleShortVersionString"
    private static let arrayResponseKey = "array"

    static let shared = NetworkingHelper()

    internal var httpClient: HTTPClientAdapter!
    internal var mParticleKitDetails: MParticleKitDetails?
    internal var mParticleWrapperSdkVersion: String?

    private init() {
        self.httpClient = createHTTPClient()
    }

    private func createHTTPClient(timeout: Double = 7) -> RoktHTTPClient {
        let configuration = URLSessionConfiguration.default

        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData

        return RoktHTTPClient(sessionConfiguration: configuration)
    }

    class func updateTimeout(timeout: Double) {
        shared.httpClient.updateTimeout(timeout: timeout)
    }

    class func updateMParticleKitDetails(mParticleKitDetails: MParticleKitDetails) {
        shared.mParticleKitDetails = mParticleKitDetails
    }

    class func updateMParticleWrapperSdkVersion(_ wrapperSdkVersion: String?) {
        shared.mParticleWrapperSdkVersion = sanitizedHeaderValue(wrapperSdkVersion)
    }

    private static let maxVersionHeaderLength = 64

    // Wrapper versions come from host code; a control character or newline would make URLSession drop the request.
    class internal func sanitizedHeaderValue(_ value: String?) -> String? {
        guard let value else { return nil }
        let printable = value.unicodeScalars.filter { $0.isASCII && $0.value >= 0x20 && $0.value < 0x7F }
        let trimmed = String(String.UnicodeScalarView(printable))
            .trimmingCharacters(in: .whitespaces)
            .prefix(maxVersionHeaderLength)
        return trimmed.isEmpty ? nil : String(trimmed)
    }

    /// Versions of everything in the integration chain: the UX helper always, and the mParticle SDK, kit and
    /// wrapper versions only when Rokt is loaded through the mParticle kit.
    class internal func versionHeaders() -> [String: String] {
        var headers: [String: String] = [RoktHeaderKeys.uxHelperVersion: RoktUX.version]
        guard let mParticleKitDetails = shared.mParticleKitDetails else { return headers }

        headers[RoktHeaderKeys.mParticleSdkVersion] = mParticleKitDetails.sdkVersion
        headers[RoktHeaderKeys.mParticleKitVersion] = mParticleKitDetails.kitVersion
        if let wrapperSdkVersion = shared.mParticleWrapperSdkVersion {
            headers[RoktHeaderKeys.mParticleWrapperSdkVersion] = wrapperSdkVersion
        }
        return headers
    }

    class func performPost(url: String,
                           body: [String: Any]?,
                           headers: [String: String]? = nil,
                           onRequestStart: (() -> Void)? = nil,
                           success: ((NSDictionary, Data?, ResponseHeaders?) -> Void)? = nil,
                           failure: ((Error, Int?, String) -> Void)? = nil,
                           retryCount: Int = 0,
                           allowRetry: Bool = true) {
        guard let resolvedClient = shared.httpClient as? RoktHTTPClient else { return }

        resolvedClient.startRequestWith(
            urlAddress: url,
            method: .post,
            parameters: body,
            parameterArray: nil,
            headers: getCommonHeaders(headers),
            onRequestStart: onRequestStart,
            completionHandler: { requestResult in
                processHTTPRequestResult(httpResult: requestResult,
                                         success: success) { error, errorCode, errorReponse in
                    if allowRetry && retriableResponse(error: error, code: errorCode) && retryCount < maxRetries {
                        performPost(url: url,
                                    body: body,
                                    headers: headers,
                                    onRequestStart: onRequestStart,
                                    success: success,
                                    failure: failure,
                                    retryCount: retryCount + 1,
                                    allowRetry: allowRetry)
                    } else {
                        failure?(error, errorCode, errorReponse)
                    }
                }
            }
        )
    }

    // This path retries in place almost immediately, so it comes back for a timeout only.
    // Widening it to the rest of the transient set is a `.transient` policy away, but that
    // is a behaviour change for font downloads and should be decided on its own.
    class internal func retriableResponse(error: Error, code: Int?) -> Bool {
        NetworkRetryRules.isTransientTransportFailure(error, policy: .timeoutOnly)
            || isRetryableStatusCode(code)
    }

    class func isRetryableStatusCode(_ code: Int?) -> Bool {
        guard let c = code, let statusCode = HTTPStatusCode(rawValue: c) else {
            return false
        }

        switch statusCode {
        case .internalServerError, .badGateway, .serverNotAvailable:
            return true
        default:
            return false
        }
    }

    class internal func getCommonHeaders(_ headers: [String: String]?) -> [String: String] {
        let osType = "iOS"

        var headersDict = [String: String]()
        if let existingHeaders = headers {
            for (key, value) in existingHeaders {
                headersDict.updateValue(value, forKey: key)
            }
        }

        for (key, value) in versionHeaders() {
            headersDict.updateValue(value, forKey: key)
        }

        headersDict.updateValue(HTTPHeader.Value.applicationJSON, forKey: HTTPHeader.accept)
        headersDict.updateValue(HTTPHeader.Value.applicationJSON, forKey: HTTPHeader.contentType)
        headersDict.updateValue(libraryVersion, forKey: RoktHeaderKeys.sdkVersion)
        headersDict.updateValue(osType, forKey: RoktHeaderKeys.osType)
        headersDict.updateValue(UIDevice.current.systemVersion, forKey: RoktHeaderKeys.osVersion)
        headersDict.updateValue(UIDevice.modelName, forKey: RoktHeaderKeys.deviceModel)
        headersDict.updateValue(Bundle.main.bundleIdentifier!, forKey: RoktHeaderKeys.packageName)
        headersDict.updateValue(Locale.current.identifier, forKey: RoktHeaderKeys.uiLocale)

        if let version = Bundle.main.infoDictionary?[bundleShortVersionKey] as? String {
            headersDict.updateValue(version, forKey: RoktHeaderKeys.packageVersion)
        }

        return headersDict
    }

    // Device and app context headers; sdk_version travels in the request body.
    class internal func txnDeviceHeaders() -> [String: String] {
        var headers = [String: String]()
        headers[RoktHeaderKeys.osType] = "iOS"
        headers[RoktHeaderKeys.osVersion] = UIDevice.current.systemVersion
        headers[RoktHeaderKeys.deviceModel] = UIDevice.modelName
        if let bundleIdentifier = Bundle.main.bundleIdentifier {
            headers[RoktHeaderKeys.packageName] = bundleIdentifier
        }
        headers[RoktHeaderKeys.uiLocale] = Locale.current.identifier
        if let version = Bundle.main.infoDictionary?[bundleShortVersionKey] as? String {
            headers[RoktHeaderKeys.packageVersion] = version
        }
        headers[RoktHeaderKeys.sdkFrameworkType] = Rokt.shared.roktImplementation.frameworkType.toString
        headers.merge(versionHeaders()) { _, version in version }
        return headers
    }

    // Gets the response dictionary from the response and calls the appropiate callback
    class private func processHTTPRequestResult(
        httpResult: RoktHTTPRequestResult,
        success: ((NSDictionary, Data?, (ResponseHeaders?)) -> Void)?,
        failure: ((Error, Int?, String) -> Void)?
    ) {
        switch httpResult.jsonSerialisedResponseData {
        case .success(let resultAny):
            var dict = [:] as NSDictionary

            if let responseDict = resultAny as? NSDictionary {
                dict = responseDict
            } else if let array = resultAny as? NSArray {
                dict = [arrayResponseKey: array]
            }

            success?(dict, httpResult.responseData, httpResult.httpURLResponse?.allHeaderFields)
        case .failure(let error):
            if let statusCode = httpResult.httpURLResponse?.statusCode {
                if statusCode == NSURLErrorNotConnectedToInternet {
                    RoktLogger.shared.verbose(networkErrorComment)
                    failure?(error, statusCode, networkErrorComment)
                    return
                } else if statusCode == HTTPStatusCode.unauthorized.rawValue {
                    RoktLogger.shared.verbose(unauthorizedComment)
                    failure?(error, statusCode, unauthorizedComment)
                    return
                }
            }

            RoktLogger.shared.verbose(httpResult.httpURLResponse?.description
                    ?? apiErrorComment)
            RoktLogger.shared.verbose(error.localizedDescription)

            var responseString: String?

            if let responseData = httpResult.responseData {
                responseString = String(data: responseData, encoding: String.Encoding.utf8)
                if responseString == "" {
                    responseString = emptyResponseMessage
                }

                let errorString = error.localizedDescription
                let apiResponseString = apiResponseComment
                let status = "\(apiResponseString) \(errorString) \(responseString ?? "")"

                RoktLogger.shared.verbose(status)
            }
            failure?(error, httpResult.httpURLResponse?.statusCode, responseString ?? noResponseMessage)
        }
    }
}

// MARK: - File download

extension NetworkingHelper {
    func downloadFile(
        source urlAddress: String,
        destinationURL: URL,
        options: [RoktDownloadOptions] = RoktDownloadOptions.allCases,
        parameters: RoktHTTPParameters? = nil,
        headers: RoktHTTPHeaders? = nil,
        requestTimeout: TimeInterval? = nil,
        completionHandler: ((RoktDownloadResult) -> Void)?
    ) {
        guard let resolvedClient = httpClient as? RoktHTTPClient else { return }

        resolvedClient.downloadFile(
            source: urlAddress,
            destinationURL: destinationURL,
            options: options,
            parameters: parameters,
            headers: headers,
            requestTimeout: requestTimeout,
            completionHandler: completionHandler
        )
    }
}
