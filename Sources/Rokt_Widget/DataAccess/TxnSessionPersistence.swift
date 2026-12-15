import Foundation

/// UserDefaults keys shared by ``TxnSessionManager`` and the public session handoff APIs.
internal enum TxnSessionStoreKeys {
    static let tagId = "ROKT_TXN_TAG_ID"
    static let sessionId = "ROKT_TXN_SESSION_ID"
    static let token = "ROKT_TXN_SESSION_TOKEN"
    static let expiresAt = "ROKT_TXN_TOKEN_EXPIRES_AT"
    static let epoch = "ROKT_TXN_SESSION_EPOCH"
}

/// In-memory view of a persisted txn session (id + JWT + expiry).
internal struct TxnSessionSnapshot: Equatable {
    let sessionId: String?
    let token: String?
    let expiresAt: Date?
}

/// Atomic header pair for cart requests so `rokt-session-token` always matches `rokt-session-id`.
internal struct TxnCartSessionHeaders: Equatable {
    let sessionId: String
    let sessionToken: String?
}

/// Resolved token and session expiry after applying same-session JWT retention.
internal struct TxnResolvedSessionToken: Equatable {
    let token: String
    let expiresAt: Date
}

/// Synchronous read/write for the txn session store so public APIs can seed state
/// before the next offers/events call constructs a ``TxnSessionManager``.
internal enum TxnSessionPersistence {
    /// Longest token lifetime accepted from a server response or a partner handoff. Real tokens
    /// live for minutes; anything further out is clamped so the stored expiry always fits an `Int64`.
    static let maxTokenTTL: TimeInterval = 366 * 24 * 60 * 60

    private static let maxJWTByteCount = 16_384

    static func seed(
        roktTagId: String,
        sessionId: String,
        sessionToken: TxnSessionToken,
        store: TxnSessionStore = UserDefaultsTxnSessionStore(),
        now: Date = Date()
    ) {
        let existing: TxnSessionSnapshot? = isBound(to: roktTagId, store: store)
            ? readRaw(store: store, now: now)
            : nil
        let bounded = sessionToken.clampingExpiry(now: now)
        let resolved = resolveToken(
            cachedSessionId: existing?.sessionId,
            cachedToken: existing?.token,
            cachedExpiresAt: existing?.expiresAt,
            incomingSessionId: sessionId,
            incomingToken: bounded.token,
            incomingExpiresAt: bounded.expiresAtDate
        )
        store.setString(roktTagId, forKey: TxnSessionStoreKeys.tagId)
        store.setString(sessionId, forKey: TxnSessionStoreKeys.sessionId)
        store.setString(resolved.token, forKey: TxnSessionStoreKeys.token)
        if let milliseconds = epochMilliseconds(resolved.expiresAt) {
            writeExpiry(milliseconds: milliseconds, store: store)
        } else {
            store.removeValue(forKey: TxnSessionStoreKeys.expiresAt)
        }
    }

    /// Epoch milliseconds of `date`, or `nil` when the value does not fit an `Int64`.
    static func epochMilliseconds(_ date: Date) -> Int64? {
        Int64(exactly: (date.timeIntervalSince1970 * 1000).rounded(.down))
    }

    /// Clamps an epoch-millisecond expiry to `now + maxTokenTTL`.
    static func boundedExpiryMilliseconds(_ expiresAt: Int64, now: Date) -> Int64 {
        min(expiresAt, epochMilliseconds(now.addingTimeInterval(maxTokenTTL)) ?? Int64.max)
    }

    static func isBound(to roktTagId: String, store: TxnSessionStore) -> Bool {
        store.string(forKey: TxnSessionStoreKeys.tagId) == roktTagId
    }

    static func clear(store: TxnSessionStore) {
        store.removeValue(forKey: TxnSessionStoreKeys.tagId)
        store.removeValue(forKey: TxnSessionStoreKeys.sessionId)
        store.removeValue(forKey: TxnSessionStoreKeys.token)
        store.removeValue(forKey: TxnSessionStoreKeys.expiresAt)
    }

    static func persist(
        roktTagId: String,
        sessionId: String?,
        token: String?,
        expiresAt: Date?,
        includeSessionId: Bool,
        store: TxnSessionStore
    ) {
        // Always record the tag-id binding: restore treats a missing/mismatched
        // tag id as another account's data and clears the session, so a token persisted
        // without it would never survive a reload.
        store.setString(roktTagId, forKey: TxnSessionStoreKeys.tagId)
        if includeSessionId, let sessionId {
            store.setString(sessionId, forKey: TxnSessionStoreKeys.sessionId)
        }
        if let token {
            store.setString(token, forKey: TxnSessionStoreKeys.token)
        }
        if let expiresAt {
            if let milliseconds = epochMilliseconds(expiresAt) {
                writeExpiry(milliseconds: milliseconds, store: store)
            } else {
                store.removeValue(forKey: TxnSessionStoreKeys.expiresAt)
            }
        }
    }

    /// Returns true when `token` has the three-segment base64url JWT form, distinguishing a
    /// session JWT from `session-<id>` placeholders without validating signature or expiry.
    static func isUsableJWT(_ token: String?) -> Bool {
        guard let token, !token.isEmpty else { return false }
        let parts = token.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return false }
        for part in parts {
            guard !part.isEmpty else { return false }
            for byte in part.utf8 {
                let isUpper = byte >= 0x41 && byte <= 0x5A
                let isLower = byte >= 0x61 && byte <= 0x7A
                let isDigit = byte >= 0x30 && byte <= 0x39
                let isURLSafe = byte == 0x2D || byte == 0x5F
                guard isUpper || isLower || isDigit || isURLSafe else {
                    return false
                }
            }
        }
        return true
    }

    /// Extracts the JWT `exp` claim (Unix epoch seconds) when present and numeric.
    static func jwtExpirationDate(_ token: String) -> Date? {
        guard let payload = jwtPayload(token),
              let expValue = payload["exp"] as? NSNumber,
              CFGetTypeID(expValue) != CFBooleanGetTypeID()
        else {
            return nil
        }
        let seconds = expValue.doubleValue
        guard seconds.isFinite else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// Extracts the JWT `sub` claim when present and a non-empty string.
    static func jwtSubject(_ token: String) -> String? {
        guard let payload = jwtPayload(token),
              let subject = payload["sub"] as? String,
              !subject.isEmpty
        else {
            return nil
        }
        return subject
    }

    private static func jwtPayload(_ token: String) -> [String: Any]? {
        guard isUsableJWT(token), token.utf8.count <= maxJWTByteCount else { return nil }
        let parts = token.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        return decodeBase64URLJSONObject(parts[1])
    }

    /// Resolves the session token and persisted session expiry for `incomingSessionId`.
    ///
    /// Keeps a cached JWT for the same session unless an incoming JWT carries a strictly later
    /// `exp` claim (or the cached JWT lacks `exp` while the incoming JWT carries one). Placeholders,
    /// ties, and earlier `exp` values keep the cached JWT while still allowing the session's
    /// persisted expiry to advance with the incoming response. Non-JWT cached values and session
    /// changes adopt the incoming token.
    static func resolveToken(
        cachedSessionId: String?,
        cachedToken: String?,
        cachedExpiresAt: Date?,
        incomingSessionId: String?,
        incomingToken: String,
        incomingExpiresAt: Date
    ) -> TxnResolvedSessionToken {
        guard let incomingSessionId,
              !incomingSessionId.isEmpty,
              let cachedSessionId,
              cachedSessionId == incomingSessionId,
              let cachedToken,
              isUsableJWT(cachedToken)
        else {
            return TxnResolvedSessionToken(token: incomingToken, expiresAt: incomingExpiresAt)
        }

        let sessionExpiresAt = cachedExpiresAt.map { max($0, incomingExpiresAt) } ?? incomingExpiresAt

        guard isUsableJWT(incomingToken) else {
            return TxnResolvedSessionToken(token: cachedToken, expiresAt: sessionExpiresAt)
        }

        if let incomingSubject = jwtSubject(incomingToken), incomingSubject != incomingSessionId {
            return TxnResolvedSessionToken(token: cachedToken, expiresAt: sessionExpiresAt)
        }

        let shouldReplace: Bool
        switch (jwtExpirationDate(cachedToken), jwtExpirationDate(incomingToken)) {
        case let (cachedExp?, incomingExp?):
            shouldReplace = incomingExp > cachedExp
        case (nil, .some):
            shouldReplace = true
        case (.some, nil), (nil, nil):
            shouldReplace = false
        }

        return TxnResolvedSessionToken(
            token: shouldReplace ? incomingToken : cachedToken,
            expiresAt: sessionExpiresAt
        )
    }

    private static func decodeBase64URLJSONObject(_ segment: Substring) -> [String: Any]? {
        var base64 = segment
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 {
            return nil
        }
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return object
    }

    // Integer epoch ms, so public getSession round-trips without float drift.
    private static func writeExpiry(milliseconds: Int64, store: TxnSessionStore) {
        store.setString(String(milliseconds), forKey: TxnSessionStoreKeys.expiresAt)
    }

    static func isExpired(expiresAt: Date?, clock: () -> Date) -> Bool {
        guard let expiresAt else { return true }
        return clock() >= expiresAt
    }

    static func readRaw(store: TxnSessionStore, now: Date = Date()) -> TxnSessionSnapshot {
        let sessionId = store.string(forKey: TxnSessionStoreKeys.sessionId)
        let token = store.string(forKey: TxnSessionStoreKeys.token)
        let expiresAt = store.string(forKey: TxnSessionStoreKeys.expiresAt)
            .flatMap(Double.init)
            .flatMap { Self.date(fromEpochMilliseconds: $0, now: now) }
        return TxnSessionSnapshot(sessionId: sessionId, token: token, expiresAt: expiresAt)
    }

    // `Double.init` accepts "inf", "nan" and exponents past Int64, and a store written before this
    // bound existed may hold a far-future value. Anything non-finite, negative or beyond
    // `now + maxTokenTTL` reads as "no expiry" (already expired), so it is cleared instead of being
    // converted back to an integer or authorizing requests for years. Both the legacy
    // Double-formatted string and the integer string are accepted.
    private static func date(fromEpochMilliseconds milliseconds: Double, now: Date) -> Date? {
        let cap = now.addingTimeInterval(maxTokenTTL).timeIntervalSince1970 * 1000
        guard milliseconds.isFinite, milliseconds >= 0, milliseconds <= cap else { return nil }
        return Date(timeIntervalSince1970: milliseconds/1000)
    }
}
