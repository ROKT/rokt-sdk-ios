import XCTest
@testable import Rokt_Widget

final class RoktHTTPClientTests: XCTestCase {
    override func setUp() {
        super.setUp()

        FileManager.createDirectoryAt(path: FileManager.testDirectoryURL.path)

        RoktHTTPUrlProtocolStub.startInterceptingRequests()
    }

    override func tearDown() {
        FileManager.removeAllItemsInsideDirectory(url: FileManager.testDirectoryURL)

        RoktHTTPUrlProtocolStub.stopInterceptingRequests()

        super.tearDown()
    }

    func test_updateTimeout_changesIntervalForRequestAndIntervalForResource() {
        let configuration = URLSessionConfiguration.default

        let sut = RoktHTTPClient(sessionConfiguration: configuration)

        // default value is 60 seconds - https://developer.apple.com/documentation/foundation/nsurlsessionconfiguration/1408259-timeoutintervalforrequest
        XCTAssertEqual(sut.session.configuration.timeoutIntervalForRequest, 60.0, accuracy: 0.1)

        // default is 7 days - https://developer.apple.com/documentation/foundation/nsurlsessionconfiguration/1408153-timeoutintervalforresource
        XCTAssertEqual(sut.session.configuration.timeoutIntervalForResource, 7 * 24 * 60 * 60, accuracy: 0.1)

        let originalSession = sut.session
        sut.updateTimeout(timeout: 123)

        XCTAssertFalse(sut.session === originalSession)
        XCTAssertEqual(sut.session.configuration.timeoutIntervalForRequest, 123, accuracy: 0.1)
        XCTAssertEqual(sut.session.configuration.timeoutIntervalForResource, 123, accuracy: 0.1)
    }

    func test_updateTimeout_reusesSessionOnlyWhenBothTimeoutsMatch() {
        for (requestTimeout, resourceTimeout) in [(9.0, 30.0), (30.0, 9.0)] {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = requestTimeout
            configuration.timeoutIntervalForResource = resourceTimeout
            let sut = RoktHTTPClient(sessionConfiguration: configuration)
            let originalSession = sut.session

            sut.updateTimeout(timeout: 9)

            let updatedSession = sut.session
            XCTAssertFalse(updatedSession === originalSession)
            XCTAssertEqual(updatedSession.configuration.timeoutIntervalForRequest, 9, accuracy: 0.1)
            XCTAssertEqual(updatedSession.configuration.timeoutIntervalForResource, 9, accuracy: 0.1)

            sut.updateTimeout(timeout: 9)

            XCTAssertTrue(sut.session === updatedSession)
        }
    }

    func test_startRequestWithCustomTimeout_usesSessionWithMatchingResourceTimeoutAndReusesIt() {
        RoktHTTPUrlProtocolStub.stub(data: anyData(), response: anyHTTPURLResponse(), error: nil)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoktHTTPUrlProtocolStub.self]
        var createdTimeouts: [(request: TimeInterval, resource: TimeInterval)] = []
        let sut = RoktHTTPClient(sessionConfiguration: configuration) { config in
            createdTimeouts.append((config.timeoutIntervalForRequest, config.timeoutIntervalForResource))
            return URLSession(configuration: config)
        }

        sut.updateTimeout(timeout: 9)
        let sharedSession = sut.session
        createdTimeouts.removeAll()

        let exp = expectation(description: "all requests complete")
        exp.expectedFulfillmentCount = 4
        sut.startRequestWith(urlAddress: anyURLString(), method: .get, requestTimeout: 30) { _ in exp.fulfill() }
        sut.startRequestWith(urlAddress: anyURLString(), method: .get, requestTimeout: 30) { _ in exp.fulfill() }
        sut.startRequestWith(urlAddress: anyURLString(), method: .get, requestTimeout: 7) { _ in exp.fulfill() }
        sut.startRequestWith(urlAddress: anyURLString(), method: .get, requestTimeout: -1) { _ in exp.fulfill() }
        wait(for: [exp], timeout: 5.0)

        XCTAssertTrue(sut.session === sharedSession)
        XCTAssertEqual(sut.session.configuration.timeoutIntervalForRequest, 9, accuracy: 0.1)
        XCTAssertEqual(sut.session.configuration.timeoutIntervalForResource, 9, accuracy: 0.1)
        XCTAssertEqual(createdTimeouts.count, 2)
        XCTAssertEqual(createdTimeouts[0].request, 30, accuracy: 0.1)
        XCTAssertEqual(createdTimeouts[0].resource, 30, accuracy: 0.1)
        XCTAssertEqual(createdTimeouts[1].request, 7, accuracy: 0.1)
        XCTAssertEqual(createdTimeouts[1].resource, 7, accuracy: 0.1)
    }

    func test_startRequestWithCustomTimeout_invalidatesCustomSessionOnTeardown() {
        RoktHTTPUrlProtocolStub.stub(data: anyData(), response: anyHTTPURLResponse(), error: nil)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoktHTTPUrlProtocolStub.self]
        let sharedClosed = expectation(description: "shared session invalidated")
        let customClosed = expectation(description: "custom timeout session invalidated")
        var sut: RoktHTTPClient? = RoktHTTPClient(sessionConfiguration: configuration) { config in
            let invalidated = config.timeoutIntervalForResource == 30 ? customClosed : sharedClosed
            return URLSession(
                configuration: config,
                delegate: SessionInvalidationObserver(invalidated: invalidated),
                delegateQueue: nil
            )
        }

        let completed = expectation(description: "request completed")
        sut?.startRequestWith(urlAddress: anyURLString(), method: .get, requestTimeout: 30) { _ in
            completed.fulfill()
        }
        wait(for: [completed], timeout: 5.0)

        sut = nil
        wait(for: [sharedClosed, customClosed], timeout: 5.0)
    }

    func test_updateTimeout_drainsReplacedSessionAndClosesFinalSessionOnTeardown() throws {
        RoktHTTPUrlProtocolStub.stopInterceptingRequests()
        let originalTimeout: TimeInterval = 30
        let updatedTimeout: TimeInterval = 9
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = originalTimeout
        configuration.protocolClasses = [DeferredResponseURLProtocol.self]
        let oldSessionClosed = expectation(description: "old session invalidated")
        let newSessionClosed = expectation(description: "new session invalidated")
        var sut: RoktHTTPClient? = RoktHTTPClient(sessionConfiguration: configuration) { configuration in
            let invalidated = configuration.timeoutIntervalForRequest == originalTimeout
                ? oldSessionClosed : newSessionClosed
            return URLSession(
                configuration: configuration,
                delegate: SessionInvalidationObserver(invalidated: invalidated),
                delegateQueue: nil
            )
        }

        let oldURL = anyURL().appendingPathComponent("before-update")
        let newURL = anyURL().appendingPathComponent("after-update")
        let data = anyData()
        let requestLock = NSLock()
        var heldRequest: DeferredResponseURLProtocol?
        let oldRequestStarted = expectation(description: "old request started loading")
        DeferredResponseURLProtocol.setHandler { loading in
            if loading.request.url == oldURL {
                requestLock.withLock { heldRequest = loading }
                oldRequestStarted.fulfill()
            } else {
                loading.respond(with: data)
            }
        }
        defer { DeferredResponseURLProtocol.setHandler(nil) }

        let oldRequestCompleted = expectation(description: "old request completed")
        sut?.startRequestWith(urlAddress: oldURL.absoluteString, method: .get) { result in
            XCTAssertNil(result.responseError)
            XCTAssertEqual(result.httpURLResponse?.statusCode, 200)
            XCTAssertEqual(result.responseData, data)
            oldRequestCompleted.fulfill()
        }
        wait(for: [oldRequestStarted], timeout: 5)
        let loading = try XCTUnwrap(requestLock.withLock { heldRequest })

        sut?.updateTimeout(timeout: updatedTimeout)
        loading.respond(with: data)

        let newRequestCompleted = expectation(description: "new request completed")
        sut?.startRequestWith(urlAddress: newURL.absoluteString, method: .get) { result in
            XCTAssertNil(result.responseError)
            XCTAssertEqual(result.httpURLResponse?.statusCode, 200)
            XCTAssertEqual(result.responseData, data)
            newRequestCompleted.fulfill()
        }
        wait(for: [oldRequestCompleted, newRequestCompleted, oldSessionClosed], timeout: 5)

        sut = nil
        wait(for: [newSessionClosed], timeout: 5)
    }

    // MARK: - Concurrency: the shared session must not be raced

    func test_concurrentUpdateTimeoutAndRequests_doNotRaceTheSharedSession() {
        RoktHTTPUrlProtocolStub.stub(data: anyData(), response: anyHTTPURLResponse(), error: nil)
        let sut = makeSUT()

        let requests = 200
        let exp = expectation(description: "all requests complete")
        exp.expectedFulfillmentCount = requests

        // Fixed-size independent iterations — no shared stop flag that would itself race.
        DispatchQueue.concurrentPerform(iterations: requests) { index in
            sut.updateTimeout(timeout: Double((index % 30) + 1))
            sut.startRequestWith(urlAddress: anyURLString(), method: .get) { _ in
                exp.fulfill()
            }
        }

        wait(for: [exp], timeout: 20.0)
    }

    // MARK: - Downloads are not bound by the API client timeout

    func test_updateTimeout_leavesTheDownloadResourceBudgetAlone() {
        // `timeoutIntervalForResource` bounds a whole transfer, not idle time, so applying the
        // client timeout to downloads cancels any file too large to arrive inside it. A font of
        // a few MB on a slow connection cannot, which is what this guards against.
        let sut = RoktHTTPClient(sessionConfiguration: URLSessionConfiguration.default)

        sut.updateTimeout(timeout: 9)

        XCTAssertEqual(sut.session.configuration.timeoutIntervalForResource, 9, accuracy: 0.1)
        XCTAssertEqual(sut.downloadSession.configuration.timeoutIntervalForResource,
                       RoktHTTPClient.downloadResourceTimeoutSeconds,
                       accuracy: 0.1)
        XCTAssertGreaterThan(sut.downloadSession.configuration.timeoutIntervalForResource,
                             sut.session.configuration.timeoutIntervalForResource)
    }

    func test_downloadSession_doesNotInheritTheApiShapedTimeouts() {
        // The configuration handed to the client is sized for API calls, so inheriting either
        // interval would quietly reimpose an API budget on file transfers.
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 7
        configuration.timeoutIntervalForResource = 7

        let sut = RoktHTTPClient(sessionConfiguration: configuration)

        XCTAssertEqual(sut.downloadSession.configuration.timeoutIntervalForRequest,
                       RoktHTTPClient.downloadIdleTimeoutSeconds,
                       accuracy: 0.1)
        XCTAssertEqual(sut.downloadSession.configuration.timeoutIntervalForResource,
                       RoktHTTPClient.downloadResourceTimeoutSeconds,
                       accuracy: 0.1)
    }

    func test_downloadSession_inheritsTheInjectedConfiguration() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoktHTTPUrlProtocolStub.self]

        let sut = RoktHTTPClient(sessionConfiguration: configuration)

        XCTAssertEqual(sut.downloadSession.configuration.protocolClasses?.count,
                       configuration.protocolClasses?.count)
        // The caller's configuration is copied rather than mutated, so the API session keeps
        // the resource timeout it was handed.
        XCTAssertEqual(configuration.timeoutIntervalForResource, 7 * 24 * 60 * 60, accuracy: 0.1)
    }

    func test_downloadFile_runsOnTheDownloadSessionRatherThanTheApiSession() {
        let destinationURL = FileManager.testDirectoryURL.appendingPathComponent("font.ttf")
        RoktHTTPUrlProtocolStub.stub(data: Data("a font".utf8), response: anyHTTPURLResponse(), error: nil)

        let sut = makeSUT()
        // Cancelling the API session is the only externally visible difference between the two,
        // so a download that still completes can only have been issued on the download session.
        sut.session.invalidateAndCancel()

        let exp = expectation(description: "Wait for completion")
        var receivedResult: RoktDownloadResult!
        sut.downloadFile(source: anyURLString(), destinationURL: destinationURL) { downloadResult in
            receivedResult = downloadResult
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)

        XCTAssertNil(receivedResult.downloadError)
        XCTAssertNotNil(receivedResult.downloadedFileLocalURL)
    }

    func test_downloadFile_succeedsAfterTheClientTimeoutHasBeenTightened() {
        let destinationURL = FileManager.testDirectoryURL.appendingPathComponent("font.ttf")
        let data = Data("a font".utf8)
        RoktHTTPUrlProtocolStub.stub(data: data, response: anyHTTPURLResponse(), error: nil)

        let sut = makeSUT()
        sut.updateTimeout(timeout: 9)

        let exp = expectation(description: "Wait for completion")
        var receivedResult: RoktDownloadResult!
        sut.downloadFile(source: anyURLString(), destinationURL: destinationURL) { downloadResult in
            receivedResult = downloadResult
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)

        XCTAssertNil(receivedResult.downloadError)
        XCTAssertNotNil(receivedResult.downloadedFileLocalURL)
    }

    func test_startRequest_performsGETRequestWithURL() {
        let url = anyURL()
        let exp = expectation(description: "Wait for request")

        RoktHTTPUrlProtocolStub.observeRequests { request in
            XCTAssertEqual(request.url, url)
            XCTAssertEqual(request.httpMethod, "GET")
            exp.fulfill()
        }

        makeSUT().startRequestWith(urlAddress: anyURLString(), method: .get)

        wait(for: [exp], timeout: 0.1)
    }

    func test_startRequest_addsDefaultHeaders() {
        let exp = expectation(description: "Wait for request")

        RoktHTTPUrlProtocolStub.observeRequests { request in
            XCTAssertEqual(request.allHTTPHeaderFields?.count, 2)

            XCTAssertEqual(request.allHTTPHeaderFields?["header-key-1"], "header-value-1")
            XCTAssertEqual(request.allHTTPHeaderFields?["header-key-2"], "header-value-2")

            exp.fulfill()
        }

        makeSUT().startRequestWith(
            urlAddress: anyURLString(),
            method: .get,
            headers: ["header-key-1": "header-value-1", "header-key-2": "header-value-2"]
        )

        wait(for: [exp], timeout: 0.1)
    }

    // MARK: - Cookie handling

    func test_session_disablesCookieHandling() {
        let sut = makeSUT()

        XCTAssertFalse(sut.session.configuration.httpShouldSetCookies)
        XCTAssertEqual(sut.session.configuration.httpCookieAcceptPolicy, .never)
        XCTAssertFalse(sut.downloadSession.configuration.httpShouldSetCookies)
        XCTAssertEqual(sut.downloadSession.configuration.httpCookieAcceptPolicy, .never)
    }

    func test_updateTimeout_preservesDisabledCookieHandling() {
        let sut = makeSUT()

        sut.updateTimeout(timeout: 9)

        XCTAssertFalse(sut.session.configuration.httpShouldSetCookies)
        XCTAssertEqual(sut.session.configuration.httpCookieAcceptPolicy, .never)
    }

    func test_startRequest_doesNotHandleCookies() {
        let exp = expectation(description: "Wait for request")

        RoktHTTPUrlProtocolStub.observeRequests { request in
            XCTAssertEqual(request.httpShouldHandleCookies, false)
            exp.fulfill()
        }

        makeSUT().startRequestWith(urlAddress: anyURLString(), method: .get)

        wait(for: [exp], timeout: 0.1)
    }

    func test_startRequest_doesNotAttachSharedCookies() {
        let url = anyURL()
        let cookie = HTTPCookie(properties: [
            .originURL: url,
            .name: "rokt-session",
            .value: String(repeating: "x", count: 2000),
            .path: "/"
        ])!
        HTTPCookieStorage.shared.setCookie(cookie)
        defer { HTTPCookieStorage.shared.deleteCookie(cookie) }

        RoktHTTPUrlProtocolStub.stub(data: anyData(), response: anyHTTPURLResponse(), error: nil)

        let configuration = URLSessionConfiguration.default
        configuration.protocolClasses = [RoktHTTPUrlProtocolStub.self]
        let sut = RoktHTTPClient(sessionConfiguration: configuration)

        let exp = expectation(description: "Wait for request")
        var capturedRequest: URLRequest?
        RoktHTTPUrlProtocolStub.observeRequests { request in
            capturedRequest = request
            exp.fulfill()
        }

        sut.startRequestWith(urlAddress: anyURLString(), method: .post)

        wait(for: [exp], timeout: 5.0)
        XCTAssertNil(capturedRequest?.value(forHTTPHeaderField: "Cookie"))
        XCTAssertEqual(capturedRequest?.httpShouldHandleCookies, false)
    }

    func test_startRequest_withParameters_encodesParameters() {
        let exp = expectation(description: "Wait for request")

        RoktHTTPUrlProtocolStub.observeRequests { request in
            XCTAssertEqual(
                request.url?.absoluteString,
                "https://some-partner-url.com?boolean-key=false&double-key=123.456&int-key=123&string-key=string-val&string-key-with-plus=string%2Bval&string-key-with-space=string%20val"
            )

            exp.fulfill()
        }

        makeSUT().startRequestWith(
            urlAddress: anyURLString(),
            method: .get,
            parameters: [
                "string-key": "string-val",
                "string-key-with-plus": "string+val",
                "string-key-with-space": "string val",
                "int-key": 123,
                "double-key": 123.456,
                "boolean-key": false
            ]
        )

        wait(for: [exp], timeout: 0.1)
    }

    func test_getFromURL_failsOnRequestError() {
        let requestError = anyNSError()

        let receivedError = startRequestWithErrorFor(data: nil, response: nil, error: requestError)

        XCTAssertEqual((receivedError as NSError?)?.code, requestError.code)
        XCTAssertEqual((receivedError as NSError?)?.domain, requestError.domain)
    }

    func test_getFromURL_failsOnAllInvalidRepresentationCases() {
        // Use a smaller set of test cases to reduce test duration and console output
        struct TestCase {
            let data: Data?
            let response: URLResponse?
            let error: Error?
            let description: String
        }

        let testCases = [
            TestCase(data: nil, response: nil, error: nil, description: "nil data, nil response, nil error"),
            TestCase(
                data: nil,
                response: nonHTTPURLResponse(),
                error: nil,
                description: "nil data, non-HTTP response, nil error"
            ),
            TestCase(data: anyData(), response: nil, error: nil, description: "data, nil response, nil error"),
            TestCase(
                data: nil,
                response: anyHTTPURLResponse(),
                error: anyNSError(),
                description: "nil data, HTTP response, error"
            )
        ]

        for testCase in testCases {
            let error = startRequestWithErrorFor(
                data: testCase.data,
                response: testCase.response,
                error: testCase.error
            )

            XCTAssertNotNil(error, "Should get error for case: \(testCase.description)")
        }
    }

    func test_getFromURL_succeedsOnHTTPURLResponseWithData() {
        let data = anyData()
        let response = anyHTTPURLResponse()

        let receivedValues = startRequestWithValuesFor(data: data, response: response, error: nil)

        XCTAssertEqual(receivedValues.data, data)
        XCTAssertEqual(receivedValues.response?.url, response.url)
        XCTAssertEqual(receivedValues.response?.statusCode, response.statusCode)
    }

    func test_getFromURL_failsOnInvalidStatusCodes() throws {
        try assertRequestFailsOnInvalidStatusCode(invalidStatusCode: 300)
        try assertRequestFailsOnInvalidStatusCode(invalidStatusCode: 400)
        try assertRequestFailsOnInvalidStatusCode(invalidStatusCode: 401)
        try assertRequestFailsOnInvalidStatusCode(invalidStatusCode: 404)
        try assertRequestFailsOnInvalidStatusCode(invalidStatusCode: 500)
        try assertRequestFailsOnInvalidStatusCode(invalidStatusCode: 503)
        try assertRequestFailsOnInvalidStatusCode(invalidStatusCode: 504)
    }

    func test_getFromURL_withCorrectStatusCodeAndMissingData_shouldTriggerSerializationError() throws {
        let responseWithInvalidStatusCode = HTTPURLResponse(
            url: anyURL(),
            statusCode: 200,
            httpVersion: "HTTP/2",
            headerFields: nil
        )

        let receivedError = try XCTUnwrap(startRequestWithErrorFor(
            data: nil,
            response: responseWithInvalidStatusCode,
            error: nil
        ))

        guard let roktError = receivedError as? RoktHTTPClient.RoktHTTPClientError
        else {
            XCTFail("could not cast to a localised Rokt error")
            return
        }

        switch roktError {
        case let .responseSerializationFailed(reason: serialisationFailureReason):
            XCTAssertEqual(
                serialisationFailureReason.localizedDescription,
                RoktHTTPClient.RoktResponseSerializationError.inputDataMissing.localizedDescription
            )
        default:
            XCTFail("did not detect a serialisation error")
        }
    }

    func test_post_withParameters_addsParametersToHTTPBody() {
        let exp = expectation(description: "Wait for request")

        let bodyParams = [
            "email": "some@rokt.com",
            "mobile": "+1111111111",
            "french": "français",
            "japanese": "日本語",
            "arabic": "العربية",
            "emoji": "😃"
        ]

        RoktHTTPUrlProtocolStub.observeRequests { request in
            if let httpBody = request.bodyStreamAsJSON(), let httpBodyDictionary = httpBody as? [String: String] {
                XCTAssertEqual(httpBodyDictionary.count, bodyParams.count)

                XCTAssertEqual(httpBodyDictionary["email"], bodyParams["email"])
                XCTAssertEqual(httpBodyDictionary["mobile"], bodyParams["mobile"])
                XCTAssertEqual(httpBodyDictionary["french"], bodyParams["french"])
                XCTAssertEqual(httpBodyDictionary["japanese"], bodyParams["japanese"])
                XCTAssertEqual(httpBodyDictionary["arabic"], bodyParams["arabic"])
                XCTAssertEqual(httpBodyDictionary["emoji"], bodyParams["emoji"])
            } else {
                XCTFail("HTTP body does not exist")
            }

            exp.fulfill()
        }

        makeSUT().startRequestWith(
            urlAddress: anyURLString(),
            method: .post,
            parameters: bodyParams
        )

        wait(for: [exp], timeout: 0.1)
    }

    private func assertRequestFailsOnInvalidStatusCode(invalidStatusCode: Int) throws {
        let responseWithInvalidStatusCode = HTTPURLResponse(
            url: anyURL(),
            statusCode: invalidStatusCode,
            httpVersion: "HTTP/2",
            headerFields: nil
        )

        let receivedError = try XCTUnwrap(startRequestWithErrorFor(
            data: nil,
            response: responseWithInvalidStatusCode,
            error: nil
        ))

        guard let roktError = receivedError as? RoktHTTPClient.RoktHTTPClientError
        else {
            XCTFail("could not cast to a localised Rokt error")
            return
        }

        switch roktError {
        case let .unacceptableStatusCode(code: receivedStatusCode):
            XCTAssertEqual(invalidStatusCode, receivedStatusCode)
        default:
            XCTFail("did not detect an invalid status code")
        }
    }

    // MARK: - File Download

    func test_downloadFile_savesDownloadedFileToLocalDestination() throws {
        let data = anyData()
        let response = anyHTTPURLResponse()
        let destinationURL = FileManager.temporaryFileURL()

        let receivedValues = startDownloadWithResultFor(
            destinationURL: destinationURL,
            data: data,
            response: response,
            error: nil
        )

        XCTAssertEqual(receivedValues.httpURLResponse?.url, response.url)
        XCTAssertEqual(receivedValues.httpURLResponse?.statusCode, response.statusCode)
        XCTAssertNil(receivedValues.downloadError)

        let downloadedFileLocalURL = try XCTUnwrap(receivedValues.downloadedFileLocalURL)

        XCTAssertTrue(FileManager.default.fileExists(atPath: downloadedFileLocalURL.path))

        if let data = try? Data(contentsOf: downloadedFileLocalURL) {
            XCTAssertGreaterThan(data.count, 0)
        } else {
            XCTFail("downloaded file does not exist at target destination")
        }
    }

    func test_downloadFile_doesNotDownloadFileOnInvalidStatusCode() throws {
        let data = anyData()
        let response = anyHTTPURLResponseWithError()
        let destinationURL = FileManager.temporaryFileURL()

        let receivedValues = startDownloadWithResultFor(
            destinationURL: destinationURL,
            data: data,
            response: response,
            error: nil
        )

        XCTAssertNil(receivedValues.downloadedFileLocalURL)

        let downloadError = try XCTUnwrap(receivedValues.downloadError)

        guard let roktError = downloadError as? RoktHTTPClient.RoktHTTPClientError
        else {
            XCTFail("could not cast to a localised Rokt error")
            return
        }

        switch roktError {
        case let .unacceptableStatusCode(code: receivedStatusCode):
            XCTAssertEqual(404, receivedStatusCode)
        default:
            XCTFail("did not detect an invalid status code")
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationURL.path))
        XCTAssertNil(try? Data(contentsOf: destinationURL))
    }

    func test_downloadFile_doesNotDownloadFileOnError() throws {
        let data = anyData()
        let response = anyHTTPURLResponse()
        let error = anyNSError()
        let destinationURL = FileManager.temporaryFileURL()

        let receivedValues = startDownloadWithResultFor(
            destinationURL: destinationURL,
            data: data,
            response: response,
            error: error
        )

        XCTAssertNil(receivedValues.downloadedFileLocalURL)

        let downloadError = try XCTUnwrap(receivedValues.downloadError)

        guard let roktError = downloadError as? RoktHTTPClient.RoktDownloadError,
              case let .downloadFailed(error: someDownloadError) = roktError
        else {
            XCTFail("could not cast to a localised Rokt error")
            return
        }

        XCTAssertEqual((someDownloadError as NSError).code, error.code)
        XCTAssertEqual((someDownloadError as NSError).domain, error.domain)

        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationURL.path))
        XCTAssertNil(try? Data(contentsOf: destinationURL))
    }

    // MARK: - Helpers

    private final class SessionInvalidationObserver: NSObject, URLSessionDelegate, @unchecked Sendable {
        private let invalidated: XCTestExpectation

        init(invalidated: XCTestExpectation) {
            self.invalidated = invalidated
        }

        func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
            XCTAssertNil(error)
            invalidated.fulfill()
        }
    }

    private final class DeferredResponseURLProtocol: URLProtocol {
        private static let handlerLock = NSLock()
        private static var handler: ((DeferredResponseURLProtocol) -> Void)?

        static func setHandler(_ newHandler: ((DeferredResponseURLProtocol) -> Void)?) {
            handlerLock.withLock { handler = newHandler }
        }

        override static func canInit(with request: URLRequest) -> Bool { true }

        override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let handler = Self.handlerLock.withLock { Self.handler }
            handler?(self)
        }

        override func stopLoading() {}

        func respond(with data: Data) {
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private func makeSUT(file: StaticString = #file, line: UInt = #line) -> RoktHTTPClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoktHTTPUrlProtocolStub.self]

        let sut = RoktHTTPClient(sessionConfiguration: configuration)

        trackForMemoryLeaks(sut, file: file, line: line)

        return sut
    }

    private func startRequestWithValuesFor(
        data: Data?,
        response: URLResponse?,
        error: Error?,
        file: StaticString = #file,
        line: UInt = #line
    ) -> (data: Data?, response: HTTPURLResponse?) {
        let result = startRequestWithResultFor(data: data, response: response, error: error, file: file, line: line)

        switch result.jsonSerialisedResponseData {
        case .failure(let error):
            XCTFail("Expected success, got \(error) instead", file: file, line: line)
        default:
            break
        }

        return (result.responseData, result.httpURLResponse)
    }

    private func startRequestWithErrorFor(
        data: Data?,
        response: URLResponse?,
        error: Error?,
        file: StaticString = #file,
        line: UInt = #line
    ) -> Error? {
        let result = startRequestWithResultFor(data: data, response: response, error: error, file: file, line: line)

        switch result.jsonSerialisedResponseData {
        case let .failure(error):
            return error
        default:
            XCTFail("Expected failure, got \(result) instead", file: file, line: line)
            return nil
        }
    }

    private func startRequestWithResultFor(
        data: Data?,
        response: URLResponse?,
        error: Error?,
        file: StaticString = #file,
        line: UInt = #line
    ) -> RoktHTTPRequestResult {
        RoktHTTPUrlProtocolStub.stub(data: data, response: response, error: error)
        let sut = makeSUT(file: file, line: line)
        let exp = expectation(description: "Wait for completion")

        var receivedResult: RoktHTTPRequestResult!
        sut.startRequestWith(urlAddress: anyURLString(), method: .get) { result in
            receivedResult = result
            exp.fulfill()
        }

        // Increase timeout for tests that are timing out
        wait(for: [exp], timeout: 5.0)
        return receivedResult
    }

    private func startDownloadWithResultFor(
        destinationURL: URL,
        data: Data?,
        response: URLResponse?,
        error: Error?,
        file: StaticString = #file,
        line: UInt = #line
    ) -> RoktDownloadResult {
        RoktHTTPUrlProtocolStub.stub(data: data, response: response, error: error)
        let sut = makeSUT(file: file, line: line)
        let exp = expectation(description: "Wait for completion")

        var receivedResult: RoktDownloadResult!
        sut.downloadFile(source: anyURLString(), destinationURL: destinationURL) { downloadResult in
            receivedResult = downloadResult
            exp.fulfill()
        }

        // Increase timeout for tests that are timing out
        wait(for: [exp], timeout: 5.0)
        return receivedResult
    }
}
