import XCTest
@testable import Rokt_Widget

/// Covers the session id put on the `rokt-session-id` header for diagnostics, timings and cart.
/// It must track the txn session's own token expiry, and must never mutate the store — that is
/// what separates it from `getSession()`, which clears an expired session as a side effect.
final class TestCurrentValidSessionId: XCTestCase {

    private final class InMemoryTxnStore: TxnSessionStore {
        private var values: [String: String] = [:]
        func string(forKey key: String) -> String? { values[key] }
        func setString(_ value: String, forKey key: String) { values[key] = value }
        func removeValue(forKey key: String) { values[key] = nil }
    }

    private var store: InMemoryTxnStore!
    private var implementation: RoktInternalImplementation!

    override func setUp() {
        super.setUp()
        store = InMemoryTxnStore()
        implementation = RoktInternalImplementation()
        implementation.txnSessionStore = store
        implementation.roktTagId = "tag-1"
    }

    override func tearDown() {
        store = nil
        implementation = nil
        super.tearDown()
    }

    private func seed(
        sessionId: String = "session-a",
        tagId: String = "tag-1",
        expiresInSeconds: TimeInterval = 1800
    ) {
        TxnSessionPersistence.seed(
            roktTagId: tagId,
            sessionId: sessionId,
            sessionToken: TxnSessionToken(
                token: "jwt",
                expiresAt: Int64(Date().addingTimeInterval(expiresInSeconds).timeIntervalSince1970 * 1000)
            ),
            store: store
        )
    }

    func test_returnsSessionId_whenTokenIsUnexpired() {
        seed()

        XCTAssertEqual(implementation.currentValidSessionId(), "session-a")
    }

    func test_returnsNil_whenTokenHasExpired() {
        seed(expiresInSeconds: -1)

        XCTAssertNil(implementation.currentValidSessionId())
    }

    /// Expiry is inclusive, matching `TxnSessionPersistence.isExpired`.
    func test_returnsNil_atTheExpiryBoundary() {
        let now = Date()
        TxnSessionPersistence.seed(
            roktTagId: "tag-1",
            sessionId: "session-a",
            sessionToken: TxnSessionToken(
                token: "jwt",
                expiresAt: Int64(now.timeIntervalSince1970 * 1000)
            ),
            store: store
        )

        XCTAssertNil(implementation.currentValidSessionId(clock: { now }))
    }

    func test_returnsNil_whenNoExpiryIsPersisted() {
        store.setString("tag-1", forKey: TxnSessionStoreKeys.tagId)
        store.setString("session-a", forKey: TxnSessionStoreKeys.sessionId)

        XCTAssertNil(implementation.currentValidSessionId())
    }

    /// Another account's persisted session must not leak into this one's diagnostics.
    func test_returnsNil_whenStoreIsBoundToADifferentTagId() {
        seed(tagId: "tag-2")

        XCTAssertNil(implementation.currentValidSessionId())
    }

    func test_returnsNil_whenSdkHasNoTagId() {
        seed()
        implementation.roktTagId = nil

        XCTAssertNil(implementation.currentValidSessionId())
    }

    func test_returnsNil_whenSessionIdIsEmpty() {
        seed(sessionId: "")

        XCTAssertNil(implementation.currentValidSessionId())
    }

    /// Building a request header must not clear the session, unlike `getSession()`.
    func test_doesNotMutateTheStore_whenTokenHasExpired() {
        seed(expiresInSeconds: -1)

        XCTAssertNil(implementation.currentValidSessionId())

        XCTAssertEqual(store.string(forKey: TxnSessionStoreKeys.tagId), "tag-1")
        XCTAssertEqual(store.string(forKey: TxnSessionStoreKeys.sessionId), "session-a")
        XCTAssertEqual(store.string(forKey: TxnSessionStoreKeys.token), "jwt")
        XCTAssertNotNil(store.string(forKey: TxnSessionStoreKeys.expiresAt))
    }

    /// The reported bug: a session seen days ago is no longer stamped on new requests.
    func test_returnsNil_forASessionFromDaysAgo() {
        seed(expiresInSeconds: -6 * 24 * 60 * 60)

        XCTAssertNil(implementation.currentValidSessionId())
    }

    func test_currentValidCartSession_returnsUsableJWT_andOmitsNonJWT() {
        let validJWT = "eyJhbGciOiJFUzI1NiJ9.e30.sig1"
        TxnSessionPersistence.seed(
            roktTagId: "tag-1",
            sessionId: "session-a",
            sessionToken: TxnSessionToken(
                token: validJWT,
                expiresAt: Int64(Date().addingTimeInterval(1800).timeIntervalSince1970 * 1000)
            ),
            store: store
        )

        let cartSession = implementation.currentValidCartSession()
        XCTAssertEqual(cartSession?.sessionId, "session-a")
        XCTAssertEqual(cartSession?.sessionToken, validJWT)

        // A non-JWT placeholder for a new session omits the token while keeping session id.
        TxnSessionPersistence.seed(
            roktTagId: "tag-1",
            sessionId: "session-b",
            sessionToken: TxnSessionToken(
                token: "session-session-b",
                expiresAt: Int64(Date().addingTimeInterval(1800).timeIntervalSince1970 * 1000)
            ),
            store: store
        )

        let placeholderSession = implementation.currentValidCartSession()
        XCTAssertEqual(placeholderSession?.sessionId, "session-b")
        XCTAssertNil(placeholderSession?.sessionToken)
    }

    func test_currentValidCartSession_returnsSessionIdAndJWT_evenWhenExpired() {
        // Payload {"exp":1} encoded as base64url is eyJleHAiOjF9.
        let expiredJWT = "eyJhbGciOiJFUzI1NiJ9.eyJleHAiOjF9.sigPast"
        TxnSessionPersistence.seed(
            roktTagId: "tag-1",
            sessionId: "session-a",
            sessionToken: TxnSessionToken(
                token: expiredJWT,
                expiresAt: Int64(Date().addingTimeInterval(-600).timeIntervalSince1970 * 1000)
            ),
            store: store
        )

        XCTAssertNil(implementation.currentValidSessionId())
        let cartSession = implementation.currentValidCartSession()
        XCTAssertEqual(cartSession?.sessionId, "session-a")
        XCTAssertEqual(cartSession?.sessionToken, expiredJWT)
    }

    func test_currentValidCartSession_retainsCachedJWT_whenSetSessionOmitsExpiry() {
        let jwt1 = "eyJhbGciOiJFUzI1NiJ9.e30.sig1"
        let jwt2 = "eyJhbGciOiJFUzI1NiJ9.e30.sig2"
        let futureMs = Int64(Date().addingTimeInterval(1800).timeIntervalSince1970 * 1000)
        TxnSessionPersistence.seed(
            roktTagId: "tag-1",
            sessionId: "session-a",
            sessionToken: TxnSessionToken(token: jwt1, expiresAt: futureMs),
            store: store
        )

        implementation.setSession(RoktSession(sessionId: "session-a", sessionToken: jwt2))

        let cartSession = implementation.currentValidCartSession()
        XCTAssertEqual(cartSession?.sessionId, "session-a")
        XCTAssertEqual(cartSession?.sessionToken, jwt1)
    }

    func test_setSession_keepsDefaultTTLAndCartHeaders_whenOmittedExpiryAndJWTExpIsPast() {
        // Payload {"exp":1} encoded as base64url is eyJleHAiOjF9.
        let expiredJWT = "eyJhbGciOiJFUzI1NiJ9.eyJleHAiOjF9.sigPast"
        implementation.setSession(
            RoktSession(sessionId: "session-a", sessionToken: expiredJWT)
        )

        XCTAssertEqual(implementation.currentValidSessionId(), "session-a")
        let cartSession = implementation.currentValidCartSession()
        XCTAssertEqual(cartSession?.sessionId, "session-a")
        XCTAssertEqual(cartSession?.sessionToken, expiredJWT)
    }

    private func makeTestJWT(expSeconds: Int64, sig: String) -> String {
        let header = Data("{\"alg\":\"ES256\"}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let payload = Data("{\"exp\":\(expSeconds)}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "\(header).\(payload).\(sig)"
    }

    func test_setSession_omittedExpiresAt_usesFutureJWTExpClaim() {
        let expectedExpSeconds = Int64(Date().addingTimeInterval(7200).timeIntervalSince1970)
        let futureJWT = makeTestJWT(expSeconds: expectedExpSeconds, sig: "sigFuture")

        implementation.setSession(
            RoktSession(sessionId: "session-a", sessionToken: futureJWT, expiresAt: nil)
        )

        let expectedExpMs = expectedExpSeconds * 1000
        XCTAssertEqual(store.string(forKey: TxnSessionStoreKeys.expiresAt), String(expectedExpMs))
        XCTAssertEqual(implementation.getSession()?.expiresAt?.int64Value, expectedExpMs)
    }

    func test_expiredSession_restoreAndGetSession_preserveCartHeaders() async {
        let expiredJWT = makeTestJWT(expSeconds: 1, sig: "sigExpired")
        TxnSessionPersistence.seed(
            roktTagId: "tag-1",
            sessionId: "session-a",
            sessionToken: TxnSessionToken(
                token: expiredJWT,
                expiresAt: Int64(Date().addingTimeInterval(-600).timeIntervalSince1970 * 1000)
            ),
            store: store
        )

        let restoredManager = TxnSessionManager(roktTagId: "tag-1", store: store)
        let restoredSessionId = await restoredManager.currentSessionId
        let restoredAuthHeader = await restoredManager.authorizationHeader
        XCTAssertNil(restoredSessionId)
        XCTAssertNil(restoredAuthHeader)
        XCTAssertNil(implementation.getSession())

        let cartSession = implementation.currentValidCartSession()
        XCTAssertEqual(cartSession?.sessionId, "session-a")
        XCTAssertEqual(cartSession?.sessionToken, expiredJWT)
    }
}
