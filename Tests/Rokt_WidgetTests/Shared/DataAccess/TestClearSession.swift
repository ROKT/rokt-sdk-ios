import XCTest
@testable import Rokt_Widget

/// Covers `Rokt.clearSession()` wiring: legacy session teardown, real-time event cleanup,
/// idempotency, and session-bound replay. The store itself is tested in `TestTxnSessionManager`.
final class TestClearSession: XCTestCase {

    private var userDefaults: UserDefaults!
    private var managedSession: MockManagedSession!
    private var implementation: RoktInternalImplementation!

    override func setUp() {
        super.setUp()
        userDefaults = UserDefaults(suiteName: #file)
        userDefaults.removePersistentDomain(forName: #file)
        managedSession = MockManagedSession()
        implementation = RoktInternalImplementation(
            sessionManager: SessionManager(
                managedSessions: [managedSession],
                userDefaults: userDefaults
            )
        )
        RoktLogger.shared.sessionId = nil
    }

    override func tearDown() {
        userDefaults.removePersistentDomain(forName: #file)
        userDefaults = nil
        managedSession = nil
        implementation = nil
        RoktLogger.shared.sessionId = nil
        super.tearDown()
    }

    // MARK: - Reset scope

    /// The core invariant: no stored token afterwards, so the next offers call mints a session.
    func test_clearSession_dropsThePersistedTxnSession() async {
        let store = InMemoryTxnStore()
        implementation.txnSessionStore = store
        implementation.roktTagId = "tag-1"
        let manager = TxnSessionManager(roktTagId: "tag-1", store: store)
        await manager.update(
            sessionId: "session-a",
            sessionToken: TxnSessionToken(token: "jwt-a", expiresAt: farFutureExpiryMs)
        )

        implementation.clearSession()

        // Nothing left for the next placement to authenticate with.
        let next = TxnSessionManager(roktTagId: "tag-1", store: store)
        let sessionId = await next.currentSessionId
        let header = await next.authorizationHeader
        XCTAssertNil(sessionId)
        XCTAssertNil(header)
    }

    /// `setSession` seeds the same keys `clearSession` wipes; a kiosk reset must drop the handoff.
    func test_clearSession_dropsSeededHandoffSession() async {
        let store = InMemoryTxnStore()
        implementation.txnSessionStore = store
        implementation.roktTagId = "tag-1"
        TxnSessionPersistence.seed(
            roktTagId: "tag-1",
            sessionId: "webview-sid",
            sessionToken: TxnSessionToken(token: "webview-jwt", expiresAt: farFutureExpiryMs),
            store: store
        )

        implementation.clearSession()

        let next = TxnSessionManager(roktTagId: "tag-1", store: store)
        let sessionId = await next.currentSessionId
        let header = await next.authorizationHeader
        XCTAssertNil(sessionId)
        XCTAssertNil(header)
        XCTAssertEqual(store.string(forKey: TxnSessionStoreKeys.epoch), "1")
    }

    func test_clearSession_withNoTxnSession_leavesStoreEmpty() async {
        let store = InMemoryTxnStore()
        implementation.txnSessionStore = store
        implementation.roktTagId = "tag-1"

        implementation.clearSession()

        let next = TxnSessionManager(roktTagId: "tag-1", store: store)
        let header = await next.authorizationHeader
        XCTAssertNil(header)
    }

    func test_clearSession_dropsLegacySessionId() {
        implementation.setSessionId(sessionId: "session-from-webview")
        XCTAssertEqual(implementation.getSessionId(), "session-from-webview")

        implementation.clearSession()

        XCTAssertNil(implementation.getSessionId())
    }

    /// The header reads the txn session, so a clear must silence it too.
    func test_clearSession_dropsTheSessionIdSentOnHeaders() {
        let store = InMemoryTxnStore()
        implementation.txnSessionStore = store
        implementation.roktTagId = "tag-1"
        TxnSessionPersistence.seed(
            roktTagId: "tag-1",
            sessionId: "session-a",
            sessionToken: TxnSessionToken(token: "jwt-a", expiresAt: farFutureExpiryMs),
            store: store
        )
        XCTAssertEqual(implementation.currentValidSessionId(), "session-a")

        implementation.clearSession()

        XCTAssertNil(implementation.currentValidSessionId())
    }

    /// The next customer must not inherit the previous customer's real-time events.
    func test_clearSession_invalidatesManagedSessions() {
        implementation.setSessionId(sessionId: "session-a")
        let before = managedSession.sessionInvalidatedCallCount

        implementation.clearSession()

        XCTAssertEqual(managedSession.sessionInvalidatedCallCount, before + 1)
    }

    /// Not routed through `updateSessionId(nil)`, whose equality guard would skip the fan-out.
    func test_clearSession_withNoActiveSession_stillInvalidatesAndDoesNotCrash() {
        XCTAssertNil(implementation.getSessionId())

        implementation.clearSession()
        implementation.clearSession()

        XCTAssertNil(implementation.getSessionId())
        XCTAssertEqual(managedSession.sessionInvalidatedCallCount, 2)
    }

    // MARK: - Pending event replay

    func test_replayPendingTxnEvents_replaysEachBatchAgainstItsOwnSession() {
        let store = StubPendingStore(batches: [
            TxnPendingEventBatch(events: [event("a")], persistedAtMs: 0, sessionId: "session-a", tagId: "tag-1"),
            TxnPendingEventBatch(events: [event("b")], persistedAtMs: 0, sessionId: "session-b", tagId: "tag-1")
        ])
        let spy = replayCapturingImplementation(store: store)

        spy.replayPendingTxnEvents()

        XCTAssertEqual(spy.replayedSessionIds.sorted(), ["session-a", "session-b"])
    }

    /// Unbound batches cannot be attributed safely, so they are dropped rather than replayed.
    func test_replayPendingTxnEvents_dropsBatchesWithNoSessionBinding() {
        let store = StubPendingStore(batches: [
            TxnPendingEventBatch(events: [event("legacy")], persistedAtMs: 0, sessionId: nil, tagId: "tag-1"),
            TxnPendingEventBatch(events: [event("bound")], persistedAtMs: 0, sessionId: "session-a", tagId: "tag-1")
        ])
        let spy = replayCapturingImplementation(store: store)

        spy.replayPendingTxnEvents()

        XCTAssertEqual(spy.replayedSessionIds, ["session-a"])
    }

    /// Batches bound to a different account (or legacy batches with no tag binding) must not replay.
    func test_replayPendingTxnEvents_dropsBatchesNotBoundToActiveTagId() {
        let store = StubPendingStore(batches: [
            TxnPendingEventBatch(events: [event("other")], persistedAtMs: 0, sessionId: "session-other", tagId: "tag-other"),
            TxnPendingEventBatch(events: [event("legacy")], persistedAtMs: 0, sessionId: "session-legacy", tagId: nil),
            TxnPendingEventBatch(events: [event("active")], persistedAtMs: 0, sessionId: "session-active", tagId: "tag-1")
        ])
        let spy = replayCapturingImplementation(store: store)

        spy.replayPendingTxnEvents()

        XCTAssertEqual(spy.replayedSessionIds, ["session-active"])
    }

    // MARK: - Tag change on initWith

    func test_initWith_newTag_dropsPreviousAccountsStateUntilItsOwnInitCompletes() {
        Self.prepareExperienceCacheTestFiles()
        let (spy, pendingStore) = initCapturingImplementation()
        spy.initWith(roktTagId: "tag-a", mParticleKitDetails: nil)
        waitUntil { spy.isInitialized }
        pendingStore.persist(events: [event("a")], sessionId: "session-a", tagId: "tag-a")
        cacheExperience(viewName: "view-a")

        spy.initWith(roktTagId: "tag-b", mParticleKitDetails: nil)

        XCTAssertFalse(spy.isInitialized, "placements must wait for the new account's init")
        waitUntil { !Self.experienceCacheFileExists(viewName: "view-a", attributes: [:]) }
        waitUntil { spy.isInitialized }
        XCTAssertEqual(spy.replayedSessionIds, [], "the previous account's events must not replay under the new one")
    }

    func test_initWith_newTag_dropsLatePersistedBatchFromPreviousAccount() {
        let (spy, pendingStore) = initCapturingImplementation()
        spy.initWith(roktTagId: "tag-a", mParticleKitDetails: nil)
        waitUntil { spy.isInitialized }

        spy.initWith(roktTagId: "tag-b", mParticleKitDetails: nil)
        waitUntil { spy.isInitialized }

        // Simulate an in-flight tag-a send failing and persisting after the switch drained the store.
        pendingStore.persist(events: [event("late-a")], sessionId: "session-a", tagId: "tag-a")
        spy.replayPendingTxnEvents()

        XCTAssertEqual(spy.replayedSessionIds, [])
    }

    func test_initWith_sameTag_stillReplaysPendingEvents() {
        let (spy, pendingStore) = initCapturingImplementation()
        spy.initWith(roktTagId: "tag-a", mParticleKitDetails: nil)
        waitUntil { spy.isInitialized }
        pendingStore.persist(events: [event("a")], sessionId: "session-a", tagId: "tag-a")

        spy.initWith(roktTagId: "tag-a", mParticleKitDetails: nil)

        XCTAssertTrue(spy.isInitialized)
        waitUntil { spy.replayedSessionIds == ["session-a"] }
    }

    // MARK: - Helpers

    /// Inits against the offline init transport, with every store it touches scratch.
    private func initCapturingImplementation() -> (ReplayCapturingImplementation, TxnPendingEventStore) {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("txn_pending_\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: fileURL) }
        let pendingStore = TxnPendingEventStore(fileURL: fileURL)
        let spy = replayCapturingImplementation(store: pendingStore)
        spy.txnSessionStore = InMemoryTxnStore()
        spy.makeTxnInitServiceOverride = { tagId, _ in
            TxnInitService(
                environment: .Prod,
                accountId: tagId,
                sdkVersion: "5.5.3",
                layoutSchemaVersion: "1.0",
                httpClient: MockTxnInitHTTPClient()
            )
        }
        return (spy, pendingStore)
    }

    private func cacheExperience(viewName: String) {
        let cached = expectation(description: "cached")
        ExperienceCacheManager.cacheExperienceResponse(
            viewName: viewName,
            attributes: [:],
            experienceResponse: "{}",
            generation: UUID().uuidString,
            success: { cached.fulfill() }
        )
        wait(for: [cached], timeout: 2)
    }

    private var farFutureExpiryMs: Int64 {
        Int64(Date().addingTimeInterval(1800).timeIntervalSince1970 * 1000)
    }

    /// Scratch store so assertions never touch `UserDefaults.standard`.
    private final class InMemoryTxnStore: TxnSessionStore {
        private var values: [String: String] = [:]
        func string(forKey key: String) -> String? { values[key] }
        func setString(_ value: String, forKey key: String) { values[key] = value }
        func removeValue(forKey key: String) { values[key] = nil }
    }

    private func event(_ id: String) -> TxnEvent {
        TxnEvent(eventType: "impression", instanceId: id, timestamp: 1_700_000_000_000, data: ["k": "v"])
    }

    private func replayCapturingImplementation(store: TxnPendingEventStoring) -> ReplayCapturingImplementation {
        let spy = ReplayCapturingImplementation(
            sessionManager: SessionManager(managedSessions: [], userDefaults: userDefaults)
        )
        spy.roktTagId = "tag-1"
        spy.txnPendingEventStore = store
        return spy
    }

    /// Records which session each batch is replayed against, without hitting the network.
    private final class ReplayCapturingImplementation: RoktInternalImplementation {
        private(set) var replayedSessionIds: [String] = []

        override func replayBatch(events: [TxnEvent], sessionId: String, tagId: String) {
            replayedSessionIds.append(sessionId)
        }
    }

    private final class StubPendingStore: TxnPendingEventStoring {
        private var batches: [TxnPendingEventBatch]
        init(batches: [TxnPendingEventBatch]) { self.batches = batches }

        func persist(events: [TxnEvent], sessionId: String?, tagId: String?) {}

        func drainValid() -> [TxnPendingEventBatch] {
            defer { batches = [] }
            return batches
        }
    }
}
