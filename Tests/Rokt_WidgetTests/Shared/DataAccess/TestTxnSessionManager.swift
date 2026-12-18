import XCTest
@testable import Rokt_Widget

final class TestTxnSessionManager: XCTestCase {

    private var now: Date!
    private var manager: TxnSessionManager!

    override func setUp() {
        super.setUp()
        now = Date(timeIntervalSince1970: 1_000_000)
        manager = TxnSessionManager(clock: { self.now })
    }

    override func tearDown() {
        now = nil
        manager = nil
        super.tearDown()
    }

    private func token(_ value: String, expiresInSeconds seconds: TimeInterval) -> TxnSessionToken {
        let expiryMs = Int64(now.addingTimeInterval(seconds).timeIntervalSince1970 * 1000)
        return TxnSessionToken(token: value, expiresAt: expiryMs)
    }

    func test_initialState_hasNoSession() async {
        let sessionId = await manager.currentSessionId
        let header = await manager.authorizationHeader
        let isExpired = await manager.isExpired
        XCTAssertNil(sessionId)
        XCTAssertNil(header)
        XCTAssertTrue(isExpired)
    }

    func test_update_storesSessionIdAndAuthorizationHeader() async {
        await manager.update(sessionId: "sid", sessionToken: token("jwt", expiresInSeconds: 1800))
        let sessionId = await manager.currentSessionId
        let header = await manager.authorizationHeader
        let isExpired = await manager.isExpired
        XCTAssertEqual(sessionId, "sid")
        XCTAssertEqual(header, "Bearer jwt")
        XCTAssertFalse(isExpired)
    }

    func test_expiredToken_dropsAuthorizationHeader_butRetainsSessionId() async {
        await manager.update(sessionId: "sid", sessionToken: token("jwt", expiresInSeconds: 60))
        now = now.addingTimeInterval(61)
        let header = await manager.authorizationHeader
        let isExpired = await manager.isExpired
        let sessionId = await manager.currentSessionId
        XCTAssertNil(header)
        XCTAssertTrue(isExpired)
        XCTAssertEqual(sessionId, "sid")
    }

    func test_expiryBoundary_isExpiredAtExactExpiry() async {
        await manager.update(sessionId: "sid", sessionToken: token("jwt", expiresInSeconds: 60))
        now = now.addingTimeInterval(60)
        let isExpired = await manager.isExpired
        let header = await manager.authorizationHeader
        XCTAssertTrue(isExpired)
        XCTAssertNil(header)
    }

    func test_tokenOnlyUpdate_keepsSessionId_andRefreshesToken() async {
        await manager.update(sessionId: "sid", sessionToken: token("old", expiresInSeconds: 10))
        await manager.update(sessionToken: token("new", expiresInSeconds: 1800))
        let sessionId = await manager.currentSessionId
        let header = await manager.authorizationHeader
        let isExpired = await manager.isExpired
        XCTAssertEqual(sessionId, "sid")
        XCTAssertEqual(header, "Bearer new")
        XCTAssertFalse(isExpired)
    }

    func test_refresh_extendsExpiryOnAnExpiredSession() async {
        await manager.update(sessionId: "sid", sessionToken: token("jwt", expiresInSeconds: 60))
        now = now.addingTimeInterval(61)
        let expiredBeforeRefresh = await manager.isExpired
        XCTAssertTrue(expiredBeforeRefresh)

        await manager.update(sessionToken: token("jwt2", expiresInSeconds: 1800))
        let isExpired = await manager.isExpired
        let header = await manager.authorizationHeader
        XCTAssertFalse(isExpired)
        XCTAssertEqual(header, "Bearer jwt2")
    }

    func test_clear_resetsAllState() async {
        await manager.update(sessionId: "sid", sessionToken: token("jwt", expiresInSeconds: 1800))
        await manager.clear()
        let sessionId = await manager.currentSessionId
        let header = await manager.authorizationHeader
        let isExpired = await manager.isExpired
        XCTAssertNil(sessionId)
        XCTAssertNil(header)
        XCTAssertTrue(isExpired)
    }

    // MARK: - Persistence

    // Shared in-memory backing store so two managers see the same persisted state,
    // without touching the real Keychain during tests.
    private final class InMemoryStore: TxnSessionStore {
        private var values: [String: String] = [:]
        func string(forKey key: String) -> String? { values[key] }
        func setString(_ value: String, forKey key: String) { values[key] = value }
        func removeValue(forKey key: String) { values[key] = nil }
    }

    private func persistentManager(tagId: String, store: TxnSessionStore) -> TxnSessionManager {
        TxnSessionManager(roktTagId: tagId, store: store, clock: { self.now })
    }

    func test_persistence_restoresValidSessionForSameTagId() async {
        let store = InMemoryStore()
        await persistentManager(tagId: "tag-1", store: store)
            .update(sessionId: "sid", sessionToken: token("jwt", expiresInSeconds: 1800))

        let restored = persistentManager(tagId: "tag-1", store: store)

        let sessionId = await restored.currentSessionId
        let header = await restored.authorizationHeader
        XCTAssertEqual(sessionId, "sid")
        XCTAssertEqual(header, "Bearer jwt")
        XCTAssertEqual(restored.boundTagId, "tag-1")
    }

    func test_persistence_clearsWhenTagIdDiffers() async {
        let store = InMemoryStore()
        await persistentManager(tagId: "tag-1", store: store)
            .update(sessionId: "sid", sessionToken: token("jwt", expiresInSeconds: 1800))

        let other = persistentManager(tagId: "tag-2", store: store)

        let sessionId = await other.currentSessionId
        let header = await other.authorizationHeader
        XCTAssertNil(sessionId)
        XCTAssertNil(header)
    }

    func test_persistence_switchingTagIdWipesPreviousAccountSession() async {
        let store = InMemoryStore()
        await persistentManager(tagId: "tag-1", store: store)
            .update(sessionId: "sid", sessionToken: token("jwt", expiresInSeconds: 1800))

        _ = persistentManager(tagId: "tag-2", store: store)

        // Verify the data was wiped, not just skipped on restore.
        let backToTag1 = persistentManager(tagId: "tag-1", store: store)
        let sessionId = await backToTag1.currentSessionId
        let header = await backToTag1.authorizationHeader
        XCTAssertNil(sessionId)
        XCTAssertNil(header)
    }

    func test_persistence_dropsExpiredTokenOnLoad() async {
        let store = InMemoryStore()
        await persistentManager(tagId: "tag-1", store: store)
            .update(sessionId: "sid", sessionToken: token("jwt", expiresInSeconds: 60))
        now = now.addingTimeInterval(61)

        let restored = persistentManager(tagId: "tag-1", store: store)

        let sessionId = await restored.currentSessionId
        let header = await restored.authorizationHeader
        let isExpired = await restored.isExpired
        XCTAssertNil(sessionId)
        XCTAssertNil(header)
        XCTAssertTrue(isExpired)
    }

    func test_persistence_tokenOnlyRefreshAloneSurvivesReload() async {
        // Arrange: the first persisted state comes from a token-only refresh
        // (no prior full update wrote the tag-id binding).
        let store = InMemoryStore()
        let manager = persistentManager(tagId: "tag-1", store: store)

        // Act
        await manager.update(sessionToken: token("fresh", expiresInSeconds: 1800))
        let restored = persistentManager(tagId: "tag-1", store: store)

        // Assert
        let header = await restored.authorizationHeader
        XCTAssertEqual(header, "Bearer fresh")
    }

    func test_persistence_tokenOnlyRefreshDoesNotLoseSessionIdAcrossLoads() async {
        let store = InMemoryStore()
        let manager = persistentManager(tagId: "tag-1", store: store)
        await manager.update(sessionId: "sid", sessionToken: token("old", expiresInSeconds: 60))
        await manager.update(sessionToken: token("new", expiresInSeconds: 1800))

        let restored = persistentManager(tagId: "tag-1", store: store)

        let sessionId = await restored.currentSessionId
        let header = await restored.authorizationHeader
        XCTAssertEqual(sessionId, "sid")
        XCTAssertEqual(header, "Bearer new")
    }

    func test_persistence_clearRemovesPersistedSession() async {
        let store = InMemoryStore()
        let manager = persistentManager(tagId: "tag-1", store: store)
        await manager.update(sessionId: "sid", sessionToken: token("jwt", expiresInSeconds: 1800))

        await manager.clear()
        let restored = persistentManager(tagId: "tag-1", store: store)

        let sessionId = await restored.currentSessionId
        let header = await restored.authorizationHeader
        XCTAssertNil(sessionId)
        XCTAssertNil(header)
    }

    func test_inMemoryManager_doesNotPersist() async {
        // The clock-only initializer is in-memory; nothing should leak to the store.
        let store = InMemoryStore()
        let inMemory = TxnSessionManager(clock: { self.now })
        await inMemory.update(sessionId: "sid", sessionToken: token("jwt", expiresInSeconds: 1800))

        let persistent = persistentManager(tagId: "tag-1", store: store)
        let sessionId = await persistent.currentSessionId
        XCTAssertNil(sessionId)
    }

    // MARK: - Expiry bounds

    private var nowMs: Int64 { Int64(now.timeIntervalSince1970 * 1000) }

    private var capMs: Int64 {
        Int64(now.addingTimeInterval(TxnSessionPersistence.maxTokenTTL).timeIntervalSince1970 * 1000)
    }

    private func persistedExpiryMs(_ store: TxnSessionStore, _ label: String) -> Int64? {
        let raw = store.string(forKey: TxnSessionStoreKeys.expiresAt)
        guard let milliseconds = raw.flatMap(Int64.init) else {
            XCTFail("expected an integer epoch-ms string for \(label), got \(raw ?? "nil")")
            return nil
        }
        return milliseconds
    }

    /// Wire values at the top of the Int64 range, which do not survive a round trip through Double.
    private static let farFutureWireValues: [Int64] = [Int64.max - 511, Int64.max - 256, Int64.max]

    func test_update_farFutureExpiry_isBoundedBeforePersist() async {
        for wireValue in Self.farFutureWireValues {
            let store = InMemoryStore()
            await persistentManager(tagId: "tag-1", store: store)
                .update(sessionId: "sid", sessionToken: TxnSessionToken(token: "jwt", expiresAt: wireValue))

            guard let persisted = persistedExpiryMs(store, "\(wireValue)") else { continue }
            XCTAssertLessThanOrEqual(persisted, capMs, "\(wireValue)")
            XCTAssertGreaterThan(persisted, nowMs, "\(wireValue)")
        }
    }

    func test_tokenOnlyUpdate_farFutureExpiry_isBoundedBeforePersist() async {
        for wireValue in Self.farFutureWireValues {
            let store = InMemoryStore()
            let manager = persistentManager(tagId: "tag-1", store: store)
            await manager.update(sessionId: "sid", sessionToken: token("old", expiresInSeconds: 60))
            await manager.update(sessionToken: TxnSessionToken(token: "new", expiresAt: wireValue))

            guard let persisted = persistedExpiryMs(store, "\(wireValue)") else { continue }
            XCTAssertLessThanOrEqual(persisted, capMs, "\(wireValue)")
            let header = await manager.authorizationHeader
            XCTAssertEqual(header, "Bearer new", "\(wireValue)")
        }
    }

    func test_update_plausibleExpiry_persistsExactIntegerMilliseconds() async {
        let store = InMemoryStore()
        let expiresAtMs = nowMs + 1_800_000
        await persistentManager(tagId: "tag-1", store: store)
            .update(sessionId: "sid", sessionToken: TxnSessionToken(token: "jwt", expiresAt: expiresAtMs))

        XCTAssertEqual(store.string(forKey: TxnSessionStoreKeys.expiresAt), String(expiresAtMs))
    }

    /// Anything `Double.init` parses that Int64 cannot hold, or that lies past the accepted lifetime,
    /// reads as expired so restore starts clean.
    func test_restore_unparseableOrImplausibleExpiry_startsClean() async {
        for raw in [
            "9.223372036854776e+18", "9223372036854775807", "9223372036854774784", "32503680000000",
            "inf", "-inf", "nan", "1e400", "-1"
        ] {
            let store = InMemoryStore()
            store.setString("tag-1", forKey: TxnSessionStoreKeys.tagId)
            store.setString("sid", forKey: TxnSessionStoreKeys.sessionId)
            store.setString("jwt", forKey: TxnSessionStoreKeys.token)
            store.setString(raw, forKey: TxnSessionStoreKeys.expiresAt)

            let restored = persistentManager(tagId: "tag-1", store: store)

            let header = await restored.authorizationHeader
            let sessionId = await restored.currentSessionId
            XCTAssertNil(header, raw)
            XCTAssertNil(sessionId, raw)
            XCTAssertNil(store.string(forKey: TxnSessionStoreKeys.token), raw)
            XCTAssertNil(store.string(forKey: TxnSessionStoreKeys.expiresAt), raw)
        }
    }

    func test_readRaw_acceptsLegacyDoubleFormattedExpiry() {
        let store = InMemoryStore()
        store.setString("1001800000.0", forKey: TxnSessionStoreKeys.expiresAt)

        let snapshot = TxnSessionPersistence.readRaw(store: store)

        XCTAssertEqual(snapshot.expiresAt, Date(timeIntervalSince1970: 1_001_800))
    }

    func test_seed_farFutureExpiry_isBounded() {
        let store = InMemoryStore()
        TxnSessionPersistence.seed(
            roktTagId: "tag-1",
            sessionId: "sid",
            sessionToken: TxnSessionToken(token: "jwt", expiresAt: Int64.max),
            store: store,
            now: now
        )

        XCTAssertEqual(persistedExpiryMs(store, "seed"), capMs)
    }

    // MARK: - TxnSessionPersistence (sync seed/read)

    func test_persistence_seed_isVisibleToTxnSessionManager() async {
        let store = InMemoryStore()
        TxnSessionPersistence.seed(
            roktTagId: "tag-1",
            sessionId: "seeded-sid",
            sessionToken: token("seeded-jwt", expiresInSeconds: 1800),
            store: store
        )

        let restored = persistentManager(tagId: "tag-1", store: store)
        let sessionId = await restored.currentSessionId
        let header = await restored.authorizationHeader
        XCTAssertEqual(sessionId, "seeded-sid")
        XCTAssertEqual(header, "Bearer seeded-jwt")
    }

    func test_persistence_readRaw_returnsSnapshot() {
        let store = InMemoryStore()
        TxnSessionPersistence.seed(
            roktTagId: "tag-1",
            sessionId: "sid",
            sessionToken: token("jwt", expiresInSeconds: 1800),
            store: store
        )

        let snapshot = TxnSessionPersistence.readRaw(store: store)

        XCTAssertEqual(snapshot.sessionId, "sid")
        XCTAssertEqual(snapshot.token, "jwt")
        XCTAssertNotNil(snapshot.expiresAt)
        XCTAssertTrue(TxnSessionPersistence.isBound(to: "tag-1", store: store))
    }

    // MARK: - Epoch fence (a reset must survive an in-flight response)

    /// A response landing after a reset must not re-persist the departed customer's session.
    func test_update_afterAnotherInstanceCleared_doesNotResurrectSession() async {
        let store = InMemoryStore()
        let inFlight = persistentManager(tagId: "tag-1", store: store)
        await inFlight.update(sessionId: "sid-a", sessionToken: token("jwt-a", expiresInSeconds: 1800))

        TxnSessionManager.clearPersistedSession(store: store)

        // The in-flight request's response arrives after the reset.
        await inFlight.update(sessionId: "sid-a", sessionToken: token("jwt-a2", expiresInSeconds: 1800))

        let restored = persistentManager(tagId: "tag-1", store: store)
        let sessionId = await restored.currentSessionId
        let header = await restored.authorizationHeader
        XCTAssertNil(sessionId, "A response landing after a reset must not restore the old session")
        XCTAssertNil(header)
    }

    /// Token-only rotation (the events response path) is fenced the same way.
    func test_updateSessionTokenOnly_afterClear_doesNotResurrectSession() async {
        let store = InMemoryStore()
        let inFlight = persistentManager(tagId: "tag-1", store: store)
        await inFlight.update(sessionId: "sid-a", sessionToken: token("jwt-a", expiresInSeconds: 1800))

        TxnSessionManager.clearPersistedSession(store: store)
        await inFlight.update(sessionToken: token("jwt-rotated", expiresInSeconds: 1800))

        let restored = persistentManager(tagId: "tag-1", store: store)
        let header = await restored.authorizationHeader
        XCTAssertNil(header)
    }

    /// A manager built after the reset is current and must persist, or the fence would wedge.
    func test_managerCreatedAfterClear_persistsNormally() async {
        let store = InMemoryStore()
        TxnSessionManager.clearPersistedSession(store: store)

        let fresh = persistentManager(tagId: "tag-1", store: store)
        await fresh.update(sessionId: "sid-b", sessionToken: token("jwt-b", expiresInSeconds: 1800))

        let restored = persistentManager(tagId: "tag-1", store: store)
        let sessionId = await restored.currentSessionId
        XCTAssertEqual(sessionId, "sid-b")
    }

    /// An existing sender keeps the departing token, so events flushed just before the wipe
    /// stay attributed to that customer.
    func test_existingInstanceKeepsItsTokenAfterPersistedSessionIsCleared() async {
        let store = InMemoryStore()
        let inFlight = persistentManager(tagId: "tag-1", store: store)
        await inFlight.update(sessionId: "sid-a", sessionToken: token("jwt-a", expiresInSeconds: 1800))

        TxnSessionManager.clearPersistedSession(store: store)

        let header = await inFlight.authorizationHeader
        XCTAssertEqual(header, "Bearer jwt-a", "In-flight events must still send under the old token")
    }

    /// A stale instance's 401 says nothing about the live session, so it must not wipe it.
    func test_clearFromStaleInstance_doesNotWipeTheLiveSession() async {
        let store = InMemoryStore()
        let departing = persistentManager(tagId: "tag-1", store: store)
        await departing.update(sessionId: "sid-a", sessionToken: token("jwt-a", expiresInSeconds: 1800))

        TxnSessionManager.clearPersistedSession(store: store)

        // The next customer establishes their own session.
        let current = persistentManager(tagId: "tag-1", store: store)
        await current.update(sessionId: "sid-b", sessionToken: token("jwt-b", expiresInSeconds: 1800))

        // The departing customer's events request now 401s and calls clear().
        await departing.clear()

        let restored = persistentManager(tagId: "tag-1", store: store)
        let sessionId = await restored.currentSessionId
        let header = await restored.authorizationHeader
        XCTAssertEqual(sessionId, "sid-b", "A stale 401 must not tear down the live session")
        XCTAssertEqual(header, "Bearer jwt-b")
    }

    /// The fence must not disable legitimate 401 handling on the current session.
    func test_clearFromCurrentInstance_stillDropsTheSession() async {
        let store = InMemoryStore()
        let current = persistentManager(tagId: "tag-1", store: store)
        await current.update(sessionId: "sid", sessionToken: token("jwt", expiresInSeconds: 1800))

        await current.clear()

        let restored = persistentManager(tagId: "tag-1", store: store)
        let sessionId = await restored.currentSessionId
        XCTAssertNil(sessionId)
    }

    func test_clearPersistedSession_removesEveryStoredKey() async {
        let store = InMemoryStore()
        let manager = persistentManager(tagId: "tag-1", store: store)
        await manager.update(sessionId: "sid", sessionToken: token("jwt", expiresInSeconds: 1800))

        TxnSessionManager.clearPersistedSession(store: store)

        XCTAssertNil(store.string(forKey: TxnSessionStoreKeys.tagId))
        XCTAssertNil(store.string(forKey: TxnSessionStoreKeys.sessionId))
        XCTAssertNil(store.string(forKey: TxnSessionStoreKeys.token))
        XCTAssertNil(store.string(forKey: TxnSessionStoreKeys.expiresAt))
        XCTAssertEqual(store.string(forKey: TxnSessionStoreKeys.epoch), "1")
    }

    func test_persistence_clear_preservesEpoch() {
        let store = InMemoryStore()
        TxnSessionPersistence.seed(
            roktTagId: "tag-1",
            sessionId: "sid",
            sessionToken: token("jwt", expiresInSeconds: 1800),
            store: store
        )
        store.setString("9", forKey: TxnSessionStoreKeys.epoch)

        TxnSessionPersistence.clear(store: store)

        XCTAssertNil(store.string(forKey: TxnSessionStoreKeys.token))
        XCTAssertEqual(store.string(forKey: TxnSessionStoreKeys.epoch), "9")
    }

    func test_clearPersistedSession_isIdempotent() {
        let store = InMemoryStore()
        TxnSessionManager.clearPersistedSession(store: store)
        TxnSessionManager.clearPersistedSession(store: store)

        XCTAssertNil(store.string(forKey: "ROKT_TXN_SESSION_ID"))
    }

    /// Housekeeping clears must not bump the epoch, or a healthy in-flight writer is fenced.
    func test_restoreWithExpiredToken_doesNotFenceInFlightWriter() async {
        let store = InMemoryStore()
        let inFlight = persistentManager(tagId: "tag-1", store: store)
        await inFlight.update(sessionId: "sid-a", sessionToken: token("jwt-a", expiresInSeconds: 60))

        // Token lapses, then another service is constructed and housekeeping-clears the store.
        now = now.addingTimeInterval(61)
        _ = persistentManager(tagId: "tag-1", store: store)

        // The in-flight request now delivers a fresh token for the same session.
        await inFlight.update(sessionId: "sid-a", sessionToken: token("jwt-a2", expiresInSeconds: 1800))

        let restored = persistentManager(tagId: "tag-1", store: store)
        let sessionId = await restored.currentSessionId
        XCTAssertEqual(sessionId, "sid-a", "Housekeeping must not fence a healthy in-flight writer")
    }

    /// Tag-id mismatch on restore is housekeeping and must not bump the epoch.
    func test_restoreWithMismatchedTag_doesNotFenceInFlightWriter() async {
        let store = InMemoryStore()
        let inFlight = persistentManager(tagId: "tag-1", store: store)
        await inFlight.update(sessionId: "sid-a", sessionToken: token("jwt-a", expiresInSeconds: 1800))

        _ = persistentManager(tagId: "tag-2", store: store)

        await inFlight.update(sessionId: "sid-a", sessionToken: token("jwt-a2", expiresInSeconds: 1800))

        let restored = persistentManager(tagId: "tag-1", store: store)
        let sessionId = await restored.currentSessionId
        let header = await restored.authorizationHeader
        XCTAssertEqual(sessionId, "sid-a", "Tag-mismatch housekeeping must not fence a healthy in-flight writer")
        XCTAssertEqual(header, "Bearer jwt-a2")
    }

    func test_seedPersistedSession_persistsSessionAndBumpsEpoch() async {
        let store = InMemoryStore()
        TxnSessionManager.seedPersistedSession(
            roktTagId: "tag-1",
            sessionId: "seeded-sid",
            sessionToken: token("seeded-jwt", expiresInSeconds: 1800),
            store: store,
            now: now
        )

        XCTAssertEqual(store.string(forKey: TxnSessionStoreKeys.epoch), "1")
        let restored = persistentManager(tagId: "tag-1", store: store)
        let sessionId = await restored.currentSessionId
        let header = await restored.authorizationHeader
        XCTAssertEqual(sessionId, "seeded-sid")
        XCTAssertEqual(header, "Bearer seeded-jwt")
    }

    /// A late response from a manager built before `seedPersistedSession` must not overwrite
    /// or clear the handed-off session.
    func test_seedPersistedSession_fencesInFlightWriterFromEarlierEpoch() async {
        let store = InMemoryStore()
        let inFlight = persistentManager(tagId: "tag-1", store: store)
        await inFlight.update(sessionId: "old-sid", sessionToken: token("old-jwt", expiresInSeconds: 1800))

        TxnSessionManager.seedPersistedSession(
            roktTagId: "tag-1",
            sessionId: "handoff-sid",
            sessionToken: token("handoff-jwt", expiresInSeconds: 1800),
            store: store,
            now: now
        )

        // Late writes and clears from the earlier manager are fenced by the bumped epoch.
        await inFlight.update(sessionId: "late-sid", sessionToken: token("late-jwt", expiresInSeconds: 1800))
        await inFlight.update(sessionToken: token("late-refresh-jwt", expiresInSeconds: 1800))
        await inFlight.clear()

        let restored = persistentManager(tagId: "tag-1", store: store)
        let sessionId = await restored.currentSessionId
        let header = await restored.authorizationHeader
        XCTAssertEqual(sessionId, "handoff-sid")
        XCTAssertEqual(header, "Bearer handoff-jwt")
    }

    // MARK: - Cart JWT retention

    private static let testJWTHeader = "eyJhbGciOiJFUzI1NiJ9"

    private func jwt(
        _ sig: String,
        expOffsetSeconds: TimeInterval? = nil,
        subject: String? = nil
    ) -> String {
        guard expOffsetSeconds != nil || subject != nil else {
            return "\(Self.testJWTHeader).e30.\(sig)"
        }
        var claims: [String: Any] = [:]
        if let expOffsetSeconds {
            claims["exp"] = Int(now.addingTimeInterval(expOffsetSeconds).timeIntervalSince1970)
        }
        if let subject {
            claims["sub"] = subject
        }
        let payloadData = (try? JSONSerialization.data(withJSONObject: claims)) ?? Data("{}".utf8)
        let payload = payloadData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "\(Self.testJWTHeader).\(payload).\(sig)"
    }

    func test_cartToken_retainsUsableJWT_whenSameSessionReceivesPlaceholder_andExtendsSessionExpiry() async {
        let store = InMemoryStore()
        let mgr = persistentManager(tagId: "tag-1", store: store)
        let jwt1 = jwt("sig1", expOffsetSeconds: 1800)
        await mgr.update(sessionId: "sid-1", sessionToken: token(jwt1, expiresInSeconds: 1800))
        await mgr.update(sessionId: "sid-1", sessionToken: token("session-sid-1", expiresInSeconds: 2400))

        let authHeader = await mgr.authorizationHeader
        let cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)

        XCTAssertEqual(cartHeaders?.sessionId, "sid-1")
        XCTAssertEqual(cartHeaders?.sessionToken, jwt1)
        XCTAssertEqual(authHeader, "Bearer \(jwt1)")

        // Session expiry advanced to the incoming response's 2400s even though the cached JWT was kept,
        // while authorizationHeader stops sending the JWT once its own exp (1800s) has passed.
        now = now.addingTimeInterval(2000)
        let expiredAuthHeader = await mgr.authorizationHeader
        XCTAssertNil(expiredAuthHeader)
        XCTAssertEqual(
            TxnSessionManager.currentValidSessionId(roktTagId: "tag-1", store: store, clock: { self.now }),
            "sid-1"
        )
        XCTAssertEqual(
            TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)?.sessionToken,
            jwt1
        )
    }

    func test_cartToken_replacesUsableJWT_onlyWhenSameSessionJwtExpIsStrictlyLater() async {
        let store = InMemoryStore()
        let mgr = persistentManager(tagId: "tag-1", store: store)
        let jwt1 = jwt("sig1", expOffsetSeconds: 1800)
        let jwtTie = jwt("sigTie", expOffsetSeconds: 1800)
        let jwtEarlier = jwt("sigEarlier", expOffsetSeconds: 1200)
        let jwtLater = jwt("sigLater", expOffsetSeconds: 3600)

        await mgr.update(sessionId: "sid-1", sessionToken: token(jwt1, expiresInSeconds: 1800))

        // Equal JWT exp (tie) keeps cached JWT.
        await mgr.update(sessionToken: token(jwtTie, expiresInSeconds: 1800))
        XCTAssertEqual(
            TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)?.sessionToken,
            jwt1
        )

        // Earlier JWT exp keeps cached JWT.
        await mgr.update(sessionToken: token(jwtEarlier, expiresInSeconds: 1200))
        XCTAssertEqual(
            TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)?.sessionToken,
            jwt1
        )

        // Strictly later JWT exp replaces cached JWT.
        await mgr.update(sessionToken: token(jwtLater, expiresInSeconds: 3600))
        let authHeader = await mgr.authorizationHeader
        XCTAssertEqual(
            TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)?.sessionToken,
            jwtLater
        )
        XCTAssertEqual(authHeader, "Bearer \(jwtLater)")
    }

    func test_cartToken_distinguishesJWTByForm_andDoesNotGateOnLocalExpiry() async {
        let store = InMemoryStore()
        let mgr = persistentManager(tagId: "tag-1", store: store)

        // Three non-empty base64url segments pass; placeholders and malformed strings fail.
        XCTAssertTrue(TxnSessionPersistence.isUsableJWT("header.payload.sig1"))
        XCTAssertFalse(TxnSessionPersistence.isUsableJWT("session-sid-1"))
        XCTAssertFalse(TxnSessionPersistence.isUsableJWT("only.two"))
        XCTAssertFalse(TxnSessionPersistence.isUsableJWT("a..c"))
        XCTAssertFalse(TxnSessionPersistence.isUsableJWT("a.b.c.d"))
        XCTAssertFalse(TxnSessionPersistence.isUsableJWT("a.b.c!"))

        await mgr.update(sessionId: "sid-1", sessionToken: token("session-sid-1", expiresInSeconds: 1800))
        var cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionId, "sid-1")
        XCTAssertNil(cartHeaders?.sessionToken)

        let jwt1 = jwt("sig1", expOffsetSeconds: 60)
        await mgr.update(sessionToken: token(jwt1, expiresInSeconds: 60))
        cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionToken, jwt1)

        // Past local expiry, cart headers still include both session id and JWT.
        now = now.addingTimeInterval(61)
        cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionId, "sid-1")
        XCTAssertEqual(cartHeaders?.sessionToken, jwt1)

        // A newer JWT with a strictly later exp replaces the expired JWT.
        let jwt2 = jwt("sig2", expOffsetSeconds: 1800)
        await mgr.update(sessionToken: token(jwt2, expiresInSeconds: 1800))
        cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionToken, jwt2)
    }

    func test_cartToken_keepsCachedJWT_whenSameSessionHandoffHasNoExpClaim() async {
        let store = InMemoryStore()
        let mgr = persistentManager(tagId: "tag-1", store: store)
        let jwt1 = jwt("sig1", expOffsetSeconds: 1800)
        await mgr.update(sessionId: "sid-1", sessionToken: token(jwt1, expiresInSeconds: 1800))

        TxnSessionManager.seedPersistedSession(
            roktTagId: "tag-1",
            sessionId: "sid-1",
            sessionToken: token(jwt("sigNoExp"), expiresInSeconds: 3600),
            store: store,
            now: now
        )

        let cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionId, "sid-1")
        XCTAssertEqual(cartHeaders?.sessionToken, jwt1)
        let restored = persistentManager(tagId: "tag-1", store: store)
        let authHeader = await restored.authorizationHeader
        XCTAssertEqual(authHeader, "Bearer \(jwt1)")
    }

    func test_cartToken_clearsWhenSessionIdChanges_andPersistsAcrossRestart() async {
        let store = InMemoryStore()
        let mgr = persistentManager(tagId: "tag-1", store: store)
        let jwt1 = jwt("sig1", expOffsetSeconds: 1800)
        await mgr.update(sessionId: "sid-1", sessionToken: token(jwt1, expiresInSeconds: 1800))

        // Survives restart for the same session.
        let restarted = persistentManager(tagId: "tag-1", store: store)
        let restartedAuth = await restarted.authorizationHeader
        XCTAssertEqual(restartedAuth, "Bearer \(jwt1)")
        XCTAssertEqual(
            TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)?.sessionToken,
            jwt1
        )

        // New session with placeholder must never carry over sid-1's JWT.
        await restarted.update(sessionId: "sid-2", sessionToken: token("session-sid-2", expiresInSeconds: 1800))
        let cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionId, "sid-2")
        XCTAssertNil(cartHeaders?.sessionToken)
    }

    func test_cartToken_concurrentManagersKeepStrictlyLaterPersistedJWT() async {
        let store = InMemoryStore()
        let offersManager = persistentManager(tagId: "tag-1", store: store)
        let jwt1 = jwt("sig1", expOffsetSeconds: 1800)
        let jwtLater = jwt("sigLater", expOffsetSeconds: 3600)
        let jwtEarlier = jwt("sigEarlier", expOffsetSeconds: 2400)

        await offersManager.update(sessionId: "sid-1", sessionToken: token(jwt1, expiresInSeconds: 1800))
        let eventsManager = persistentManager(tagId: "tag-1", store: store)
        await eventsManager.update(sessionToken: token(jwtLater, expiresInSeconds: 3600))
        // Stale offers response finishes after events with an earlier exp.
        await offersManager.update(sessionId: "sid-1", sessionToken: token(jwtEarlier, expiresInSeconds: 2400))

        let cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionId, "sid-1")
        XCTAssertEqual(cartHeaders?.sessionToken, jwtLater)
    }

    func test_cartToken_staleEventsRefreshForPriorSession_doesNotOverwriteLiveSessionCartJWT() async {
        let store = InMemoryStore()
        let sessionAEvents = persistentManager(tagId: "tag-1", store: store)
        await sessionAEvents.update(
            sessionId: "sid-a",
            sessionToken: token(jwt("sigA", expOffsetSeconds: 1800), expiresInSeconds: 1800)
        )

        let sessionBOffers = persistentManager(tagId: "tag-1", store: store)
        let jwtB = jwt("sigB", expOffsetSeconds: 1800)
        await sessionBOffers.update(sessionId: "sid-b", sessionToken: token(jwtB, expiresInSeconds: 1800))

        // Late events refresh for session A arrives after offers moved store to session B.
        await sessionAEvents.update(
            sessionToken: token(jwt("sigA22", expOffsetSeconds: 3600), expiresInSeconds: 3600)
        )

        let cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionId, "sid-b")
        XCTAssertEqual(cartHeaders?.sessionToken, jwtB)
    }

    func test_cartToken_handoffToNewSession_fencesInFlightOffersResponse() async {
        let store = InMemoryStore()
        let inFlightOffers = persistentManager(tagId: "tag-1", store: store)
        await inFlightOffers.update(
            sessionId: "sid-a",
            sessionToken: token(jwt("sigA", expOffsetSeconds: 1800), expiresInSeconds: 1800)
        )

        let jwtB = jwt("sigB", expOffsetSeconds: 1800)
        TxnSessionManager.seedPersistedSession(
            roktTagId: "tag-1",
            sessionId: "sid-b",
            sessionToken: token(jwtB, expiresInSeconds: 1800),
            store: store,
            now: now
        )

        // In-flight offers response for sid-a arrives after handoff switched to sid-b.
        await inFlightOffers.update(
            sessionId: "sid-a",
            sessionToken: token(jwt("sigA22", expOffsetSeconds: 3600), expiresInSeconds: 3600)
        )

        let cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionId, "sid-b")
        XCTAssertEqual(cartHeaders?.sessionToken, jwtB)
    }

    func test_cartToken_handoffIntoEmptyStore_fencesInFlightFirstOffersRequest() async {
        let store = InMemoryStore()
        let firstOffers = persistentManager(tagId: "tag-1", store: store)

        let jwtHandoff = jwt("sigHandoff", expOffsetSeconds: 1800)
        TxnSessionManager.seedPersistedSession(
            roktTagId: "tag-1",
            sessionId: "sid-handoff",
            sessionToken: token(jwtHandoff, expiresInSeconds: 1800),
            store: store,
            now: now
        )

        await firstOffers.update(
            sessionId: "sid-offers",
            sessionToken: token(jwt("sigOffer", expOffsetSeconds: 3600), expiresInSeconds: 3600)
        )

        let cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionId, "sid-handoff")
        XCTAssertEqual(cartHeaders?.sessionToken, jwtHandoff)
    }

    func test_cartToken_eventsRefreshWithMismatchedSubject_preservesExistingSessionPair() async {
        let store = InMemoryStore()
        let mgr = persistentManager(tagId: "tag-1", store: store)
        let jwt1 = jwt("sig1", expOffsetSeconds: 1800, subject: "sid-1")
        await mgr.update(sessionId: "sid-1", sessionToken: token(jwt1, expiresInSeconds: 1800))

        // A placeholder response extends local session expiry beyond jwt1's own exp.
        await mgr.update(sessionId: "sid-1", sessionToken: token("session-sid-1", expiresInSeconds: 2400))

        // Once jwt1's exp passes, events omits Authorization so the server can mint another session.
        now = now.addingTimeInterval(2000)
        let omittedAuth = await mgr.authorizationHeader
        XCTAssertNil(omittedAuth)

        let mintedOtherSessionJWT = jwt("sigOther", expOffsetSeconds: 3600, subject: "sid-2")
        await mgr.update(sessionToken: token(mintedOtherSessionJWT, expiresInSeconds: 3600))

        let preserved = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(preserved?.sessionId, "sid-1")
        XCTAssertEqual(preserved?.sessionToken, jwt1)

        // A later-expiry JWT whose subject matches sid-1 still replaces the cached token.
        let matchingRefreshJWT = jwt("sigMatch", expOffsetSeconds: 3600, subject: "sid-1")
        await mgr.update(sessionToken: token(matchingRefreshJWT, expiresInSeconds: 3600))

        let refreshed = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(refreshed?.sessionId, "sid-1")
        XCTAssertEqual(refreshed?.sessionToken, matchingRefreshJWT)
    }

    func test_cartToken_expiredRestore_dropsInMemoryState_butPreservesPersistedCartSession() async {
        let store = InMemoryStore()
        let initial = persistentManager(tagId: "tag-1", store: store)
        let jwt1 = jwt("sig1", expOffsetSeconds: 60, subject: "sid-1")
        await initial.update(sessionId: "sid-1", sessionToken: token(jwt1, expiresInSeconds: 60))

        now = now.addingTimeInterval(120)

        let restored = persistentManager(tagId: "tag-1", store: store)
        let restoredSessionId = await restored.currentSessionId
        let restoredAuth = await restored.authorizationHeader
        XCTAssertNil(restoredSessionId)
        XCTAssertNil(restoredAuth)

        let cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionId, "sid-1")
        XCTAssertEqual(cartHeaders?.sessionToken, jwt1)
    }

    func test_cartToken_expiredRestore_eventsRefreshWithSubject_persistsNewSessionPair() async {
        let store = InMemoryStore()
        let initial = persistentManager(tagId: "tag-1", store: store)
        let jwt1 = jwt("sig1", expOffsetSeconds: 60, subject: "sid-1")
        await initial.update(sessionId: "sid-1", sessionToken: token(jwt1, expiresInSeconds: 60))

        now = now.addingTimeInterval(120)

        let firstBatch = persistentManager(tagId: "tag-1", store: store)
        let firstBatchSessionIdBefore = await firstBatch.currentSessionId
        XCTAssertNil(firstBatchSessionIdBefore)

        let jwt2 = jwt("sig2", expOffsetSeconds: 1800, subject: "sid-2")
        await firstBatch.update(sessionToken: token(jwt2, expiresInSeconds: 1800))

        let firstBatchSessionId = await firstBatch.currentSessionId
        let firstBatchAuth = await firstBatch.authorizationHeader
        XCTAssertEqual(firstBatchSessionId, "sid-2")
        XCTAssertEqual(firstBatchAuth, "Bearer \(jwt2)")

        // Next events batch restores the newly minted session instead of starting another one.
        let secondBatch = persistentManager(tagId: "tag-1", store: store)
        let secondBatchSessionId = await secondBatch.currentSessionId
        let secondBatchAuth = await secondBatch.authorizationHeader
        XCTAssertEqual(secondBatchSessionId, "sid-2")
        XCTAssertEqual(secondBatchAuth, "Bearer \(jwt2)")

        let cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionId, "sid-2")
        XCTAssertEqual(cartHeaders?.sessionToken, jwt2)
    }

    func test_cartToken_expiredRestore_eventsRefreshWithoutSubject_preservesExpiredCartPair() async {
        let store = InMemoryStore()
        let initial = persistentManager(tagId: "tag-1", store: store)
        let jwt1 = jwt("sig1", expOffsetSeconds: 60, subject: "sid-1")
        await initial.update(sessionId: "sid-1", sessionToken: token(jwt1, expiresInSeconds: 60))

        now = now.addingTimeInterval(120)

        let batch = persistentManager(tagId: "tag-1", store: store)
        await batch.update(sessionToken: token("session-unknown", expiresInSeconds: 1800))

        let cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionId, "sid-1")
        XCTAssertEqual(cartHeaders?.sessionToken, jwt1)
        XCTAssertNil(
            TxnSessionManager.currentValidSessionId(roktTagId: "tag-1", store: store, clock: { self.now })
        )
    }

    func test_cartToken_expiredRestore_eventsRefreshDoesNotOverwriteConcurrentLiveSession() async {
        let store = InMemoryStore()
        let initial = persistentManager(tagId: "tag-1", store: store)
        let jwt1 = jwt("sig1", expOffsetSeconds: 60, subject: "sid-1")
        await initial.update(sessionId: "sid-1", sessionToken: token(jwt1, expiresInSeconds: 60))

        now = now.addingTimeInterval(120)

        let inFlightEvents = persistentManager(tagId: "tag-1", store: store)
        let offersManager = persistentManager(tagId: "tag-1", store: store)
        let jwtLive = jwt("sigLive", expOffsetSeconds: 1800, subject: "sid-live")
        await offersManager.update(sessionId: "sid-live", sessionToken: token(jwtLive, expiresInSeconds: 1800))

        let jwtEvents = jwt("sigEvents", expOffsetSeconds: 3600, subject: "sid-events")
        await inFlightEvents.update(sessionToken: token(jwtEvents, expiresInSeconds: 3600))

        let cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionId, "sid-live")
        XCTAssertEqual(cartHeaders?.sessionToken, jwtLive)
    }

    func test_cartToken_expiredRestore_eventsRefreshAdvancesConcurrentMatchingLiveSession() async {
        let store = InMemoryStore()
        let initial = persistentManager(tagId: "tag-1", store: store)
        let jwt1 = jwt("sig1", expOffsetSeconds: 60, subject: "sid-1")
        await initial.update(sessionId: "sid-1", sessionToken: token(jwt1, expiresInSeconds: 60))

        now = now.addingTimeInterval(120)

        let inFlightEvents = persistentManager(tagId: "tag-1", store: store)
        let offersManager = persistentManager(tagId: "tag-1", store: store)
        let jwtLive = jwt("sigLive", expOffsetSeconds: 1800, subject: "sid-live")
        await offersManager.update(sessionId: "sid-live", sessionToken: token(jwtLive, expiresInSeconds: 1800))

        let jwtEvents = jwt("sigEvents", expOffsetSeconds: 3600, subject: "sid-live")
        await inFlightEvents.update(sessionToken: token(jwtEvents, expiresInSeconds: 3600))

        let inFlightSessionId = await inFlightEvents.currentSessionId
        let inFlightAuth = await inFlightEvents.authorizationHeader
        XCTAssertEqual(inFlightSessionId, "sid-live")
        XCTAssertEqual(inFlightAuth, "Bearer \(jwtEvents)")

        let cartHeaders = TxnSessionManager.currentValidCartSession(roktTagId: "tag-1", store: store)
        XCTAssertEqual(cartHeaders?.sessionId, "sid-live")
        XCTAssertEqual(cartHeaders?.sessionToken, jwtEvents)

        let nextBatch = persistentManager(tagId: "tag-1", store: store)
        let nextBatchAuth = await nextBatch.authorizationHeader
        XCTAssertEqual(nextBatchAuth, "Bearer \(jwtEvents)")
    }
}
