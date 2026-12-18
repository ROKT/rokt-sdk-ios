import Foundation
internal import RoktUXHelper

class PlatformEventProcessor {
    static let pageSignalLoad = "page_signal_load_start"
    private static let errorCodeKey = "code"
    private static let errorStackTraceKey = "stackTrace"

    // Timing metadata keys as the renderer now emits them in the v2 events `data` object
    // (snake_case). Distinct from the Timings-API request keys (`timingsPluginIdKey` etc.),
    // which remain camelCase — that is a separate contract.
    private static let dataPluginIdKey = "plugin_id"
    private static let dataPluginNameKey = "plugin_name"
    private static let dataEventTimeKey = "event_time"
    private static let pageSignalLoadCompleteKey = "page_signal_load_complete"
    // Fresh on every render, so a re-shown layout would otherwise never match its earlier impression.
    private static let perRenderTimingKeys = [dataEventTimeKey, pageSignalLoad, pageSignalLoadCompleteKey]

    // Routing keys the renderer flattens into `data`; kept out of the dedup attribute set.
    private static let parentIdKey = "parent_id"
    private static let tokenKey = "token"
    private static let pageInstanceGuidKey = "page_instance_guid"
    private static let interactionTypeKey = "interaction_type"

    // Wire event-type strings emitted by RoktUXHelper's v2 sessions/events payload.
    private enum Wire {
        static let impression = "impression"
        static let sdkDiagnostic = "sdk_diagnostic"
        static let userInteraction = "user_interaction"
        static let productItemResponse = "product_item_response"
        static let instantPurchaseInitiated = "cart_item_instant_purchase_initiated"
        static let instantPurchase = "cart_item_instant_purchase"
        static let instantPurchaseFailure = "cart_item_instant_purchase_failure"
        static let instantPurchaseDismissal = "instant_purchase_dismissal"
    }

    var processedEvents = ThreadSafeSet<ProcessedEvent>()
    private let stateBagManager: StateBagManaging?
    private let implementationProvider: () -> RoktInternalImplementation?

    init(stateBagManager: StateBagManaging? = StateBagManager(),
         roktImplementation: RoktInternalImplementation? = nil) {
        self.stateBagManager = stateBagManager
        if let roktImplementation {
            implementationProvider = { [weak roktImplementation] in roktImplementation }
        } else {
            implementationProvider = { Rokt.shared.roktImplementation }
        }
    }

    func insertProcessedEvent(_ req: EventRequest) -> Bool {
        let pendingEvent = ProcessedEvent(
            sessionId: req.sessionId,
            parentGuid: req.parentGuid,
            eventType: req.eventType.rawValue,
            pageInstanceGuid: req.pageInstanceGuid,
            attributes: Self.dictionary(from: req.attributes)
        )
        return processedEvents.insert(pendingEvent).inserted
    }

    /// Decodes the v2 `sessions/events` payload emitted by RoktUXHelper's `onRoktPlatformEvent`
    /// and drives the SDK's timing, diagnostics, instant-purchase, dedup and dispatch side-effects.
    func process(_ eventPayload: [String: Any],
                 executeId: String,
                 cacheProperties: LayoutPageCacheProperties?) {
        do {
            let data = try JSONSerialization.data(withJSONObject: eventPayload, options: [])
            let events = try JSONDecoder().decode(PlatformEventBatch.self, from: data).events

            processTimingRequests(events: events, selectionId: executeId)
            sendDiagnostics(events: events)
            processInstantPurchase(events: events, executeId: executeId)
            sendAndCacheEvents(events: events, cacheProperties: cacheProperties)
        } catch {
            RoktLogger.shared.error("Failed to process platform events", error: error)
        }
    }

    private func processInstantPurchase(events: [PlatformEvent], executeId: String) {
        events.filter { $0.eventType == Wire.instantPurchaseInitiated }.forEach { _ in
            stateBagManager?.initiateInstantPurchase(id: executeId)
        }
        events.filter {
            $0.eventType == Wire.instantPurchase || $0.eventType == Wire.instantPurchaseFailure
        }.forEach { _ in
            stateBagManager?.finishInstantPurchase(id: executeId)
        }
        events.filter { $0.eventType == Wire.instantPurchaseDismissal }.forEach { _ in
            stateBagManager?.getState(id: executeId)?
                .onRoktEvent?(RoktEvent.InstantPurchaseDismissal(identifier: executeId))
        }
    }

    private func processTimingRequests(events: [PlatformEvent], selectionId: String) {
        guard let implementation = implementationProvider() else { return }
        // SignalImpression events carrying the placement-interactive marker; they hold the
        // pluginId/pluginName/eventTime in the flattened `data` map.
        events.filter {
            $0.eventType == Wire.impression && $0.data[Self.pageSignalLoad] != nil
        }.forEach { event in
            guard let pluginId = event.data[Self.dataPluginIdKey] else {
                return
            }

            let pluginName = event.data[Self.dataPluginNameKey]
            let eventTime = event.data[Self.dataEventTimeKey]
                .flatMap(EventDateFormatter.dateFormatter.date(from:))

            implementation.processedTimingsRequests?.setPlacementInteractiveTime(
                selectionId: selectionId,
                eventTime
            )
            implementation.processedTimingsRequests?.setPluginAttributes(
                selectionId: selectionId,
                pluginId: pluginId,
                pluginName: pluginName
            )
            implementation.processedTimingsRequests?.processTimingsRequest(
                selectionId: selectionId
            )
        }
    }

    private func sendDiagnostics(events: [PlatformEvent]) {
        events.filter { $0.eventType == Wire.sdkDiagnostic }.forEach {
            RoktAPIHelper.sendDiagnostics(message: $0.data[Self.errorCodeKey] ?? "",
                                          callStack: $0.data[Self.errorStackTraceKey] ?? "",
                                          sessionId: $0.sessionId)
        }
    }

    private func sendAndCacheEvents(events: [PlatformEvent],
                                    cacheProperties: LayoutPageCacheProperties?) {
        let nonDiagnosticEvents = events.filter { $0.eventType != Wire.sdkDiagnostic }
        guard !nonDiagnosticEvents.isEmpty, let implementation = implementationProvider() else { return }

        let sendEvents = { (events: [PlatformEvent]) in
            RealTimeEventManager.shared.markEventsAsTriggered(
                triggeredEvents: events.map { Self.realTimeTrigger(from: $0) }
            )
            var sessionOrder: [String] = []
            var eventsBySession: [String: [TxnEvent]] = [:]
            for event in events {
                if eventsBySession[event.sessionId] == nil {
                    sessionOrder.append(event.sessionId)
                }
                eventsBySession[event.sessionId, default: []].append(Self.txnEvent(from: event))
            }
            for sessionId in sessionOrder {
                guard let batch = eventsBySession[sessionId], !batch.isEmpty else { continue }
                implementation.dispatchTxnEvents(
                    batch,
                    sourceSessionId: sessionId.isEmpty ? nil : sessionId
                )
            }
        }

        // In-memory dedup runs unconditionally, regardless of cache state. Always-resend events
        // (user interactions and product responses) are exempt so repeated actions are never dropped.
        // A placement rendered from the cache also checks its own set: a later execute may have
        // replaced the shared one, and an event it already sent must not go out again.
        let sentEventHashes = implementation.sentEventHashes
        var newEventHashes: [String] = []
        let newEvents = nonDiagnosticEvents.filter { event in
            guard Self.shouldDeduplicate(event) else { return true }
            let hash = Self.processedEvent(from: event).getHashString()
            if cacheProperties?.sentEventHashes.contains(hash) == true {
                _ = sentEventHashes.insert(hash)
                return false
            }
            guard sentEventHashes.insert(hash).inserted else { return false }
            newEventHashes.append(hash)
            return true
        }
        guard !newEvents.isEmpty else { return }

        sendEvents(newEvents)

        // Cache-persistence stays gated: only persist the sent-event hashes when the cache is
        // enabled and this placement came with cache properties, which it only has when its own
        // execute had caching configured. The current config is not checked: a later execute
        // with a different config must not stop a placement still on screen from persisting.
        guard implementation.initFeatureFlags.isEnabled(.cacheEnabled),
              let cacheProperties
        else { return }

        // Persist this placement's own hashes, never the shared set: a later execute may have replaced
        // the shared set, and writing it here would drop the hashes this generation already sent.
        newEventHashes.forEach { _ = cacheProperties.sentEventHashes.insert($0) }
        ExperienceCacheManager.cacheExperiencesViewStateSentEventHashes(viewName: cacheProperties.viewName,
                                                                        attributes: cacheProperties
                                                                            .experienceCacheAttributes,
                                                                        generation: cacheProperties.generation,
                                                                        sentEventHashes: cacheProperties
                                                                            .sentEventHashes.allElements)
    }

    // SignalUserInteraction and SignalActivation both map to `user_interaction`; each action
    // must still be forwarded. Product responses are also repeatable taps and must not deduplicate.
    private static func shouldDeduplicate(_ event: PlatformEvent) -> Bool {
        return event.eventType != Wire.userInteraction && event.eventType != Wire.productItemResponse
    }

    // MARK: - Mapping

    private static func processedEvent(from event: PlatformEvent) -> ProcessedEvent {
        var attributes = event.data
        // Routing/volatile fields are keyed separately (or would defeat dedup on token rotation).
        attributes.removeValue(forKey: parentIdKey)
        attributes.removeValue(forKey: tokenKey)
        attributes.removeValue(forKey: pageInstanceGuidKey)
        perRenderTimingKeys.forEach { attributes.removeValue(forKey: $0) }
        return ProcessedEvent(
            sessionId: event.sessionId,
            parentGuid: event.data[parentIdKey] ?? "",
            eventType: event.eventType,
            pageInstanceGuid: event.data[pageInstanceGuidKey] ?? "",
            attributes: attributes
        )
    }

    // The renderer already produced the v2 wire shape (registry event_type + flattened data with
    // parent_id/token/page_instance_guid/capture_method), so the SDK forwards it verbatim under its
    // own channel/auth — no re-mapping needed.
    private static func txnEvent(from event: PlatformEvent) -> TxnEvent {
        TxnEvent(
            eventType: event.eventType,
            instanceId: event.instanceId,
            timestamp: event.timestamp.flatMap(acceptedTimestamp),
            data: event.data.mapValues { TxnEventDataValue.string($0) }
        )
    }

    private static func realTimeTrigger(from event: PlatformEvent) -> RealTimeTrigger {
        let eventTime = event.timestamp
            .map { EventDateFormatter.getDateString(Date(timeIntervalSince1970: Double($0)/1000)) }
            ?? EventDateFormatter.getDateString(Date())
        return RealTimeTrigger(
            parentGuid: event.data[parentIdKey] ?? "",
            // Untriggered events from the offers response are keyed by the legacy signal name
            // (e.g. `SignalResponse`), so bridge the wire event_type back for matching.
            eventTypeKey: legacySignalName(
                for: event.eventType,
                interactionType: event.data[interactionTypeKey]
            ),
            eventTime: eventTime
        )
    }

    private static func dictionary(from nameValues: [RoktEventNameValue]) -> [String: String] {
        nameValues.reduce(into: [String: String]()) { $0[$1.name] = $1.value }
    }

    // Omit implausible timestamps so event delivery can use receive-time instead.
    private static let minAcceptedTimestampMs: Int64 = 946_684_800_000
    private static let maxAcceptedTimestampMs: Int64 = 4_133_980_800_000
    private static func acceptedTimestamp(_ ms: Int64) -> Int64? {
        (minAcceptedTimestampMs..<maxAcceptedTimestampMs).contains(ms) ? ms : nil
    }

    // Wire event_type -> legacy signal name, mirroring RoktUXEventType.rawValue. Used only to match
    // the offers response's untriggered real-time-event keys, which still use the legacy names.
    static func legacySignalName(for wireEventType: String, interactionType: String? = nil) -> String {
        switch wireEventType {
        case Wire.impression: return "SignalImpression"
        case "viewed": return "SignalViewed"
        case "signal_response": return "SignalResponse"
        case Wire.productItemResponse: return "SignalProductItemResponse"
        case "signal_gated_response": return "SignalGatedResponse"
        case "dismissal": return "SignalDismissal"
        case "signal_initialize": return "SignalInitialize"
        case "load_start": return "SignalLoadStart"
        case "load_complete": return "SignalLoadComplete"
        case Wire.userInteraction:
            return interactionType == "activation" ? "SignalActivation" : "SignalUserInteraction"
        case Wire.sdkDiagnostic: return "SignalSdkDiagnostic"
        case Wire.instantPurchase: return "SignalCartItemInstantPurchase"
        case Wire.instantPurchaseFailure: return "SignalCartItemInstantPurchaseFailure"
        case Wire.instantPurchaseInitiated: return "SignalCartItemInstantPurchaseInitiated"
        case Wire.instantPurchaseDismissal: return "SignalInstantPurchaseDismissal"
        case "capture_attributes": return "CaptureAttributes"
        default: return wireEventType
        }
    }
}

// MARK: - v2 sessions/events wire shape

/// The `onRoktPlatformEvent` payload: RoktUXHelper's v2 `sessions/events` body.
private struct PlatformEventBatch: Decodable {
    let events: [PlatformEvent]
}

private struct PlatformEvent: Decodable {
    let eventType: String
    let instanceId: String
    let sessionId: String
    let timestamp: Int64?
    let data: [String: String]

    enum CodingKeys: String, CodingKey {
        case eventType = "event_type"
        case instanceId = "instance_id"
        case sessionId = "session_id"
        case timestamp
        case data
    }
}
