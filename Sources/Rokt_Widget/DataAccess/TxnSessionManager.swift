// periphery:ignore:all
import Foundation

internal actor TxnSessionManager {
    // Actor isolation is not enough: `clearPersistedSession` is nonisolated, so without this it
    // can land between the epoch check and the write in `update` and restore a dropped session.
    private static let storeLock = NSLock()

    private let clock: () -> Date

    // nil disables persistence (in-memory only), preserving the lightweight test setup.
    private let roktTagId: String?
    private let store: TxnSessionStore?

    // Immutable, so it is read synchronously outside the actor in resolveTxnSessionManager.
    nonisolated let boundTagId: String?

    private var sessionId: String?
    private var token: String?
    private var expiresAt: Date?

    // Epoch at construction. A deliberate reset bumps the stored value, fencing out instances
    // built before it so an in-flight response cannot write its dead session back.
    private var capturedEpoch: Int = 0

    init(clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        self.roktTagId = nil
        self.store = nil
        self.boundTagId = nil
    }

    init(
        roktTagId: String,
        store: TxnSessionStore = UserDefaultsTxnSessionStore(),
        clock: @escaping () -> Date = Date.init
    ) {
        self.clock = clock
        self.roktTagId = roktTagId
        self.store = store
        self.boundTagId = roktTagId
        restoreFromStore()
    }

    var currentSessionId: String? {
        sessionId
    }

    var isExpired: Bool {
        hasExpired
    }

    // nil when there is no token or it has expired; the server then mints a
    // fresh session rather than returning 401.
    var authorizationHeader: String? {
        guard let token, !hasExpired else { return nil }
        if let jwtExp = TxnSessionPersistence.jwtExpirationDate(token),
           TxnSessionPersistence.isExpired(expiresAt: jwtExp, clock: clock) {
            return nil
        }
        return "Bearer \(token)"
    }

    func update(sessionId: String, sessionToken: TxnSessionToken) {
        Self.storeLock.lock()
        defer { Self.storeLock.unlock() }
        guard isCurrentEpochLocked() else { return }
        let now = clock()
        let bounded = sessionToken.clampingExpiry(now: now)
        let baseline = currentBaselineLocked(now: now)
        let resolved = TxnSessionPersistence.resolveToken(
            cachedSessionId: baseline.sessionId,
            cachedToken: baseline.token,
            cachedExpiresAt: baseline.expiresAt,
            incomingSessionId: sessionId,
            incomingToken: bounded.token,
            incomingExpiresAt: bounded.expiresAtDate
        )
        self.sessionId = sessionId
        token = resolved.token
        expiresAt = resolved.expiresAt
        persistLocked(includeSessionId: true)
    }

    // Token-only refresh for events responses (they carry no session id), keeping the session id.
    func update(sessionToken: TxnSessionToken) {
        Self.storeLock.lock()
        defer { Self.storeLock.unlock() }
        guard isCurrentEpochLocked() else { return }
        let now = clock()
        let bounded = sessionToken.clampingExpiry(now: now)
        let incomingSubject = TxnSessionPersistence.jwtSubject(bounded.token)
        if let incomingSubject,
           let activeSessionId = sessionId,
           !activeSessionId.isEmpty,
           incomingSubject != activeSessionId {
            // Do not pair this session's id with a JWT issued for a different session.
            return
        }
        let baseline = currentBaselineLocked(now: now)
        let hasActiveSessionId = sessionId.map { !$0.isEmpty } ?? false
        if !hasActiveSessionId {
            let storeHasSessionId = baseline.sessionId.map { !$0.isEmpty } ?? false
            let storeMovedToOtherLiveSession = storeHasSessionId
                && baseline.sessionId != incomingSubject
                && !TxnSessionPersistence.isExpired(expiresAt: baseline.expiresAt, clock: { now })
            if storeMovedToOtherLiveSession {
                // Another path wrote a different live session while this request was in flight;
                // keep only in-memory state so we do not overwrite the live persisted session.
                token = bounded.token
                expiresAt = bounded.expiresAtDate
                return
            }
            if let incomingSubject {
                let resolved = TxnSessionPersistence.resolveToken(
                    cachedSessionId: baseline.sessionId,
                    cachedToken: baseline.token,
                    cachedExpiresAt: baseline.expiresAt,
                    incomingSessionId: incomingSubject,
                    incomingToken: bounded.token,
                    incomingExpiresAt: bounded.expiresAtDate
                )
                sessionId = incomingSubject
                token = resolved.token
                expiresAt = resolved.expiresAt
                persistLocked(includeSessionId: true)
                return
            }
            if storeHasSessionId {
                // The store still holds an expired session id for cart headers, and the incoming
                // token carries no JWT subject to replace it as a pair; keep in memory only.
                token = bounded.token
                expiresAt = bounded.expiresAtDate
                return
            }
        }
        if let storeSessionId = baseline.sessionId,
           !storeSessionId.isEmpty,
           storeSessionId != sessionId {
            // The persisted store moved to another session; keep this instance's in-memory token
            // without overwriting the live session's persisted state.
            let local = TxnSessionPersistence.resolveToken(
                cachedSessionId: sessionId,
                cachedToken: token,
                cachedExpiresAt: expiresAt,
                incomingSessionId: sessionId,
                incomingToken: bounded.token,
                incomingExpiresAt: bounded.expiresAtDate
            )
            token = local.token
            expiresAt = local.expiresAt
            return
        }
        let resolved = TxnSessionPersistence.resolveToken(
            cachedSessionId: baseline.sessionId,
            cachedToken: baseline.token,
            cachedExpiresAt: baseline.expiresAt,
            incomingSessionId: sessionId,
            incomingToken: bounded.token,
            incomingExpiresAt: bounded.expiresAtDate
        )
        token = resolved.token
        expiresAt = resolved.expiresAt
        persistLocked(includeSessionId: false)
    }

    /// Invalidates the session and fences out in-flight writers.
    ///
    /// Fenced itself: a 401 means the session *this* instance was built on is dead, which says
    /// nothing about the session that is live now. Other instances keep their in-memory token so
    /// events already dispatched stay attributed to the customer who generated them.
    func clear() {
        Self.storeLock.lock()
        defer { Self.storeLock.unlock() }
        guard isCurrentEpochLocked() else { return }
        clearStateLocked(bumpEpoch: true)
    }

    /// Drops the persisted session and bumps the epoch, synchronously.
    ///
    /// Nonisolated so `Rokt.clearSession()` takes effect before the caller's next
    /// `selectPlacements`; hopping onto the actor would let a placement started microseconds
    /// later rehydrate what was just dropped. Takes `storeLock` because it bypasses isolation.
    nonisolated static func clearPersistedSession(
        store: TxnSessionStore = UserDefaultsTxnSessionStore()
    ) {
        storeLock.lock()
        defer { storeLock.unlock() }
        TxnSessionPersistence.clear(store: store)
        let current = Int(store.string(forKey: TxnSessionStoreKeys.epoch) ?? "") ?? 0
        store.setString(String(current &+ 1), forKey: TxnSessionStoreKeys.epoch)
    }

    /// Seeds a persisted session from partner handoff under `storeLock` so it stays ordered
    /// against concurrent offers/events updates and session clears.
    nonisolated static func seedPersistedSession(
        roktTagId: String,
        sessionId: String,
        sessionToken: TxnSessionToken,
        store: TxnSessionStore = UserDefaultsTxnSessionStore(),
        now: Date = Date()
    ) {
        storeLock.lock()
        defer { storeLock.unlock() }
        let existingTagId = store.string(forKey: TxnSessionStoreKeys.tagId)
        let existingSessionId = store.string(forKey: TxnSessionStoreKeys.sessionId)
        let sameBoundSession = existingTagId == roktTagId
            && existingSessionId == sessionId
            && !sessionId.isEmpty
        if !sameBoundSession {
            let current = Int(store.string(forKey: TxnSessionStoreKeys.epoch) ?? "") ?? 0
            store.setString(String(current &+ 1), forKey: TxnSessionStoreKeys.epoch)
        }
        TxnSessionPersistence.seed(
            roktTagId: roktTagId,
            sessionId: sessionId,
            sessionToken: sessionToken,
            store: store,
            now: now
        )
    }

    /// Session id and stored JWT for cart request headers, or nil when no session is bound.
    ///
    /// Reads both values atomically under `storeLock` so `rokt-session-token` is never paired
    /// with a different `rokt-session-id`. Does not gate on local expiry: the cart API requires
    /// `rokt-session-id` and tolerates an expired token for its session up to a day.
    /// Reads only; never mutates the store.
    nonisolated static func currentValidCartSession(
        roktTagId: String,
        store: TxnSessionStore = UserDefaultsTxnSessionStore()
    ) -> TxnCartSessionHeaders? {
        storeLock.lock()
        defer { storeLock.unlock() }
        guard TxnSessionPersistence.isBound(to: roktTagId, store: store) else { return nil }

        let snapshot = TxnSessionPersistence.readRaw(store: store)
        guard let sessionId = snapshot.sessionId, !sessionId.isEmpty else {
            return nil
        }

        let usableToken = TxnSessionPersistence.isUsableJWT(snapshot.token) ? snapshot.token : nil
        return TxnCartSessionHeaders(sessionId: sessionId, sessionToken: usableToken)
    }

    /// Session id for outbound request headers, or nil when no unexpired session is bound.
    ///
    /// Nonisolated so header construction need not hop onto the actor, and `storeLock`-guarded so
    /// it still sees a consistent pair: `update` persists the id and the expiry under that lock, so
    /// an unlocked read can pair a stale id with a fresh expiry and defeat the gate.
    ///
    /// Reads only; never mutates the store.
    nonisolated static func currentValidSessionId(
        roktTagId: String,
        store: TxnSessionStore = UserDefaultsTxnSessionStore(),
        clock: () -> Date = Date.init
    ) -> String? {
        storeLock.lock()
        defer { storeLock.unlock() }
        guard TxnSessionPersistence.isBound(to: roktTagId, store: store) else { return nil }

        let snapshot = TxnSessionPersistence.readRaw(store: store)
        guard let sessionId = snapshot.sessionId,
              !sessionId.isEmpty,
              !TxnSessionPersistence.isExpired(expiresAt: snapshot.expiresAt, clock: clock)
        else {
            return nil
        }

        return sessionId
    }

    private var hasExpired: Bool {
        TxnSessionPersistence.isExpired(expiresAt: expiresAt, clock: clock)
    }

    // MARK: - Store access (callers must already hold `storeLock`; NSLock is not reentrant)

    private func isCurrentEpochLocked() -> Bool {
        guard let store else { return true }
        return storedEpochLocked(store) == capturedEpoch
    }

    private func storedEpochLocked(_ store: TxnSessionStore) -> Int {
        Int(store.string(forKey: TxnSessionStoreKeys.epoch) ?? "") ?? 0
    }

    private func currentBaselineLocked(now: Date) -> TxnSessionSnapshot {
        guard let store, let roktTagId else {
            return TxnSessionSnapshot(sessionId: sessionId, token: token, expiresAt: expiresAt)
        }
        guard TxnSessionPersistence.isBound(to: roktTagId, store: store) else {
            return TxnSessionSnapshot(sessionId: nil, token: nil, expiresAt: nil)
        }
        return TxnSessionPersistence.readRaw(store: store, now: now)
    }

    private func restoreFromStore() {
        guard let store, let roktTagId else { return }
        Self.storeLock.lock()
        defer { Self.storeLock.unlock() }
        capturedEpoch = storedEpochLocked(store)
        // Only restore a session bound to the current tag id; otherwise start clean.
        // Must not call `clear()` here: we already hold `storeLock` (it is not reentrant),
        // and bumping the epoch would fence a healthy in-flight writer.
        guard TxnSessionPersistence.isBound(to: roktTagId, store: store) else {
            clearStateLocked(bumpEpoch: false)
            return
        }
        let now = clock()
        let raw = TxnSessionPersistence.readRaw(store: store, now: now)
        guard let restoredExpiresAt = raw.expiresAt else {
            // Clear corrupt or out-of-range persisted expiry values so restore starts clean.
            if let rawExpiry = store.string(forKey: TxnSessionStoreKeys.expiresAt), !rawExpiry.isEmpty {
                TxnSessionPersistence.clear(store: store)
            }
            sessionId = nil
            token = nil
            expiresAt = nil
            return
        }
        // Drop in-memory state on local expiry so offers and events mint a fresh session,
        // while keeping the persisted session id and JWT for cart requests until replaced
        // or explicitly cleared.
        if TxnSessionPersistence.isExpired(expiresAt: restoredExpiresAt, clock: { now }) {
            sessionId = nil
            token = nil
            expiresAt = nil
            return
        }
        sessionId = raw.sessionId
        token = raw.token
        expiresAt = restoredExpiresAt
    }

    // Housekeeping clears (tag-id mismatch, expired-on-restore) must not bump the epoch: they run
    // on every construction once state is stale, and would fence a healthy in-flight writer.
    private func clearStateLocked(bumpEpoch: Bool) {
        sessionId = nil
        token = nil
        expiresAt = nil
        guard let store else { return }
        TxnSessionPersistence.clear(store: store)
        guard bumpEpoch else { return }
        let next = storedEpochLocked(store) &+ 1
        store.setString(String(next), forKey: TxnSessionStoreKeys.epoch)
        capturedEpoch = next
    }

    private func persistLocked(includeSessionId: Bool) {
        guard let store, let roktTagId else { return }
        TxnSessionPersistence.persist(
            roktTagId: roktTagId,
            sessionId: sessionId,
            token: token,
            expiresAt: expiresAt,
            includeSessionId: includeSessionId,
            store: store
        )
    }
}
