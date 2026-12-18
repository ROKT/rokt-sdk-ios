import XCTest
@testable import Rokt_Widget

final class TestTxnEventService: XCTestCase {

    private var now: Date!
    private var sessionManager: TxnSessionManager!
    private var httpClient: MockTxnEventsHTTPClient!

    override func setUp() {
        super.setUp()
        now = Date(timeIntervalSince1970: 1_000_000)
        sessionManager = TxnSessionManager(clock: { self.now })
        httpClient = MockTxnEventsHTTPClient()
    }

    override func tearDown() {
        now = nil
        sessionManager = nil
        httpClient = nil
        super.tearDown()
    }

    private func makeService(
        environment: Environment = .Prod,
        deviceHeaders: [String: String] = ["rokt-os-type": "iOS"],
        maxRetries: Int = 3,
        pendingStore: TxnPendingEventStoring? = nil,
        sleep: @escaping (TimeInterval) async throws -> Void = { _ in }
    ) -> TxnEventService {
        TxnEventService(
            environment: environment,
            accountId: "account-1",
            sdkVersion: "5.2.2",
            sessionManager: sessionManager,
            httpClient: httpClient,
            deviceHeaders: deviceHeaders,
            maxRetries: maxRetries,
            baseBackoff: 0,
            pendingStore: pendingStore,
            sleep: sleep
        )
    }

    private func storeValidToken(_ token: String = "stored-jwt") async {
        let expiryMs = Int64(now.addingTimeInterval(1800).timeIntervalSince1970 * 1000)
        await sessionManager.update(sessionId: "session-1", sessionToken: TxnSessionToken(token: token, expiresAt: expiryMs))
    }

    private func rotatedResponse(token: String = "rotated-jwt", expiresAtMs: Int64? = nil) -> Data {
        let expiryMs = expiresAtMs ?? Int64(now.addingTimeInterval(3600).timeIntervalSince1970 * 1000)
        return Data(
            """
            {
              "session_token": { "token": "\(token)", "expires_at": \(expiryMs) },
              "event_ids": ["event-1"]
            }
            """.utf8
        )
    }

    private func sampleEvents() -> [TxnEvent] {
        [TxnEvent(eventType: "impression", instanceId: "instance-1", timestamp: 1_700_000_000_000, data: ["k": "v"])]
    }

    // MARK: - Replay of a batch that outlived its session

    /// A replay identifies its session in the body, not the header.
    func test_replay_sendsSessionIdWithoutAuthorizationHeader() async throws {
        await storeValidToken("live-jwt")

        try await makeService().replay(events: sampleEvents(), sessionId: "session-old")

        XCTAssertNil(httpClient.capturedHeaders.first?["Authorization"])
        let events = httpClient.capturedBodies.first?["events"] as? [[String: Any]]
        XCTAssertEqual(events?.first?["session_id"] as? String, "session-old")
        XCTAssertEqual(httpClient.capturedBodies.first?["single_session"] as? Bool, true)
    }

    /// The live session must be untouched by a replay of an older one.
    func test_replay_doesNotAdoptRotatedTokenIntoCurrentSession() async throws {
        await storeValidToken("live-jwt")
        httpClient.results = [.success(status: 202, data: rotatedResponse())]

        try await makeService().replay(events: sampleEvents(), sessionId: "session-old")

        let header = await sessionManager.authorizationHeader
        XCTAssertEqual(header, "Bearer live-jwt")
    }

    /// A 401 on an unauthenticated replay must not tear down the current session.
    func test_replay_401_doesNotClearCurrentSession() async {
        await storeValidToken("live-jwt")
        httpClient.results = [.status(401)]

        do {
            try await makeService().replay(events: sampleEvents(), sessionId: "session-old")
            XCTFail("Expected the 401 to surface")
        } catch {
            // Expected.
        }

        let header = await sessionManager.authorizationHeader
        XCTAssertEqual(header, "Bearer live-jwt", "A replay 401 must not drop the live session")
    }

    /// A live send that fails records the session and account tag it belongs to, so the eventual replay is bound.
    func test_send_failure_persistsBatchBoundToCurrentSession() async {
        await storeValidToken()
        let store = SpyTxnPendingEventStore()
        httpClient.results = [.status(503)]

        try? await makeService(pendingStore: store).send(events: sampleEvents())

        XCTAssertEqual(store.persistedSessionIds, ["session-1"])
        XCTAssertEqual(store.persistedTagIds, ["account-1"])
    }

    func test_send_multiChunkRecoverableFailure_persistsFailedAndLaterChunksInOrder() async {
        await storeValidToken()
        let store = SpyTxnPendingEventStore()
        // First chunk (25 events) succeeds; second chunk (25 events) exhausts retries on 503.
        httpClient.results = [.success(status: 202, data: rotatedResponse()), .status(503)]

        do {
            try await makeService(maxRetries: 1, pendingStore: store).send(events: events(60))
            XCTFail("Expected send to fail on second chunk")
        } catch let error as TxnEventService.TxnEventError {
            XCTAssertEqual(error, .unexpectedStatusCode(503))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // Chunk 1 was delivered; chunks 2 (25) and 3 (10) must be persisted together in order.
        XCTAssertEqual(store.persistedBatches.map(\.count), [35])
        XCTAssertEqual(store.persistedBatches.first?.first?.instanceId, "instance-25")
        XCTAssertEqual(store.persistedBatches.first?.last?.instanceId, "instance-59")
        XCTAssertEqual(store.persistedSessionIds, ["session-1"])
        XCTAssertEqual(store.persistedTagIds, ["account-1"])
    }

    func test_send_multiChunkNonRetryableFailure_doesNotPersistRemainingChunks() async {
        let store = SpyTxnPendingEventStore()
        httpClient.results = [.status(400)]

        do {
            try await makeService(pendingStore: store).send(events: events(60))
            XCTFail("Expected send to fail on first chunk")
        } catch let error as TxnEventService.TxnEventError {
            XCTAssertEqual(error, .unexpectedStatusCode(400))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertTrue(store.persistedBatches.isEmpty)
    }

    func test_send_passesPerRequestTimeoutWithoutMutatingSharedSession() async throws {
        httpClient.results = [.success(status: 202, data: rotatedResponse())]

        try await makeService().send(events: sampleEvents())

        XCTAssertEqual(httpClient.capturedRequestTimeouts, [7])
        XCTAssertEqual(httpClient.updateTimeoutCallCount, 0)
    }

    /// A replay that fails again must keep its original binding rather than degrade to unbound.
    func test_replay_failure_reBindsToOriginalSession() async {
        await storeValidToken()
        let store = SpyTxnPendingEventStore()
        httpClient.results = [.status(503)]

        try? await makeService(pendingStore: store).replay(events: sampleEvents(), sessionId: "session-old")

        XCTAssertEqual(store.persistedSessionIds, ["session-old"])
    }

    /// A rotated token with a far-future expiry is adopted, and the persisted expiry is bounded.
    func test_send_rotatedTokenWithFarFutureExpiry_isAdoptedAndBounded() async throws {
        let store = InMemoryTxnSessionStore()
        sessionManager = TxnSessionManager(roktTagId: "tag-1", store: store, clock: { self.now })
        await storeValidToken()
        httpClient.results = [.success(status: 202, data: rotatedResponse(expiresAtMs: Int64.max))]

        try await makeService().send(events: sampleEvents())

        let header = await sessionManager.authorizationHeader
        XCTAssertEqual(header, "Bearer rotated-jwt")
        guard let persisted = store.string(forKey: TxnSessionStoreKeys.expiresAt).flatMap(Int64.init) else {
            XCTFail("expected an integer epoch-ms expiry in the store")
            return
        }
        let capMs = Int64(now.addingTimeInterval(TxnSessionPersistence.maxTokenTTL).timeIntervalSince1970 * 1000)
        XCTAssertLessThanOrEqual(persisted, capMs)
    }

    func test_send_success_rotatesSessionToken() async throws {
        await storeValidToken()
        httpClient.results = [.success(status: 202, data: rotatedResponse())]

        try await makeService().send(events: sampleEvents())

        let header = await sessionManager.authorizationHeader
        XCTAssertEqual(header, "Bearer rotated-jwt")
        XCTAssertEqual(httpClient.callCount, 1)
    }

    func test_send_withValidToken_attachesAuthorizationAndDeviceHeaders() async throws {
        await storeValidToken()
        httpClient.results = [.success(status: 202, data: rotatedResponse())]

        try await makeService(deviceHeaders: [
            "rokt-os-type": "iOS",
            "rokt-package-name": "com.rokt.test",
            "rokt-package-version": "1.2.3"
        ]).send(events: sampleEvents())

        XCTAssertEqual(httpClient.capturedHeaders.first?["Authorization"], "Bearer stored-jwt")
        XCTAssertEqual(httpClient.capturedHeaders.first?["rokt-account-id"], "account-1")
        XCTAssertEqual(httpClient.capturedHeaders.first?["rokt-os-type"], "iOS")
        XCTAssertEqual(httpClient.capturedHeaders.first?["rokt-package-name"], "com.rokt.test")
        XCTAssertEqual(httpClient.capturedHeaders.first?["rokt-package-version"], "1.2.3")
        XCTAssertNil(httpClient.capturedHeaders.first?["rokt-txn-shadow"])
    }

    func test_send_withoutToken_omitsAuthorization() async throws {
        httpClient.results = [.success(status: 202, data: rotatedResponse())]

        try await makeService().send(events: sampleEvents())

        XCTAssertNil(httpClient.capturedHeaders.first?["Authorization"])
    }

    func test_send_responseWithoutSessionToken_leavesTokenUnchanged() async throws {
        await storeValidToken("keep-jwt")
        httpClient.results = [.success(status: 202, data: Data(#"{ "event_ids": ["event-1"] }"#.utf8))]

        try await makeService().send(events: sampleEvents())

        let header = await sessionManager.authorizationHeader
        XCTAssertEqual(header, "Bearer keep-jwt")
    }

    func test_send_retriesOnTransient5xx_thenSucceeds() async throws {
        httpClient.results = [.status(500), .status(503), .success(status: 202, data: rotatedResponse())]

        try await makeService().send(events: sampleEvents())

        XCTAssertEqual(httpClient.callCount, 3)
    }

    func test_send_retriesOn429_thenSucceeds() async throws {
        httpClient.results = [.status(429), .success(status: 202, data: rotatedResponse())]

        try await makeService().send(events: sampleEvents())

        XCTAssertEqual(httpClient.callCount, 2)
    }

    func test_send_retriesOn408_thenSucceeds() async throws {
        httpClient.results = [.status(408), .success(status: 202, data: rotatedResponse())]

        try await makeService().send(events: sampleEvents())

        XCTAssertEqual(httpClient.callCount, 2)
    }

    func test_send_honorsRetryAfterHeader_overExponentialBackoff() async throws {
        var recordedDelays: [TimeInterval] = []
        let service = makeService(sleep: { recordedDelays.append($0) })
        httpClient.results = [.statusWithHeaders(429, ["Retry-After": "2"]),
                              .success(status: 202, data: rotatedResponse())]

        try await service.send(events: sampleEvents())

        XCTAssertEqual(httpClient.callCount, 2)
        XCTAssertEqual(recordedDelays, [2.0])
    }

    func test_send_retryAfterMalformed_fallsBackToBackoff() async throws {
        var recordedDelays: [TimeInterval] = []
        let service = makeService(sleep: { recordedDelays.append($0) })
        // Non-numeric (HTTP-date) Retry-After is not honored; backoff is used instead.
        // baseBackoff is 0 in tests, so the fallback delay is 0 rather than the header value.
        httpClient.results = [.statusWithHeaders(503, ["Retry-After": "Wed, 21 Oct 2025 07:28:00 GMT"]),
                              .success(status: 202, data: rotatedResponse())]

        try await service.send(events: sampleEvents())

        XCTAssertEqual(httpClient.callCount, 2)
        XCTAssertEqual(recordedDelays, [0.0])
    }

    /// `Double.init` parses these; a non-finite delay falls back to backoff like the malformed case.
    func test_send_retryAfterNonFinite_fallsBackToBackoff() async throws {
        for raw in ["inf", "infinity", "Infinity", "nan", "-inf"] {
            var recordedDelays: [TimeInterval] = []
            httpClient = MockTxnEventsHTTPClient()
            let service = makeService(sleep: { recordedDelays.append($0) })
            httpClient.results = [.statusWithHeaders(429, ["Retry-After": raw]),
                                  .success(status: 202, data: rotatedResponse())]

            try await service.send(events: sampleEvents())

            XCTAssertEqual(httpClient.callCount, 2, raw)
            XCTAssertEqual(recordedDelays, [0.0], raw)
        }
    }

    /// A delay past the ceiling is clamped rather than dropped, so a rate-limiting gateway is still paced.
    func test_send_retryAfterAboveCeiling_isClamped() async throws {
        for raw in ["20000000000", "1e300", "999999", "60.5"] {
            var recordedDelays: [TimeInterval] = []
            httpClient = MockTxnEventsHTTPClient()
            let service = makeService(sleep: { recordedDelays.append($0) })
            httpClient.results = [.statusWithHeaders(503, ["Retry-After": raw]),
                                  .success(status: 202, data: rotatedResponse())]

            try await service.send(events: sampleEvents())

            XCTAssertEqual(httpClient.callCount, 2, raw)
            XCTAssertEqual(recordedDelays, [TxnEventService.maxRetryAfterDelay], raw)
        }
    }

    func test_send_retryAfterWithinCeiling_isHonoredUnchanged() async throws {
        var recordedDelays: [TimeInterval] = []
        let service = makeService(sleep: { recordedDelays.append($0) })
        httpClient.results = [.statusWithHeaders(429, ["Retry-After": "2.5"]),
                              .success(status: 202, data: rotatedResponse())]

        try await service.send(events: sampleEvents())

        XCTAssertEqual(recordedDelays, [2.5])
    }

    func test_send_retryAfterNegative_fallsBackToBackoff() async throws {
        var recordedDelays: [TimeInterval] = []
        let service = makeService(sleep: { recordedDelays.append($0) })
        httpClient.results = [.statusWithHeaders(429, ["Retry-After": "-1"]),
                              .success(status: 202, data: rotatedResponse())]

        try await service.send(events: sampleEvents())

        XCTAssertEqual(httpClient.callCount, 2)
        XCTAssertEqual(recordedDelays, [0.0])
    }

    func test_send_retriesOnTimeout_thenSucceeds() async throws {
        httpClient.results = [.transport(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)),
                              .success(status: 202, data: rotatedResponse())]

        try await makeService().send(events: sampleEvents())

        XCTAssertEqual(httpClient.callCount, 2)
    }

    func test_send_retriesWhenOffline_thenSucceeds() async throws {
        // A device that is offline surfaces NSURLErrorNotConnectedToInternet; treat it as a
        // transient transport failure so the batch is retried rather than dropped.
        httpClient.results = [.transport(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)),
                              .success(status: 202, data: rotatedResponse())]

        try await makeService().send(events: sampleEvents())

        XCTAssertEqual(httpClient.callCount, 2)
    }

    func test_send_exhaustsRetries_throwsUnexpectedStatus() async {
        httpClient.results = [.status(503)]

        do {
            try await makeService(maxRetries: 3).send(events: sampleEvents())
            XCTFail("Expected send to fail after exhausting retries")
        } catch let error as TxnEventService.TxnEventError {
            XCTAssertEqual(error, .unexpectedStatusCode(503))
            XCTAssertEqual(httpClient.callCount, 4)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func test_send_nonRetryableStatus_doesNotRetry() async {
        httpClient.results = [.status(400)]

        do {
            try await makeService().send(events: sampleEvents())
            XCTFail("Expected send to fail on 400")
        } catch let error as TxnEventService.TxnEventError {
            XCTAssertEqual(error, .unexpectedStatusCode(400))
            XCTAssertEqual(httpClient.callCount, 1)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func test_send_unauthorized_dropsSessionAndDoesNotRetry() async {
        await storeValidToken()
        // A 401 is a forged/corrupted token (the recoverable expired case returns 200), so it is
        // not retried: the batch is dropped and the bad session cleared.
        httpClient.results = [.status(401)]

        do {
            try await makeService().send(events: sampleEvents())
            XCTFail("Expected send to fail on 401")
        } catch let error as TxnEventService.TxnEventError {
            XCTAssertEqual(error, .unexpectedStatusCode(401))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let header = await sessionManager.authorizationHeader
        let sessionId = await sessionManager.currentSessionId
        XCTAssertNil(header)
        XCTAssertNil(sessionId)
        XCTAssertEqual(httpClient.callCount, 1)
    }

    private func events(_ count: Int) -> [TxnEvent] {
        (0..<count).map { index in
            TxnEvent(eventType: "impression", instanceId: "instance-\(index)", timestamp: 1_700_000_000_000, data: ["k": "v"])
        }
    }

    func test_send_chunksEventsIntoBatchesOfMax25() async throws {
        // 60 events -> batches of 25, 25, 10 sent as separate requests.
        try await makeService().send(events: events(60))

        XCTAssertEqual(httpClient.callCount, 3)
        XCTAssertEqual(httpClient.capturedEventCounts, [25, 25, 10])
    }

    func test_send_countAtCap_sendsSingleRequest() async throws {
        try await makeService().send(events: events(TxnEventService.maxEventsPerBatch))

        XCTAssertEqual(httpClient.callCount, 1)
        XCTAssertEqual(httpClient.capturedEventCounts, [TxnEventService.maxEventsPerBatch])
    }

    func test_send_chunkFailure_propagatesAndStopsSubsequentBatches() async {
        // First batch exhausts retries on 400 (non-retryable); later batches must not be sent.
        httpClient.results = [.status(400)]

        do {
            try await makeService().send(events: events(60))
            XCTFail("Expected send to fail on first batch")
        } catch let error as TxnEventService.TxnEventError {
            XCTAssertEqual(error, .unexpectedStatusCode(400))
            XCTAssertEqual(httpClient.callCount, 1)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func test_send_exhaustedRecoverableFailure_persistsBatchForReplay() async {
        let store = SpyTxnPendingEventStore()
        httpClient.results = [.status(503)]

        do {
            try await makeService(pendingStore: store).send(events: sampleEvents())
            XCTFail("Expected send to fail after exhausting retries")
        } catch {
            XCTAssertEqual(store.persistedBatches.count, 1)
            XCTAssertEqual(store.persistedBatches.first?.first?.instanceId, "instance-1")
        }
    }

    /// Background flush often races OS network suspension; offline/transport failures must
    /// persist for replay the same way exhausted 5xx does (#250 → #251 handoff).
    func test_send_exhaustedTransportFailure_persistsBatchForReplay() async {
        let store = SpyTxnPendingEventStore()
        let offline = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorNotConnectedToInternet,
            userInfo: nil
        )
        httpClient.results = [.transport(offline)]

        do {
            try await makeService(pendingStore: store).send(events: sampleEvents())
            XCTFail("Expected send to fail after exhausting transport retries")
        } catch {
            XCTAssertEqual(store.persistedBatches.count, 1)
            XCTAssertEqual(store.persistedBatches.first?.first?.instanceId, "instance-1")
        }
    }

    func test_send_nonRetryableFailure_doesNotPersist() async {
        let store = SpyTxnPendingEventStore()
        httpClient.results = [.status(400)]

        do {
            try await makeService(pendingStore: store).send(events: sampleEvents())
            XCTFail("Expected send to fail on 400")
        } catch {
            XCTAssertTrue(store.persistedBatches.isEmpty)
        }
    }

    func test_send_unauthorized_doesNotPersist() async {
        await storeValidToken()
        let store = SpyTxnPendingEventStore()
        httpClient.results = [.status(401)]

        do {
            try await makeService(pendingStore: store).send(events: sampleEvents())
            XCTFail("Expected send to fail on 401")
        } catch {
            XCTAssertTrue(store.persistedBatches.isEmpty)
        }
    }

    func test_send_success_doesNotPersist() async throws {
        let store = SpyTxnPendingEventStore()
        httpClient.results = [.success(status: 202, data: rotatedResponse())]

        try await makeService(pendingStore: store).send(events: sampleEvents())

        XCTAssertTrue(store.persistedBatches.isEmpty)
    }

    func test_send_emptyEvents_skipsRequest() async throws {
        try await makeService().send(events: [])

        XCTAssertEqual(httpClient.callCount, 0)
    }

    func test_send_invalidBaseURL_throws() async {
        let service = makeService(environment: .custom(baseURL: "ht tp://bad url"))

        do {
            try await service.send(events: sampleEvents())
            XCTFail("Expected invalid base URL to fail")
        } catch let error as TxnEventService.TxnEventError {
            XCTAssertEqual(error, .invalidBaseURL)
            XCTAssertEqual(httpClient.callCount, 0)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

private final class SpyTxnPendingEventStore: TxnPendingEventStoring {
    private(set) var persistedBatches: [[TxnEvent]] = []
    private(set) var persistedSessionIds: [String?] = []
    private(set) var persistedTagIds: [String?] = []
    var batchesToDrain: [TxnPendingEventBatch] = []

    func persist(events: [TxnEvent], sessionId: String?, tagId: String?) {
        persistedBatches.append(events)
        persistedSessionIds.append(sessionId)
        persistedTagIds.append(tagId)
    }

    func drainValid() -> [TxnPendingEventBatch] {
        defer { batchesToDrain = [] }
        return batchesToDrain
    }
}
