import XCTest
@testable import Rokt_Widget

final class TestTxnInitService: XCTestCase {

    private var httpClient: MockTxnHTTPClient!

    override func setUp() {
        super.setUp()
        httpClient = MockTxnHTTPClient()
    }

    override func tearDown() {
        httpClient = nil
        super.tearDown()
    }

    private func makeService(
        environment: Environment = .Prod,
        deviceHeaders: [String: String] = [:]
    ) -> TxnInitService {
        TxnInitService(
            environment: environment,
            accountId: "account-1",
            sdkVersion: "5.2.2",
            layoutSchemaVersion: "2.3",
            httpClient: httpClient,
            deviceHeaders: deviceHeaders
        )
    }

    // Config-only payload — no session fields.
    private func successJSON() -> Data {
        Data(
            """
            {
              "feature_flags": {
                "rokt-tracking-status": true,
                "client-timeout-ms": 30000,
                "mobile-sdk-use-bounding-box": false,
                "minimum-post-purchase-schema": "2.3.0"
              },
              "fonts": []
            }
            """.utf8
        )
    }

    func test_initSession_success_decodesFeatureFlags() async throws {
        httpClient.results = [.success(data: successJSON())]
        let result = try await makeService().initSession()

        XCTAssertTrue(result.featureFlags.isEnabled(.roktTrackingStatus))
        XCTAssertTrue(result.featureFlags.isEnabled(.minimumPostPurchaseSchema))
        XCTAssertEqual(httpClient.capturedHeaders.count, 1)
    }

    func test_initSession_sendsHeaderInputs_andNoAuthorization() async throws {
        httpClient.results = [.success(data: successJSON())]

        _ = try await makeService().initSession()

        let headers = httpClient.capturedHeaders.first
        // Inputs travel as headers.
        XCTAssertEqual(headers?["rokt-account-id"], "account-1")
        XCTAssertEqual(headers?["rokt-os-type"], "ios")
        XCTAssertEqual(headers?["rokt-sdk-version"], "5.2.2")
        XCTAssertEqual(headers?["rokt-layout-schema-version"], "2.3")
        // Never send Authorization.
        XCTAssertNil(headers?["Authorization"])
    }

    func test_initSession_forwardsDeviceHeaders() async throws {
        httpClient.results = [.success(data: successJSON())]

        _ = try await makeService(deviceHeaders: [
            "rokt-package-name": "com.rokt.test",
            "rokt-package-version": "1.2.3"
        ]).initSession()

        let headers = httpClient.capturedHeaders.first
        XCTAssertEqual(headers?["rokt-package-name"], "com.rokt.test")
        XCTAssertEqual(headers?["rokt-package-version"], "1.2.3")
        // Explicit init headers still win on shared keys.
        XCTAssertEqual(headers?["rokt-os-type"], "ios")
    }

    func test_initSession_serverError_isOneRequestAndSurfaces() async {
        httpClient.results = [.status(503), .success(data: successJSON())]

        do {
            _ = try await makeService().initSession()
            XCTFail("Expected the server error to surface so the init scheduler can try again later")
        } catch let error as TxnInitService.TxnInitError {
            XCTAssertEqual(error, .unexpectedStatusCode(503))
            XCTAssertEqual(httpClient.callCount, 1, "no rapid retry")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func test_initSession_timeout_isOneRequestAndSurfaces() async {
        httpClient.results = [.transport(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)),
                              .success(data: successJSON())]

        do {
            _ = try await makeService().initSession()
            XCTFail("Expected the timeout to surface so the init scheduler can try again later")
        } catch {
            XCTAssertEqual((error as NSError).code, NSURLErrorTimedOut)
            XCTAssertEqual(httpClient.callCount, 1, "no rapid retry")
        }
    }

    func test_initSession_defaultRequestTimeout_isTenSeconds() async throws {
        httpClient.results = [.success(data: successJSON())]

        _ = try await makeService().initSession()

        XCTAssertEqual(httpClient.requestTimeout, 10)
        XCTAssertEqual(httpClient.updateTimeoutCallCount, 0)
    }

    func test_initSession_nonRetryableStatus_doesNotRetry() async {
        httpClient.results = [.status(400)]

        do {
            _ = try await makeService().initSession()
            XCTFail("Expected init to fail on 400")
        } catch let error as TxnInitService.TxnInitError {
            XCTAssertEqual(error, .unexpectedStatusCode(400))
            XCTAssertEqual(httpClient.callCount, 1)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func test_initSession_offline_isNotRetried() async {
        httpClient.results = [.transport(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))]

        do {
            _ = try await makeService().initSession()
            XCTFail("Expected init to fail when offline")
        } catch {
            XCTAssertEqual(httpClient.callCount, 1)
        }
    }

    func test_initSession_decodeError_propagatesWithoutRetry() async {
        httpClient.results = [.success(data: Data("not json".utf8))]

        do {
            _ = try await makeService().initSession()
            XCTFail("Expected decoding to fail")
        } catch is DecodingError {
            XCTAssertEqual(httpClient.callCount, 1)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func test_initSession_invalidBaseURL_throws() async {
        let service = makeService(environment: .custom(baseURL: "ht tp://bad url"))

        do {
            _ = try await service.initSession()
            XCTFail("Expected invalid base URL to fail")
        } catch let error as TxnInitService.TxnInitError {
            XCTAssertEqual(error, .invalidBaseURL)
            XCTAssertEqual(httpClient.callCount, 0)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

private final class MockTxnHTTPClient: HTTPClientAdapter {
    enum Response {
        case success(data: Data)
        case status(Int)
        case transport(Error)
    }

    var results: [Response] = []
    private(set) var callCount = 0
    private(set) var capturedHeaders: [RoktHTTPHeaders] = []
    private(set) var requestTimeout: TimeInterval?
    private(set) var updateTimeoutCallCount = 0

    func updateTimeout(timeout: Double) {
        updateTimeoutCallCount += 1
    }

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
    ) -> URLRequest? {
        capturedHeaders.append(headers ?? [:])
        self.requestTimeout = requestTimeout
        let response = results[min(callCount, results.count - 1)]
        callCount += 1

        let url = URL(string: urlAddress) ?? URL(string: "https://apps.rokt.com")!
        let result: RoktHTTPRequestResult
        switch response {
        case .success(let data):
            result = RoktHTTPRequestResult(
                httpURLResponse: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil),
                responseData: data,
                responseError: nil,
                jsonSerialisedResponseData: .success(NSNull())
            )
        case .status(let code):
            result = RoktHTTPRequestResult(
                httpURLResponse: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil),
                responseData: nil,
                responseError: nil,
                jsonSerialisedResponseData: .success(NSNull())
            )
        case .transport(let error):
            result = RoktHTTPRequestResult(
                httpURLResponse: nil,
                responseData: nil,
                responseError: error,
                jsonSerialisedResponseData: .failure(error)
            )
        }

        completionQueue.async { completionHandler?(result) }
        return nil
    }

    func downloadFile(
        source urlAddress: String,
        destinationURL: URL,
        options: [RoktDownloadOptions],
        parameters: RoktHTTPParameters?,
        headers: RoktHTTPHeaders?,
        requestTimeout: TimeInterval?,
        completionQueue: DispatchQueue,
        completionHandler: ((RoktDownloadResult) -> Void)?
    ) {}
}
