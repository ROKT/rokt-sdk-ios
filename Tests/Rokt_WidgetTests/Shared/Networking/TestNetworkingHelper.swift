import XCTest
@testable import Rokt_Widget
import Mocker
internal import RoktUXHelper

class TestNetworkingHelper: XCTestCase {

    private static let headerSessionIdKey = "rokt-session-id"
    private static let headerSessionTokenKey = "rokt-session-token"
    private static let testCartJWT = "eyJhbGciOiJFUzI1NiJ9.e30.sig1"

    private func makeForwardPaymentRequest() -> PurchaseRequest {
        let item = UpsellItem(
            cartItemId: "cart-id",
            catalogItemId: "catalog-id",
            quantity: 1,
            unitPrice: 9.99,
            totalPrice: 9.99,
            currency: "USD"
        )

        return PurchaseRequest(
            totalUpsellPrice: 9.99,
            currency: "USD",
            upsellItems: [item],
            paymentDetails: PurchasePaymentDetails(token: nil, partnerPaymentReference: "ref-1"),
            fulfillmentDetails: nil
        )
    }

    private func makeMockHTTPClient() -> RoktHTTPClient {
        let configuration = URLSessionConfiguration.default
        configuration.protocolClasses = [MockingURLProtocol.self]
        return RoktHTTPClient(sessionConfiguration: configuration)
    }

    func test_updateMParticleKitDetails() {
        let mParticleKitDetails = MParticleKitDetails(sdkVersion: "1.2.3", kitVersion: "4.5.6")
        NetworkingHelper.updateMParticleKitDetails(mParticleKitDetails: mParticleKitDetails)

        XCTAssertEqual(NetworkingHelper.shared.mParticleKitDetails?.sdkVersion, "1.2.3")
        XCTAssertEqual(NetworkingHelper.shared.mParticleKitDetails?.kitVersion, "4.5.6")
    }

    func test_getCommonHeaders() {
        let headers = NetworkingHelper.getCommonHeaders([:])

        XCTAssertNotNil(headers[RoktHeaderKeys.sdkVersion])
    }

    func test_getCommonHeaders_withMParticleKitDetails() {
        let mParticleKitDetails = MParticleKitDetails(sdkVersion: "1.2.3", kitVersion: "4.5.6")
        NetworkingHelper.updateMParticleKitDetails(mParticleKitDetails: mParticleKitDetails)

        let headers = NetworkingHelper.getCommonHeaders([:])

        XCTAssertEqual(headers[RoktHeaderKeys.mParticleSdkVersion], "1.2.3")
        XCTAssertEqual(headers[RoktHeaderKeys.mParticleKitVersion], "4.5.6")
    }

    private func resetVersionState() {
        NetworkingHelper.shared.mParticleKitDetails = nil
        NetworkingHelper.shared.mParticleWrapperSdkVersion = nil
        Rokt.shared.roktImplementation.setFrameworkType(.iOS)
    }

    func test_getCommonHeaders_sendsUXHelperVersion() {
        resetVersionState()
        defer { resetVersionState() }

        let headers = NetworkingHelper.getCommonHeaders([:])

        XCTAssertEqual(headers[RoktHeaderKeys.uxHelperVersion], RoktUX.version)
        XCTAssertFalse(RoktUX.version.isEmpty)
    }

    func test_getCommonHeaders_withMParticleWrapper_sendsWrapperVersion() {
        resetVersionState()
        defer { resetVersionState() }
        NetworkingHelper.updateMParticleKitDetails(
            mParticleKitDetails: MParticleKitDetails(sdkVersion: "1.2.3", kitVersion: "4.5.6")
        )
        NetworkingHelper.updateMParticleWrapperSdkVersion("7.8.9")

        let headers = NetworkingHelper.getCommonHeaders([:])

        XCTAssertEqual(headers[RoktHeaderKeys.mParticleWrapperSdkVersion], "7.8.9")
        XCTAssertEqual(headers[RoktHeaderKeys.mParticleSdkVersion], "1.2.3")
        XCTAssertEqual(headers[RoktHeaderKeys.mParticleKitVersion], "4.5.6")
        XCTAssertEqual(headers[RoktHeaderKeys.uxHelperVersion], RoktUX.version)
    }

    func test_getCommonHeaders_withoutMParticleKit_omitsWrapperVersion() {
        resetVersionState()
        defer { resetVersionState() }
        NetworkingHelper.updateMParticleWrapperSdkVersion("7.8.9")

        let headers = NetworkingHelper.getCommonHeaders([:])

        XCTAssertNil(headers[RoktHeaderKeys.mParticleWrapperSdkVersion])
        XCTAssertNil(headers[RoktHeaderKeys.mParticleSdkVersion])
        XCTAssertEqual(headers[RoktHeaderKeys.uxHelperVersion], RoktUX.version)
    }

    func test_getCommonHeaders_withMParticleKitButNoWrapper_omitsWrapperVersion() {
        resetVersionState()
        defer { resetVersionState() }
        NetworkingHelper.updateMParticleKitDetails(
            mParticleKitDetails: MParticleKitDetails(sdkVersion: "1.2.3", kitVersion: "4.5.6")
        )

        let headers = NetworkingHelper.getCommonHeaders([:])

        XCTAssertNil(headers[RoktHeaderKeys.mParticleWrapperSdkVersion])
    }

    func test_txnDeviceHeaders_sendVersionChainAndFrameworkType() {
        resetVersionState()
        defer { resetVersionState() }
        NetworkingHelper.updateMParticleKitDetails(
            mParticleKitDetails: MParticleKitDetails(sdkVersion: "1.2.3", kitVersion: "4.5.6")
        )
        Rokt.setFrameworkType(frameworkType: .ReactNative, wrapperSdkVersion: "7.8.9")

        let headers = NetworkingHelper.txnDeviceHeaders()

        XCTAssertEqual(headers[RoktHeaderKeys.uxHelperVersion], RoktUX.version)
        XCTAssertEqual(headers[RoktHeaderKeys.mParticleSdkVersion], "1.2.3")
        XCTAssertEqual(headers[RoktHeaderKeys.mParticleKitVersion], "4.5.6")
        XCTAssertEqual(headers[RoktHeaderKeys.mParticleWrapperSdkVersion], "7.8.9")
        XCTAssertEqual(headers[RoktHeaderKeys.sdkFrameworkType], "reactNative")
    }

    func test_txnDeviceHeaders_withoutMParticleKit_sendOnlyUXHelperVersion() {
        resetVersionState()
        defer { resetVersionState() }

        let headers = NetworkingHelper.txnDeviceHeaders()

        XCTAssertEqual(headers[RoktHeaderKeys.uxHelperVersion], RoktUX.version)
        XCTAssertEqual(headers[RoktHeaderKeys.sdkFrameworkType], "iOS")
        XCTAssertNil(headers[RoktHeaderKeys.mParticleSdkVersion])
        XCTAssertNil(headers[RoktHeaderKeys.mParticleWrapperSdkVersion])
    }

    func test_updateMParticleWrapperSdkVersion_dropsControlCharactersAndBoundsLength() {
        resetVersionState()
        defer { resetVersionState() }

        NetworkingHelper.updateMParticleWrapperSdkVersion(" 4.0.1\r\nx-injected: 1 ")
        XCTAssertEqual(NetworkingHelper.shared.mParticleWrapperSdkVersion, "4.0.1x-injected: 1")

        NetworkingHelper.updateMParticleWrapperSdkVersion(String(repeating: "9", count: 200))
        XCTAssertEqual(NetworkingHelper.shared.mParticleWrapperSdkVersion?.count, 64)

        NetworkingHelper.updateMParticleWrapperSdkVersion("")
        XCTAssertNil(NetworkingHelper.shared.mParticleWrapperSdkVersion)
    }

    func test_isRetryableStatusCode() {
        // Retryable codes
        XCTAssertTrue(NetworkingHelper.isRetryableStatusCode(500)) // Internal Server Error
        XCTAssertTrue(NetworkingHelper.isRetryableStatusCode(502)) // Bad Gateway
        XCTAssertTrue(NetworkingHelper.isRetryableStatusCode(503)) // Service Unavailable

        // Non-retryable codes
        XCTAssertFalse(NetworkingHelper.isRetryableStatusCode(200)) // OK
        XCTAssertFalse(NetworkingHelper.isRetryableStatusCode(400)) // Bad Request
        XCTAssertFalse(NetworkingHelper.isRetryableStatusCode(404)) // Not Found
        XCTAssertFalse(NetworkingHelper.isRetryableStatusCode(nil)) // Nil input
        XCTAssertFalse(NetworkingHelper.isRetryableStatusCode(999)) // Unhandled code
    }

    // The legacy post/download path retries in place almost immediately, so it comes back for a
    // timeout and the retryable status codes only. Everything below pins that policy.
    private func urlError(_ code: Int) -> NSError {
        NSError(domain: NSURLErrorDomain, code: code)
    }

    func test_retriableResponse_timeoutAndRetryableStatusCodes() {
        XCTAssertTrue(NetworkingHelper.retriableResponse(error: urlError(NSURLErrorTimedOut), code: nil))
        XCTAssertTrue(NetworkingHelper.retriableResponse(error: urlError(NSURLErrorCancelled), code: 500))
        XCTAssertTrue(NetworkingHelper.retriableResponse(error: urlError(NSURLErrorCancelled), code: 502))
        XCTAssertTrue(NetworkingHelper.retriableResponse(error: urlError(NSURLErrorCancelled), code: 503))
    }

    func test_retriableResponse_gatewayTimeoutIsNotRetried() {
        // 504 is retryable for init/offers/events but has never been part of this path's set.
        XCTAssertFalse(NetworkingHelper.retriableResponse(error: urlError(NSURLErrorCancelled), code: 504))
    }

    func test_retriableResponse_otherTransportFailuresAreTerminal() {
        let terminal = [
            NSURLErrorNetworkConnectionLost,
            NSURLErrorNotConnectedToInternet,
            NSURLErrorCannotConnectToHost,
            NSURLErrorCannotFindHost,
            NSURLErrorDNSLookupFailed,
            NSURLErrorResourceUnavailable,
            NSURLErrorCancelled,
            NSURLErrorBadURL
        ]
        for code in terminal {
            XCTAssertFalse(
                NetworkingHelper.retriableResponse(error: urlError(code), code: 400),
                "expected \(code) to be terminal on the legacy path"
            )
        }
    }

    func test_retriableResponse_ignoresMatchingCodesFromOtherDomains() {
        // -1001 only means "timed out" inside NSURLErrorDomain; elsewhere it means something else.
        let impostor = NSError(domain: NSCocoaErrorDomain, code: NSURLErrorTimedOut)
        XCTAssertFalse(NetworkingHelper.retriableResponse(error: impostor, code: nil))
        XCTAssertTrue(
            NetworkingHelper.retriableResponse(error: impostor, code: 500),
            "a retryable status code still stands on its own"
        )
    }

    // performPost's happy path is covered indirectly through forwardPayment; these drive the
    // retry branch itself, which decides whether the recursive call happens at all.
    private func runPerformPost(
        statusCode: Int,
        allowRetry: Bool? = nil,
        onRequest: @escaping () -> Void
    ) -> Int? {
        let expectation = expectation(description: "performPost completes")
        let originalClient = NetworkingHelper.shared.httpClient
        defer {
            NetworkingHelper.shared.httpClient = originalClient
            Mocker.removeAll()
        }

        let url = URL(string: "https://apps.stage.rokt.com/rokt-mobile/test/perform-post")!
        var mock = Mock(url: url, dataType: .json, statusCode: statusCode, data: [.post: Data("{}".utf8)])
        mock.onRequest = { _, _ in onRequest() }
        mock.register()
        NetworkingHelper.shared.httpClient = makeMockHTTPClient()

        var failureStatusCode: Int?
        if let allowRetry {
            NetworkingHelper.performPost(
                url: url.absoluteString,
                body: [:],
                success: { _, _, _ in XCTFail("Expected \(statusCode) to be reported as a failure") },
                failure: { _, code, _ in
                    failureStatusCode = code
                    expectation.fulfill()
                },
                allowRetry: allowRetry
            )
        } else {
            NetworkingHelper.performPost(
                url: url.absoluteString,
                body: [:],
                success: { _, _, _ in XCTFail("Expected \(statusCode) to be reported as a failure") },
                failure: { _, code, _ in
                    failureStatusCode = code
                    expectation.fulfill()
                }
            )
        }

        waitForExpectations(timeout: 10.0)
        return failureStatusCode
    }

    func test_performPost_retriesRetryableStatusUntilAttemptsAreExhausted() {
        var requestCount = 0
        let statusCode = runPerformPost(statusCode: 500) { requestCount += 1 }

        XCTAssertEqual(statusCode, 500)
        XCTAssertEqual(requestCount, maxRetries + 1, "initial attempt plus \(maxRetries) retries")
    }

    func test_performPost_doesNotRetryRetryableStatusWhenRetryDisabled() {
        var requestCount = 0
        let statusCode = runPerformPost(statusCode: 500, allowRetry: false) { requestCount += 1 }

        XCTAssertEqual(statusCode, 500)
        XCTAssertEqual(requestCount, 1, "allowRetry: false must send the POST at most once")
    }

    func test_performPost_doesNotRetryNonRetryableStatus() {
        var requestCount = 0
        let statusCode = runPerformPost(statusCode: 400) { requestCount += 1 }

        XCTAssertEqual(statusCode, 400)
        XCTAssertEqual(requestCount, 1, "a 400 fails the same way every time")
    }

    func test_sendDiagnostics_doesNotAttachSharedCookies() {
        let expectation = expectation(description: "diagnostics request observed")
        var capturedRequest: URLRequest?
        let originalEnvironment = config.environment
        let originalTagId = Rokt.shared.roktImplementation.roktTagId
        let originalClient = NetworkingHelper.shared.httpClient

        defer {
            config.environment = originalEnvironment
            Rokt.shared.roktImplementation.roktTagId = originalTagId
            NetworkingHelper.shared.httpClient = originalClient
            Mocker.removeAll()
        }

        Rokt.setEnvironment(environment: .Stage)
        Rokt.shared.roktImplementation.roktTagId = "test-tag-id"

        let diagnosticsURL = URL(string: diagnosticsResourceURL)!
        let cookie = HTTPCookie(properties: [
            .originURL: diagnosticsURL,
            .name: "rokt-session",
            .value: String(repeating: "x", count: 2000),
            .path: "/"
        ])!
        HTTPCookieStorage.shared.setCookie(cookie)
        defer { HTTPCookieStorage.shared.deleteCookie(cookie) }

        var mock = Mock(
            url: diagnosticsURL,
            dataType: .json,
            statusCode: 200,
            data: [.post: Data("{}".utf8)]
        )
        mock.onRequest = { request, _ in
            capturedRequest = request
        }
        mock.register()
        NetworkingHelper.shared.httpClient = makeMockHTTPClient()

        RoktNetWorkAPI.sendDiagnostics(params: ["code": "test"], success: {
            expectation.fulfill()
        }, failure: { _, _, _ in
            expectation.fulfill()
        })

        waitForExpectations(timeout: 2.0)

        XCTAssertEqual(capturedRequest?.httpMethod, "POST")
        XCTAssertEqual(capturedRequest?.httpShouldHandleCookies, false)
        XCTAssertNil(capturedRequest?.value(forHTTPHeaderField: "Cookie"))
    }

    func test_common_header_defaults() throws {
        let headers = NetworkingHelper.getCommonHeaders([:])

        XCTAssertNotNil(headers[RoktHeaderKeys.osType])
        XCTAssertNotNil(headers[RoktHeaderKeys.uiLocale])
        XCTAssertNotNil(headers[RoktHeaderKeys.osVersion])
        XCTAssertNotNil(headers[RoktHeaderKeys.deviceModel])
        XCTAssertNotNil(headers[RoktHeaderKeys.packageName])

        // Also check standard headers are present
        XCTAssertNotNil(headers[HTTPHeader.contentType])
        XCTAssertNotNil(headers[HTTPHeader.accept])
    }

    func test_initializePurchase_invokesFailure_whenTagIdMissing() {
        let expectation = expectation(description: "initializePurchase fails without tag id")
        let originalTagId = Rokt.shared.roktImplementation.roktTagId
        Rokt.shared.roktImplementation.roktTagId = nil

        defer {
            Rokt.shared.roktImplementation.roktTagId = originalTagId
        }

        let item = UpsellItem(
            cartItemId: "cart-id",
            catalogItemId: "catalog-id",
            quantity: 1,
            unitPrice: 9.99,
            totalPrice: 9.99,
            currency: "USD"
        )
        let shippingAttributes = ShippingAttributes(
            address1: "1 Main St",
            city: "New York",
            state: "NY",
            postalCode: "10001",
            country: "US"
        )

        RoktNetWorkAPI.initializePurchase(
            upsellItems: [item],
            shippingAttributes: shippingAttributes,
            success: { _ in
                XCTFail("Expected initializePurchase to fail when tag id is missing")
            },
            failure: { error, statusCode, response in
                let expectedError = "Missing Rokt tag ID for initialize-purchase request"
                XCTAssertEqual(error.localizedDescription, expectedError)
                XCTAssertNil(statusCode)
                XCTAssertEqual(response, expectedError)
                expectation.fulfill()
            }
        )

        waitForExpectations(timeout: 2.0)
    }

    func test_forwardPayment_invokesFailure_whenTagIdMissing() {
        let expectation = expectation(description: "forwardPayment fails without tag id")
        let originalTagId = Rokt.shared.roktImplementation.roktTagId
        Rokt.shared.roktImplementation.roktTagId = nil

        defer {
            Rokt.shared.roktImplementation.roktTagId = originalTagId
        }

        let item = UpsellItem(
            cartItemId: "cart-id",
            catalogItemId: "catalog-id",
            quantity: 1,
            unitPrice: 9.99,
            totalPrice: 9.99,
            currency: "USD"
        )
        let request = PurchaseRequest(
            totalUpsellPrice: 9.99,
            currency: "USD",
            upsellItems: [item],
            paymentDetails: PurchasePaymentDetails(token: nil, partnerPaymentReference: "ref-1"),
            fulfillmentDetails: nil
        )

        RoktNetWorkAPI.forwardPayment(
            request: request,
            success: { _ in
                XCTFail("Expected forwardPayment to fail when tag id is missing")
            },
            failure: { error, statusCode, response in
                let expectedError = "Missing Rokt tag ID for forward-payment request"
                XCTAssertEqual(error.localizedDescription, expectedError)
                XCTAssertNil(statusCode)
                XCTAssertEqual(response, expectedError)
                expectation.fulfill()
            }
        )

        waitForExpectations(timeout: 2.0)
    }

    func test_forwardPayment_decodesSuccess_andIncludesSessionIdHeader() {
        let expectation = expectation(description: "forwardPayment succeeds")
        var capturedRequest: URLRequest?
        let originalEnvironment = config.environment
        let originalTagId = Rokt.shared.roktImplementation.roktTagId

        defer {
            config.environment = originalEnvironment
            Rokt.shared.roktImplementation.roktTagId = originalTagId
            TxnSessionPersistence.clear(store: UserDefaultsTxnSessionStore())
        }

        Rokt.setEnvironment(environment: .Stage)
        Rokt.shared.roktImplementation.roktTagId = "test-tag-id"
        TxnSessionPersistence.seed(
            roktTagId: "test-tag-id",
            sessionId: "session-123",
            sessionToken: TxnSessionToken(
                token: "jwt",
                expiresAt: Int64(Date().addingTimeInterval(1800).timeIntervalSince1970 * 1000)
            )
        )

        let purchaseURL = URL(string: "https://apps.stage.rokt.com/rokt-mobile/v1/cart/purchase")!
        var mock = Mock(url: purchaseURL, dataType: .json, statusCode: 200, data: [
            .post: Data(#"{"success":true}"#.utf8)
        ])
        mock.onRequest = { request, _ in
            capturedRequest = request
        }
        mock.register()
        NetworkingHelper.shared.httpClient = makeMockHTTPClient()

        RoktNetWorkAPI.forwardPayment(
            request: makeForwardPaymentRequest(),
            success: { response in
                XCTAssertTrue(response.success)
                XCTAssertNil(response.reason)
                expectation.fulfill()
            },
            failure: { _, _, _ in
                XCTFail("Expected forwardPayment to decode a successful response")
            }
        )

        waitForExpectations(timeout: 2.0)

        XCTAssertEqual(capturedRequest?.httpMethod, "POST")
        XCTAssertEqual(
            capturedRequest?.allHTTPHeaderFields?[Self.headerSessionIdKey],
            "session-123"
        )
        XCTAssertEqual(
            capturedRequest?.allHTTPHeaderFields?[HTTPHeader.contentType],
            HTTPHeader.Value.applicationJSON
        )
    }

    func test_forwardPayment_includesSessionIdAndRawTokenHeaders_whenSessionTokenHasExpired() {
        let expectation = expectation(description: "forwardPayment succeeds")
        var capturedRequest: URLRequest?
        let originalEnvironment = config.environment
        let originalTagId = Rokt.shared.roktImplementation.roktTagId
        let originalHTTPClient = NetworkingHelper.shared.httpClient

        defer {
            config.environment = originalEnvironment
            Rokt.shared.roktImplementation.roktTagId = originalTagId
            NetworkingHelper.shared.httpClient = originalHTTPClient
            Mocker.removeAll()
            TxnSessionPersistence.clear(store: UserDefaultsTxnSessionStore())
        }

        Rokt.setEnvironment(environment: .Stage)
        Rokt.shared.roktImplementation.roktTagId = "test-tag-id"
        TxnSessionPersistence.seed(
            roktTagId: "test-tag-id",
            sessionId: "session-123",
            sessionToken: TxnSessionToken(
                token: Self.testCartJWT,
                expiresAt: Int64(Date().addingTimeInterval(-60).timeIntervalSince1970 * 1000)
            )
        )

        let purchaseURL = URL(string: "https://apps.stage.rokt.com/rokt-mobile/v1/cart/purchase")!
        var mock = Mock(url: purchaseURL, dataType: .json, statusCode: 200, data: [
            .post: Data(#"{"success":true}"#.utf8)
        ])
        mock.onRequest = { request, _ in
            capturedRequest = request
        }
        mock.register()
        NetworkingHelper.shared.httpClient = makeMockHTTPClient()

        RoktNetWorkAPI.forwardPayment(
            request: makeForwardPaymentRequest(),
            success: { _ in expectation.fulfill() },
            failure: { _, _, _ in
                XCTFail("Expected forwardPayment to decode a successful response")
            }
        )

        waitForExpectations(timeout: 2.0)

        XCTAssertEqual(capturedRequest?.value(forHTTPHeaderField: Self.headerSessionIdKey), "session-123")
        XCTAssertEqual(
            capturedRequest?.value(forHTTPHeaderField: Self.headerSessionTokenKey),
            Self.testCartJWT
        )
    }

    /// Regression: a legacy session id persisted days ago must never reach the wire. It has no
    /// expiry of its own, which is what produced `Session <id> is more than 2 days old` server-side.
    func test_forwardPayment_omitsSessionIdHeader_whenOnlyTheLegacySessionIdIsPresent() {
        let expectation = expectation(description: "forwardPayment succeeds")
        var capturedRequest: URLRequest?
        let originalEnvironment = config.environment
        let originalTagId = Rokt.shared.roktImplementation.roktTagId

        defer {
            config.environment = originalEnvironment
            Rokt.shared.roktImplementation.roktTagId = originalTagId
            Rokt.shared.roktImplementation.sessionManager.invalidateSession()
            TxnSessionPersistence.clear(store: UserDefaultsTxnSessionStore())
        }

        Rokt.setEnvironment(environment: .Stage)
        Rokt.shared.roktImplementation.roktTagId = "test-tag-id"
        TxnSessionPersistence.clear(store: UserDefaultsTxnSessionStore())
        Rokt.shared.roktImplementation.sessionManager
            .updateSessionId(newSessionId: "stale-session-from-days-ago")

        let purchaseURL = URL(string: "https://apps.stage.rokt.com/rokt-mobile/v1/cart/purchase")!
        var mock = Mock(url: purchaseURL, dataType: .json, statusCode: 200, data: [
            .post: Data(#"{"success":true}"#.utf8)
        ])
        mock.onRequest = { request, _ in
            capturedRequest = request
        }
        mock.register()
        NetworkingHelper.shared.httpClient = makeMockHTTPClient()

        RoktNetWorkAPI.forwardPayment(
            request: makeForwardPaymentRequest(),
            success: { _ in expectation.fulfill() },
            failure: { _, _, _ in
                XCTFail("Expected forwardPayment to decode a successful response")
            }
        )

        waitForExpectations(timeout: 2.0)

        XCTAssertNil(capturedRequest?.allHTTPHeaderFields?[Self.headerSessionIdKey])
    }

    func test_forwardPayment_invokesFailure_whenResponseCannotBeDecoded() {
        let expectation = expectation(description: "forwardPayment decode failure")
        let originalEnvironment = config.environment
        let originalTagId = Rokt.shared.roktImplementation.roktTagId

        defer {
            config.environment = originalEnvironment
            Rokt.shared.roktImplementation.roktTagId = originalTagId
        }

        Rokt.setEnvironment(environment: .Stage)
        Rokt.shared.roktImplementation.roktTagId = "test-tag-id"

        let purchaseURL = URL(string: "https://apps.stage.rokt.com/rokt-mobile/v1/cart/purchase")!
        let mock = Mock(url: purchaseURL, dataType: .json, statusCode: 200, data: [
            .post: Data(#"{"reason":"missing success"}"#.utf8)
        ])
        mock.register()
        NetworkingHelper.shared.httpClient = makeMockHTTPClient()

        RoktNetWorkAPI.forwardPayment(
            request: makeForwardPaymentRequest(),
            success: { _ in
                XCTFail("Expected forwardPayment to fail when decoding invalid JSON")
            },
            failure: { error, statusCode, response in
                XCTAssertEqual(
                    error.localizedDescription,
                    "Failed to parse forward-payment response"
                )
                XCTAssertEqual(statusCode, 200)
                XCTAssertEqual(response, "Failed to parse response")
                expectation.fulfill()
            }
        )

        waitForExpectations(timeout: 2.0)
    }

    func test_RoktAPIHelper_forwardPayment_usesNetworkPath_outsideMockEnvironment() {
        let expectation = expectation(description: "RoktAPIHelper forwards to network API")
        let originalEnvironment = config.environment
        let originalTagId = Rokt.shared.roktImplementation.roktTagId

        defer {
            config.environment = originalEnvironment
            Rokt.shared.roktImplementation.roktTagId = originalTagId
        }

        Rokt.setEnvironment(environment: .Stage)
        Rokt.shared.roktImplementation.roktTagId = "test-tag-id"

        let purchaseURL = URL(string: "https://apps.stage.rokt.com/rokt-mobile/v1/cart/purchase")!
        let mock = Mock(url: purchaseURL, dataType: .json, statusCode: 200, data: [
            .post: Data(#"{"success":false,"reason":"Declined"}"#.utf8)
        ])
        mock.register()
        NetworkingHelper.shared.httpClient = makeMockHTTPClient()

        RoktAPIHelper.forwardPayment(
            request: makeForwardPaymentRequest(),
            success: { response in
                XCTAssertFalse(response.success)
                XCTAssertEqual(response.reason, "Declined")
                expectation.fulfill()
            },
            failure: { _, _, _ in
                XCTFail("Expected RoktAPIHelper.forwardPayment to use the network path")
            }
        )

        waitForExpectations(timeout: 2.0)
    }

    func test_forwardPayment_includesRawSessionTokenHeader_whenUsableJWTIsPersisted() {
        let expectation = expectation(description: "forwardPayment includes rokt-session-token")
        var capturedRequest: URLRequest?
        let originalEnvironment = config.environment
        let originalTagId = Rokt.shared.roktImplementation.roktTagId
        let originalHTTPClient = NetworkingHelper.shared.httpClient

        defer {
            config.environment = originalEnvironment
            Rokt.shared.roktImplementation.roktTagId = originalTagId
            NetworkingHelper.shared.httpClient = originalHTTPClient
            Mocker.removeAll()
            TxnSessionPersistence.clear(store: UserDefaultsTxnSessionStore())
        }

        Rokt.setEnvironment(environment: .Stage)
        Rokt.shared.roktImplementation.roktTagId = "test-tag-id"
        TxnSessionPersistence.seed(
            roktTagId: "test-tag-id",
            sessionId: "session-123",
            sessionToken: TxnSessionToken(
                token: Self.testCartJWT,
                expiresAt: Int64(Date().addingTimeInterval(1800).timeIntervalSince1970 * 1000)
            )
        )

        let purchaseURL = URL(string: "https://apps.stage.rokt.com/rokt-mobile/v1/cart/purchase")!
        var mock = Mock(url: purchaseURL, dataType: .json, statusCode: 200, data: [
            .post: Data(#"{"success":true}"#.utf8)
        ])
        mock.onRequest = { request, _ in
            capturedRequest = request
        }
        mock.register()
        NetworkingHelper.shared.httpClient = makeMockHTTPClient()

        RoktNetWorkAPI.forwardPayment(
            request: makeForwardPaymentRequest(),
            success: { response in
                XCTAssertTrue(response.success)
                expectation.fulfill()
            },
            failure: { _, _, _ in
                XCTFail("Expected forwardPayment to succeed")
            }
        )

        waitForExpectations(timeout: 2.0)

        XCTAssertEqual(capturedRequest?.value(forHTTPHeaderField: Self.headerSessionIdKey), "session-123")
        XCTAssertEqual(
            capturedRequest?.value(forHTTPHeaderField: Self.headerSessionTokenKey),
            Self.testCartJWT
        )
    }

    func test_initializePurchase_includesRawSessionTokenHeader_whenUsableJWTIsPersisted() {
        let expectation = expectation(description: "initializePurchase includes rokt-session-token")
        var capturedRequest: URLRequest?
        let originalEnvironment = config.environment
        let originalTagId = Rokt.shared.roktImplementation.roktTagId
        let originalHTTPClient = NetworkingHelper.shared.httpClient

        defer {
            config.environment = originalEnvironment
            Rokt.shared.roktImplementation.roktTagId = originalTagId
            NetworkingHelper.shared.httpClient = originalHTTPClient
            Mocker.removeAll()
            TxnSessionPersistence.clear(store: UserDefaultsTxnSessionStore())
        }

        Rokt.setEnvironment(environment: .Stage)
        Rokt.shared.roktImplementation.roktTagId = "test-tag-id"
        TxnSessionPersistence.seed(
            roktTagId: "test-tag-id",
            sessionId: "session-123",
            sessionToken: TxnSessionToken(
                token: Self.testCartJWT,
                expiresAt: Int64(Date().addingTimeInterval(1800).timeIntervalSince1970 * 1000)
            )
        )

        let initURL = URL(string: "https://apps.stage.rokt.com/rokt-mobile/v1/cart/initialize-purchase")!
        let responseBody = Data("""
        {
          "success": true,
          "totalUpsellPrice": 9.99,
          "currency": "USD",
          "upsellItems": [{
            "cartItemId": "cart-id",
            "catalogItemId": "catalog-id",
            "quantity": 1,
            "unitPrice": 9.99,
            "totalPrice": 9.99,
            "currency": "USD"
          }],
          "paymentDetails": {
            "gateway": "stripe",
            "merchantAccountId": "acct",
            "clientSecret": "secret",
            "shippingCost": 0,
            "tax": 0,
            "totalAmount": 9.99
          }
        }
        """.utf8)
        var mock = Mock(url: initURL, dataType: .json, statusCode: 200, data: [.post: responseBody])
        mock.onRequest = { request, _ in
            capturedRequest = request
        }
        mock.register()
        NetworkingHelper.shared.httpClient = makeMockHTTPClient()

        let item = UpsellItem(
            cartItemId: "cart-id",
            catalogItemId: "catalog-id",
            quantity: 1,
            unitPrice: 9.99,
            totalPrice: 9.99,
            currency: "USD"
        )
        let shippingAttributes = ShippingAttributes(
            address1: "1 Main St",
            city: "New York",
            state: "NY",
            postalCode: "10001",
            country: "US"
        )

        RoktNetWorkAPI.initializePurchase(
            upsellItems: [item],
            shippingAttributes: shippingAttributes,
            success: { response in
                XCTAssertTrue(response.success)
                expectation.fulfill()
            },
            failure: { _, _, _ in
                XCTFail("Expected initializePurchase to succeed")
            }
        )

        waitForExpectations(timeout: 2.0)

        XCTAssertEqual(capturedRequest?.value(forHTTPHeaderField: Self.headerSessionIdKey), "session-123")
        XCTAssertEqual(
            capturedRequest?.value(forHTTPHeaderField: Self.headerSessionTokenKey),
            Self.testCartJWT
        )
    }

    func test_sendDiagnostics_omitsSessionTokenHeader_evenWhenUsableJWTIsPersisted() {
        let expectation = expectation(description: "sendDiagnostics omits rokt-session-token")
        var capturedRequest: URLRequest?
        let originalEnvironment = config.environment
        let originalTagId = Rokt.shared.roktImplementation.roktTagId
        let originalHTTPClient = NetworkingHelper.shared.httpClient

        defer {
            config.environment = originalEnvironment
            Rokt.shared.roktImplementation.roktTagId = originalTagId
            NetworkingHelper.shared.httpClient = originalHTTPClient
            Mocker.removeAll()
            TxnSessionPersistence.clear(store: UserDefaultsTxnSessionStore())
        }

        Rokt.setEnvironment(environment: .Stage)
        Rokt.shared.roktImplementation.roktTagId = "test-tag-id"
        TxnSessionPersistence.seed(
            roktTagId: "test-tag-id",
            sessionId: "session-123",
            sessionToken: TxnSessionToken(
                token: Self.testCartJWT,
                expiresAt: Int64(Date().addingTimeInterval(1800).timeIntervalSince1970 * 1000)
            )
        )

        let diagURL = URL(string: "https://apps.stage.rokt.com/rokt-mobile/v1/diagnostics")!
        var mock = Mock(url: diagURL, dataType: .json, statusCode: 200, data: [.post: Data("{}".utf8)])
        mock.onRequest = { request, _ in
            capturedRequest = request
        }
        mock.register()
        NetworkingHelper.shared.httpClient = makeMockHTTPClient()

        RoktNetWorkAPI.sendDiagnostics(
            params: ["message": "test"],
            success: { expectation.fulfill() },
            failure: { _, _, _ in
                XCTFail("Expected sendDiagnostics to succeed")
            }
        )

        waitForExpectations(timeout: 2.0)

        XCTAssertEqual(capturedRequest?.value(forHTTPHeaderField: Self.headerSessionIdKey), "session-123")
        XCTAssertNil(capturedRequest?.value(forHTTPHeaderField: Self.headerSessionTokenKey))
        let hasSessionTokenHeader = capturedRequest?.allHTTPHeaderFields?.keys.contains {
            $0.caseInsensitiveCompare(Self.headerSessionTokenKey) == .orderedSame
        } ?? false
        XCTAssertFalse(hasSessionTokenHeader)
    }

    func test_forwardPayment_doesNotAutoRetryOnServerError() {
        let expectation = expectation(description: "forwardPayment fails after single attempt on 503")
        let originalEnvironment = config.environment
        let originalTagId = Rokt.shared.roktImplementation.roktTagId
        let originalClient = NetworkingHelper.shared.httpClient

        defer {
            config.environment = originalEnvironment
            Rokt.shared.roktImplementation.roktTagId = originalTagId
            NetworkingHelper.shared.httpClient = originalClient
            Mocker.removeAll()
        }

        Rokt.setEnvironment(environment: .Stage)
        Rokt.shared.roktImplementation.roktTagId = "test-tag-id"

        var requestCount = 0
        let purchaseURL = URL(string: "https://apps.stage.rokt.com/rokt-mobile/v1/cart/purchase")!
        var mock = Mock(url: purchaseURL, dataType: .json, statusCode: 503, data: [.post: Data("{}".utf8)])
        mock.onRequest = { _, _ in
            requestCount += 1
        }
        mock.register()
        NetworkingHelper.shared.httpClient = makeMockHTTPClient()

        var failureStatusCode: Int?
        RoktNetWorkAPI.forwardPayment(
            request: makeForwardPaymentRequest(),
            success: { _ in
                XCTFail("Expected forwardPayment to report 503 as failure")
            },
            failure: { _, statusCode, _ in
                failureStatusCode = statusCode
                expectation.fulfill()
            }
        )

        waitForExpectations(timeout: 5.0)

        XCTAssertEqual(failureStatusCode, 503)
        XCTAssertEqual(requestCount, 1, "Charging POST must not auto-retry on 5xx")
    }
}
