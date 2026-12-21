import Foundation
import RoktContracts
import SwiftUI
import UIKit
internal import RoktUXHelper

internal struct PlacementPageKey: Hashable {
    internal let pageScopeId: String
    internal let identifier: String
}

/// Effective privacy flags combined from setter `RoktPrivacyControl` and per-call attributes.
internal struct EffectivePrivacyPosture: Equatable {
    internal let noFunctional: Bool
    internal let noTargeting: Bool
    internal let doNotShareOrSell: Bool
    internal let gpcEnabled: Bool

    internal static func resolve(
        attributes: [String: String],
        privacyControl: RoktPrivacyControl?
    ) -> EffectivePrivacyPosture {
        let payload = RoktAPIHelper.getPrivacyControlPayload(
            attributes: attributes,
            privacyControl: privacyControl
        )
        return EffectivePrivacyPosture(
            noFunctional: payload[RoktAPIHelper.noFunctionalKey] == true,
            noTargeting: payload[RoktAPIHelper.noTargetingKey] == true,
            doNotShareOrSell: payload[RoktAPIHelper.doNotShareOrSellKey] == true,
            gpcEnabled: payload[RoktAPIHelper.gpcEnabledKey] == true
        )
    }

    internal func merged(with other: EffectivePrivacyPosture) -> EffectivePrivacyPosture {
        EffectivePrivacyPosture(
            noFunctional: noFunctional || other.noFunctional,
            noTargeting: noTargeting || other.noTargeting,
            doNotShareOrSell: doNotShareOrSell || other.doNotShareOrSell,
            gpcEnabled: gpcEnabled || other.gpcEnabled
        )
    }

    /// Returns `true` when `other` introduces an opt-out or GPC flag that is `false` on `self`.
    internal func isStricter(_ other: EffectivePrivacyPosture) -> Bool {
        (other.noFunctional && !noFunctional)
            || (other.noTargeting && !noTargeting)
            || (other.doNotShareOrSell && !doNotShareOrSell)
            || (other.gpcEnabled && !gpcEnabled)
    }

    internal var hasAnyOptOutOrGpc: Bool {
        noFunctional || noTargeting || doNotShareOrSell || gpcEnabled
    }

    internal func mergedPrivacyControl(base: RoktPrivacyControl?) -> RoktPrivacyControl? {
        guard noFunctional || noTargeting || doNotShareOrSell || base != nil else {
            return nil
        }
        return RoktPrivacyControl(
            noFunctionalNumber: noFunctional ? NSNumber(value: true) : base?.noFunctional,
            noTargetingNumber: noTargeting ? NSNumber(value: true) : base?.noTargeting,
            doNotShareOrSellNumber: doNotShareOrSell ? NSNumber(value: true) : base?.doNotShareOrSell
        )
    }

    internal func mergedAttributes(base: [String: String]) -> [String: String] {
        var result = base
        if gpcEnabled {
            result[RoktAPIHelper.gpcEnabledKey] = "true"
        }
        return result
    }
}

internal enum PlacementResponseInspector {
    internal struct PluginDescriptor {
        internal let index: Int
        internal let pluginId: String
        internal let targetElementSelector: String?
        // periphery:ignore
        internal let isOverlayOrBottomSheet: Bool
    }

    internal struct InspectionResult {
        internal let embeddedPlugins: [PluginDescriptor]
        internal let overlayPlugins: [PluginDescriptor]
    }

    internal static func inspect(_ rawJson: String) -> InspectionResult? {
        guard let data = rawJson.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let plugins = root["plugins"] as? [[String: Any]] else {
            return nil
        }

        var embedded: [PluginDescriptor] = []
        var overlays: [PluginDescriptor] = []

        for (index, item) in plugins.enumerated() {
            guard let plugin = item["plugin"] as? [String: Any] else { continue }
            let pluginId = (plugin["id"] as? String) ?? ""
            let selector = plugin["target_element_selector"] as? String
            let isOverlay = isOverlayPlugin(plugin)
            let descriptor = PluginDescriptor(
                index: index,
                pluginId: pluginId,
                targetElementSelector: selector,
                isOverlayOrBottomSheet: isOverlay
            )
            if isOverlay {
                overlays.append(descriptor)
            } else {
                embedded.append(descriptor)
            }
        }

        return InspectionResult(embeddedPlugins: embedded, overlayPlugins: overlays)
    }

    internal static func filteredResponseJson(from rawJson: String, keepingIndices: Set<Int>) -> String? {
        guard let data = rawJson.data(using: .utf8),
              var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let plugins = root["plugins"] as? [Any] else {
            return nil
        }
        let filtered = plugins.enumerated().compactMap { index, element in
            keepingIndices.contains(index) ? element : nil
        }
        root["plugins"] = filtered
        guard let serialized = try? JSONSerialization.data(withJSONObject: root) else {
            return nil
        }
        return String(data: serialized, encoding: .utf8)
    }

    private static func isOverlayPlugin(_ plugin: [String: Any]) -> Bool {
        guard let config = plugin["config"] as? [String: Any],
              let outerSchemaString = config["outer_layout_schema"] as? String,
              let outerData = outerSchemaString.data(using: .utf8),
              let outerJson = try? JSONSerialization.jsonObject(with: outerData) as? [String: Any],
              let layout = outerJson["layout"] as? [String: Any],
              let layoutType = layout["type"] as? String else {
            return false
        }
        let lowered = layoutType.lowercased()
        return lowered == "overlay" || lowered == "bottomsheet"
    }
}

internal struct PlacementSlotRegistration {
    internal let slotId: String
    internal let pageScopeId: String
    internal let identifier: String
    internal let location: String
    internal let attributes: [String: String]
    internal let config: RoktConfig?
    internal let placementOptions: RoktPlacementOptions?
    internal let onEvent: ((RoktEvent) -> Void)?
    internal let isTriggered: Bool
    internal let target: SlotRenderTarget
}

/// Page-scoped store that owns SwiftUI `RoktLayout` placement selection, slot attachment,
/// session/privacy generation invalidation, cache inputs, and visibility-gated overlay launches.
@MainActor
internal final class PlacementPageStore {
    internal enum FailureReason {
        case transient
        case noOffers
    }

    internal struct LocationSlice {
        // periphery:ignore
        internal let locationKey: String
        internal let exactSelector: String
        internal let pluginId: String
        internal let proxy: SlotLoaderProxy
        internal var everAttached = false
        internal var everClaimedByExactLocation = false
        internal var activeOwnerSlotId: String?
        internal var ownedByFallback = false
        internal var closed = false
        internal var intentionallyHidden = false
        internal var pendingEvents: [RoktEvent] = []
    }

    private struct MountedSlot {
        let slotId: String
        let location: String
        let locationKey: String
        var attributes: [String: String]
        let config: RoktConfig?
        let placementOptions: RoktPlacementOptions?
        let onEvent: ((RoktEvent) -> Void)?
        var isTriggered: Bool
        weak var target: SlotRenderTarget?
    }

    private struct LoadingState {
        let selectionId: String
        let startDate: Date
        let sessionGeneration: UInt64
        let privacyGeneration: UInt64
        let requestPrivacyControl: RoktPrivacyControl?
        let effectivePrivacy: EffectivePrivacyPosture
        let requestAttributes: [String: String]
        let requestConfig: RoktConfig
        let cacheAttributes: [String: String]
        let triggerSlotId: String
        let triggerSlotOnEvent: ((RoktEvent) -> Void)?
    }

    private struct PendingOverlayPayload {
        let layoutPage: LayoutPageExecutePayload
        let selectionId: String
        let renderExecuteId: String
        let overlayIdentifiers: [String?]
        let startDate: Date
        let requestAttributes: [String: String]
        let requestConfig: RoktConfig
    }

    private struct ReadyState {
        let selectionId: String
        // periphery:ignore
        let startDate: Date
        let sessionGeneration: UInt64
        let privacyGeneration: UInt64
        let requestPrivacyControl: RoktPrivacyControl?
        let effectivePrivacy: EffectivePrivacyPosture
        // periphery:ignore
        let requestAttributes: [String: String]
        // periphery:ignore
        let requestConfig: RoktConfig
        var slicesByLocation: [String: LocationSlice]
        var sliceOrder: [String]
        var pluginIdToLocationKey: [String: String]
        // periphery:ignore
        var unattachedPlugins: [String]
        var activeExecuteIds: Set<String>
        var overlaysLaunched: Bool
        var pendingOverlayPayload: PendingOverlayPayload?
        let triggerSlotId: String
        let triggerSlotOnEvent: ((RoktEvent) -> Void)?
    }

    private struct LaunchedOverlayExecution {
        let triggerSlotId: String
        var remainingIdentifiers: [String?]
    }

    private struct FailedState {
        let reason: FailureReason
        let sessionGeneration: UInt64
        let privacyGeneration: UInt64
        let requestPrivacyControl: RoktPrivacyControl?
    }

    private enum EntryState {
        case idle
        case loading(LoadingState)
        case ready(ReadyState)
        case failed(FailedState)
        case invalidated
        case ended
    }

    private final class PageEntry {
        var state: EntryState = .idle
        var mountedSlots: [String: MountedSlot] = [:]
        var slotAttachOrder: [String] = []
        var lastTriggerSlotId: String?
    }

    private final class WeakHostBox {
        weak var controller: UIViewController?

        init(_ controller: UIViewController) {
            self.controller = controller
        }
    }

    private weak var implementation: RoktInternalImplementation?
    private var entries: [PlacementPageKey: PageEntry] = [:]
    private var invalidatedScopes: Set<String> = []
    private var visibleSlotsByScope: [String: Set<String>] = [:]
    private var hostControllersByScope: [String: WeakHostBox] = [:]
    private var pendingOverlayPollTasks: [String: Task<Void, Never>] = [:]
    private var pendingOverlayPollTokens: [String: UUID] = [:]
    private var launchedOverlaysByExecuteId: [String: LaunchedOverlayExecution] = [:]

    // Test-only observation hook invoked whenever the store launches an overlay/bottom-sheet batch.
    internal var onOverlayLaunchedForTesting: ((PlacementPageKey, String) -> Void)?

    internal init(implementation: RoktInternalImplementation) {
        self.implementation = implementation
    }

    internal static func normalizeLocation(_ location: String) -> String {
        location.lowercased()
    }

    // periphery:ignore
    internal func hasActiveEntry(for key: PlacementPageKey) -> Bool {
        guard let entry = entries[key] else { return false }
        switch entry.state {
        case .idle, .loading, .ready, .failed:
            return true
        case .invalidated, .ended:
            return false
        }
    }

    // periphery:ignore
    internal func hasPendingOverlay(for key: PlacementPageKey) -> Bool {
        guard case .ready(let ready) = entries[key]?.state else { return false }
        return ready.pendingOverlayPayload != nil
    }

    // periphery:ignore
    internal func overlaysLaunched(for key: PlacementPageKey) -> Bool {
        guard case .ready(let ready) = entries[key]?.state else { return false }
        return ready.overlaysLaunched
    }

    internal func attachSlot(_ registration: PlacementSlotRegistration) {
        let key = PlacementPageKey(
            pageScopeId: registration.pageScopeId,
            identifier: registration.identifier
        )
        let entry = entryForKey(key)
        let locationKey = Self.normalizeLocation(registration.location)
        let slot = MountedSlot(
            slotId: registration.slotId,
            location: registration.location,
            locationKey: locationKey,
            attributes: registration.attributes,
            config: registration.config,
            placementOptions: registration.placementOptions,
            onEvent: registration.onEvent,
            isTriggered: registration.isTriggered,
            target: registration.target
        )
        entry.mountedSlots[registration.slotId] = slot
        if !entry.slotAttachOrder.contains(registration.slotId) {
            entry.slotAttachOrder.append(registration.slotId)
        }

        if checkAndInvalidateIfStricterPrivacy(
            key: key,
            entry: entry,
            attributes: registration.attributes
        ) {
            registration.target.clearEmbeddedView()
            return
        }

        switch entry.state {
        case .idle:
            if registration.isTriggered {
                startSelection(for: key, entry: entry, triggerSlot: slot)
            }
        case .loading:
            if !validateActiveGenerations(for: key, entry: entry) {
                registration.target.clearEmbeddedView()
            }
        case .ready:
            if !validateActiveGenerations(for: key, entry: entry) {
                registration.target.clearEmbeddedView()
                return
            }
            bindMountedSlot(slot, in: entry, identifier: registration.identifier)
        case .failed(let failed) where failed.reason == .transient:
            if !validateActiveGenerations(for: key, entry: entry) {
                registration.target.clearEmbeddedView()
                return
            }
            if registration.isTriggered {
                startSelection(for: key, entry: entry, triggerSlot: slot)
            } else {
                registration.target.clearEmbeddedView()
            }
        case .failed, .invalidated, .ended:
            registration.target.clearEmbeddedView()
        }
    }

    internal func updateSlotAttributes(
        pageScopeId: String,
        identifier: String,
        slotId: String,
        attributes: [String: String]
    ) {
        let key = PlacementPageKey(pageScopeId: pageScopeId, identifier: identifier)
        guard let entry = entries[key] else { return }
        if var slot = entry.mountedSlots[slotId] {
            slot.attributes = attributes
            entry.mountedSlots[slotId] = slot
        }
        _ = checkAndInvalidateIfStricterPrivacy(key: key, entry: entry, attributes: attributes)
    }

    internal func triggerSlot(
        pageScopeId: String,
        identifier: String,
        slotId: String,
        isTriggered: Bool,
        attributes: [String: String]
    ) {
        let key = PlacementPageKey(pageScopeId: pageScopeId, identifier: identifier)
        guard let entry = entries[key], var slot = entry.mountedSlots[slotId] else { return }
        slot.isTriggered = isTriggered
        slot.attributes = attributes
        entry.mountedSlots[slotId] = slot

        if checkAndInvalidateIfStricterPrivacy(key: key, entry: entry, attributes: attributes) {
            slot.target?.clearEmbeddedView()
            return
        }

        guard isTriggered else { return }

        switch entry.state {
        case .idle:
            startSelection(for: key, entry: entry, triggerSlot: slot)
        case .failed(let failed) where failed.reason == .transient:
            if !validateActiveGenerations(for: key, entry: entry) {
                slot.target?.clearEmbeddedView()
                return
            }
            startSelection(for: key, entry: entry, triggerSlot: slot)
        case .loading:
            if !validateActiveGenerations(for: key, entry: entry) {
                slot.target?.clearEmbeddedView()
            }
        case .ready:
            if !validateActiveGenerations(for: key, entry: entry) {
                slot.target?.clearEmbeddedView()
                return
            }
            bindMountedSlot(slot, in: entry, identifier: identifier)
        case .failed, .invalidated, .ended:
            slot.target?.clearEmbeddedView()
        }
    }

    internal func detachSlot(pageScopeId: String, identifier: String, slotId: String) {
        visibleSlotsByScope[pageScopeId]?.remove(slotId)
        let key = PlacementPageKey(pageScopeId: pageScopeId, identifier: identifier)
        guard let entry = entries[key] else { return }
        let removed = entry.mountedSlots.removeValue(forKey: slotId)
        entry.slotAttachOrder.removeAll { $0 == slotId }

        guard case .ready(var ready) = entry.state, let removed else { return }
        guard let boundLocationKey = ready.sliceOrder.first(where: {
                  ready.slicesByLocation[$0]?.activeOwnerSlotId == slotId
              }),
              var slice = ready.slicesByLocation[boundLocationKey] else {
            return
        }
        slice.activeOwnerSlotId = nil
        slice.ownedByFallback = false
        if let target = removed.target {
            slice.proxy.detachOwner(target)
        }

        if !slice.closed {
            let ownedSlotIds = Set(ready.slicesByLocation.values.compactMap(\.activeOwnerSlotId))
            let exactNextSlotId = entry.slotAttachOrder.first(where: { candidateId in
                guard let candidate = entry.mountedSlots[candidateId] else { return false }
                return candidate.locationKey == boundLocationKey
                    && candidate.isTriggered
                    && !ownedSlotIds.contains(candidateId)
            })
            let fallbackNextSlotId = exactNextSlotId ?? entry.slotAttachOrder.first(where: { candidateId in
                guard let candidate = entry.mountedSlots[candidateId],
                      candidate.isTriggered,
                      !ownedSlotIds.contains(candidateId) else { return false }
                if !candidate.locationKey.isEmpty,
                   ready.slicesByLocation[candidate.locationKey] != nil {
                    return false
                }
                return candidate.locationKey.isEmpty
                    || (!slice.everClaimedByExactLocation && entry.mountedSlots.count == 1)
            })
            if let nextSlotId = fallbackNextSlotId,
               let nextSlot = entry.mountedSlots[nextSlotId],
               let nextTarget = nextSlot.target {
                let isFallback = nextSlot.locationKey != boundLocationKey
                slice.activeOwnerSlotId = nextSlot.slotId
                slice.ownedByFallback = isFallback
                if !isFallback {
                    slice.everClaimedByExactLocation = true
                }
                slice.everAttached = true
                slice.proxy.attachOwner(nextTarget)
            }
        }

        ready.slicesByLocation[boundLocationKey] = slice
        entry.state = .ready(ready)
    }

    internal func registerHostController(
        pageScopeId: String,
        hostController: UIViewController
    ) {
        hostControllersByScope[pageScopeId] = WeakHostBox(hostController)
    }

    internal func setSlotVisibility(pageScopeId: String, slotId: String, isVisible: Bool) {
        if isVisible {
            var visible = visibleSlotsByScope[pageScopeId] ?? []
            visible.insert(slotId)
            visibleSlotsByScope[pageScopeId] = visible
            flushPendingOverlaysIfVisible(for: pageScopeId)
        } else {
            visibleSlotsByScope[pageScopeId]?.remove(slotId)
        }
    }

    internal func endPageIfNoMountedSlots(pageScopeId: String) {
        let hasRemainingMountedSlots = entries.contains { key, entry in
            key.pageScopeId == pageScopeId && !entry.mountedSlots.isEmpty
        }
        guard !hasRemainingMountedSlots else { return }
        endPage(pageScopeId: pageScopeId)
    }

    internal func endPage(pageScopeId: String) {
        cancelPendingOverlayUncoverWatch(for: pageScopeId)
        invalidatedScopes.remove(pageScopeId)
        visibleSlotsByScope.removeValue(forKey: pageScopeId)
        hostControllersByScope.removeValue(forKey: pageScopeId)
        let matchingKeys = entries.keys.filter { $0.pageScopeId == pageScopeId }
        for key in matchingKeys {
            guard let entry = entries.removeValue(forKey: key) else { continue }
            var wasLoading = false
            var loadingHideHandler: ((RoktEvent) -> Void)?
            switch entry.state {
            case .loading(let loading):
                wasLoading = true
                loadingHideHandler = entry.mountedSlots[loading.triggerSlotId]?.onEvent
                    ?? loading.triggerSlotOnEvent
                implementation?.cleanupStoreExecuteState(for: loading.selectionId)
            case .ready(var ready):
                ready.pendingOverlayPayload = nil
                for executeId in ready.activeExecuteIds {
                    implementation?.cleanupStoreExecuteState(for: executeId, deferPlatformEventCleanup: true)
                }
            case .idle, .failed, .invalidated, .ended:
                break
            }
            entry.mountedSlots.removeAll()
            entry.slotAttachOrder.removeAll()
            entry.state = .ended
            if wasLoading {
                let hideEvent = RoktEvent.HideLoadingIndicator()
                loadingHideHandler?(hideEvent)
                implementation?.deliverEventToViewListeners(viewName: key.identifier, roktEvent: hideEvent)
            }
        }
        invalidatedScopes.remove(pageScopeId)
    }

    internal func invalidateAllForSessionOrPrivacyChange() {
        for key in Array(entries.keys) {
            guard let entry = entries[key], shouldInvalidateEntryForCurrentGenerations(entry) else {
                continue
            }
            invalidateEntry(key: key, entry: entry, clearCache: false, cancelWatchIfIdle: false)
        }
        for key in Array(entries.keys) {
            guard invalidatedScopes.contains(key.pageScopeId),
                  let entry = entries[key] else {
                continue
            }
            switch entry.state {
            case .idle:
                entry.state = .invalidated
                for slot in entry.mountedSlots.values {
                    slot.target?.clearEmbeddedView()
                }
            case .loading, .ready, .failed:
                invalidateEntry(key: key, entry: entry, clearCache: false, cancelWatchIfIdle: false)
            case .invalidated, .ended:
                break
            }
        }
        for pageScopeId in Array(pendingOverlayPollTasks.keys) where !hasPendingOverlayInScope(pageScopeId) {
            cancelPendingOverlayUncoverWatch(for: pageScopeId)
        }
    }

    internal func invalidateActiveEntriesForReinitialization() {
        invalidateAllForSessionOrPrivacyChange()
        var targets: [(PlacementPageKey, String)] = []
        for (key, entry) in entries {
            switch entry.state {
            case .loading(let loading):
                targets.append((key, loading.selectionId))
            case .ready(var ready):
                ready.pendingOverlayPayload = nil
                entry.state = .ready(ready)
                targets.append((key, ready.selectionId))
            case .idle, .failed, .invalidated, .ended:
                break
            }
        }
        for (key, selectionId) in targets {
            guard let entry = entries[key], isSelectionActive(selectionId, in: entry) else {
                continue
            }
            if invalidatedScopes.contains(key.pageScopeId) || shouldInvalidateEntryForCurrentGenerations(entry) {
                invalidateAllForSessionOrPrivacyChange()
                continue
            }
            invalidateEntry(
                key: key,
                entry: entry,
                clearCache: false,
                cancelWatchIfIdle: false,
                markScopeInvalidated: false,
                terminal: false
            )
        }
        for pageScopeId in Array(pendingOverlayPollTasks.keys) where !hasPendingOverlayInScope(pageScopeId) {
            cancelPendingOverlayUncoverWatch(for: pageScopeId)
        }
    }

    private func shouldInvalidateEntryForCurrentGenerations(_ entry: PageEntry) -> Bool {
        guard let implementation else { return true }
        switch entry.state {
        case .loading(let loading):
            return loading.sessionGeneration != implementation.sessionGeneration
                || loading.privacyGeneration != implementation.privacyGeneration
                || implementation.isPrivacyControlStricter(than: loading.requestPrivacyControl)
        case .ready(let ready):
            return ready.sessionGeneration != implementation.sessionGeneration
                || ready.privacyGeneration != implementation.privacyGeneration
                || implementation.isPrivacyControlStricter(than: ready.requestPrivacyControl)
        case .failed(let failed):
            return failed.sessionGeneration != implementation.sessionGeneration
                || failed.privacyGeneration != implementation.privacyGeneration
                || implementation.isPrivacyControlStricter(than: failed.requestPrivacyControl)
        case .idle, .invalidated, .ended:
            return false
        }
    }

    internal func reopenNoOffersEntriesForPrivacyRelaxation() {
        for (_, entry) in entries {
            if case .failed(let failed) = entry.state, failed.reason == .noOffers {
                entry.state = .idle
            }
        }
    }

    private func entryForKey(_ key: PlacementPageKey) -> PageEntry {
        if let existing = entries[key] {
            return existing
        }
        let created = PageEntry()
        if invalidatedScopes.contains(key.pageScopeId) {
            created.state = .invalidated
        }
        entries[key] = created
        return created
    }

    private func coveringPresentedController(for pageScopeId: String) -> UIViewController? {
        guard let host = hostControllersByScope[pageScopeId]?.controller else { return nil }
        var current: UIViewController? = host
        while let controller = current {
            if let presented = controller.presentedViewController {
                return presented
            }
            current = controller.parent
        }
        return nil
    }

    private func isScopeVisible(_ pageScopeId: String) -> Bool {
        if coveringPresentedController(for: pageScopeId) != nil {
            return false
        }
        return !(visibleSlotsByScope[pageScopeId]?.isEmpty ?? true)
    }

    private func hasPendingOverlayInScope(_ pageScopeId: String) -> Bool {
        entries.contains { key, entry in
            guard key.pageScopeId == pageScopeId,
                  case .ready(let ready) = entry.state else {
                return false
            }
            return !ready.overlaysLaunched && ready.pendingOverlayPayload != nil
        }
    }

    private func cancelPendingOverlayUncoverWatch(for pageScopeId: String) {
        pendingOverlayPollTokens.removeValue(forKey: pageScopeId)
        pendingOverlayPollTasks.removeValue(forKey: pageScopeId)?.cancel()
    }

    private func schedulePendingOverlayUncoverWatch(for pageScopeId: String) {
        guard pendingOverlayPollTasks[pageScopeId] == nil,
              hasPendingOverlayInScope(pageScopeId),
              coveringPresentedController(for: pageScopeId) != nil else {
            return
        }
        let token = UUID()
        pendingOverlayPollTokens[pageScopeId] = token
        pendingOverlayPollTasks[pageScopeId] = Task { @MainActor [weak self] in
            defer {
                if let self, pendingOverlayPollTokens[pageScopeId] == token {
                    pendingOverlayPollTokens.removeValue(forKey: pageScopeId)
                    pendingOverlayPollTasks.removeValue(forKey: pageScopeId)
                }
            }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled, let self else { return }
                guard hasPendingOverlayInScope(pageScopeId) else { return }
                if coveringPresentedController(for: pageScopeId) == nil {
                    flushPendingOverlaysIfVisible(for: pageScopeId)
                    return
                }
            }
        }
    }

    private func isLoadingSelectionStillValid(
        for key: PlacementPageKey,
        selectionId: String
    ) -> Bool {
        guard !invalidatedScopes.contains(key.pageScopeId),
              let implementation,
              let entry = entries[key],
              case .loading(let loading) = entry.state,
              loading.selectionId == selectionId else {
            return false
        }
        return loading.sessionGeneration == implementation.sessionGeneration
            && loading.privacyGeneration == implementation.privacyGeneration
            && !implementation.isPrivacyControlStricter(than: loading.requestPrivacyControl)
    }

    private func startSelection(
        for key: PlacementPageKey,
        entry: PageEntry,
        triggerSlot: MountedSlot
    ) {
        if invalidatedScopes.contains(key.pageScopeId) {
            entry.state = .invalidated
            triggerSlot.target?.clearEmbeddedView()
            return
        }
        guard let implementation else { return }

        let selectionId = UUID().uuidString
        let startDate = Date()
        let requestConfig = triggerSlot.config
            ?? RoktConfig.Builder().colorMode(implementation.roktConfig.colorMode).build()
        let (requestPrivacyControl, bypassCache) = implementation.latchPrivacyAndCacheBypassForStore()
        let sessionGen = implementation.sessionGeneration
        let privacyGen = implementation.privacyGeneration

        var effectivePrivacy = EffectivePrivacyPosture.resolve(
            attributes: triggerSlot.attributes,
            privacyControl: requestPrivacyControl
        )
        for mounted in entry.mountedSlots.values {
            let slotPrivacy = EffectivePrivacyPosture.resolve(
                attributes: mounted.attributes,
                privacyControl: requestPrivacyControl
            )
            effectivePrivacy = effectivePrivacy.merged(with: slotPrivacy)
        }

        let effectivePrivacyControl = effectivePrivacy.mergedPrivacyControl(base: requestPrivacyControl)
        let effectiveRequestAttributes = effectivePrivacy.mergedAttributes(base: triggerSlot.attributes)
        let cacheAttributes = implementation.effectiveCacheAttributes(
            for: effectiveRequestAttributes,
            privacyControl: effectivePrivacyControl,
            config: requestConfig
        )

        let loadingState = LoadingState(
            selectionId: selectionId,
            startDate: startDate,
            sessionGeneration: sessionGen,
            privacyGeneration: privacyGen,
            requestPrivacyControl: requestPrivacyControl,
            effectivePrivacy: effectivePrivacy,
            requestAttributes: effectiveRequestAttributes,
            requestConfig: requestConfig,
            cacheAttributes: cacheAttributes,
            triggerSlotId: triggerSlot.slotId,
            triggerSlotOnEvent: triggerSlot.onEvent
        )
        entry.lastTriggerSlotId = triggerSlot.slotId
        entry.state = .loading(loadingState)

        let eventHandler = makePageEventHandler(for: key, selectionId: selectionId)
        implementation.registerStoreExecuteState(selectionId, attributes: effectiveRequestAttributes)
        implementation.setEventHandler(eventHandler, for: selectionId)

        let shouldProceed: () -> Bool = { [weak self] in
            guard let self else { return false }
            if Thread.isMainThread {
                return MainActor.assumeIsolated {
                    self.isLoadingSelectionStillValid(for: key, selectionId: selectionId)
                }
            }
            return DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    self.isLoadingSelectionStillValid(for: key, selectionId: selectionId)
                }
            }
        }

        implementation.fetchPlacementPage(
            selectionId: selectionId,
            viewName: key.identifier,
            attributes: effectiveRequestAttributes,
            config: requestConfig,
            placementOptions: triggerSlot.placementOptions,
            requestPrivacyControl: effectivePrivacyControl,
            bypassCache: bypassCache || effectivePrivacy.hasAnyOptOutOrGpc,
            cacheAttributes: cacheAttributes,
            eventHandler: eventHandler,
            shouldProceed: shouldProceed,
            completion: { [weak self] result in
                Task { @MainActor [weak self] in
                    self?.handleFetchCompletion(
                        result,
                        for: key,
                        selectionId: selectionId
                    )
                }
            }
        )
    }

    private func handleFetchCompletion(
        _ result: PlacementPageFetchResult,
        for key: PlacementPageKey,
        selectionId: String
    ) {
        guard let implementation,
              let entry = entries[key],
              case .loading(let loading) = entry.state,
              loading.selectionId == selectionId else {
            return
        }

        guard !invalidatedScopes.contains(key.pageScopeId),
              loading.sessionGeneration == implementation.sessionGeneration,
              loading.privacyGeneration == implementation.privacyGeneration,
              !implementation.isPrivacyControlStricter(than: loading.requestPrivacyControl) else {
            invalidateEntry(key: key, entry: entry, clearCache: false)
            return
        }

        let eventHandler = makePageEventHandler(for: key, selectionId: selectionId)

        switch result {
        case .failure(let reason, let emitFailureEvent):
            // Dispatch terminal events while state is still .loading so the triggering slot's
            // onEvent receives HideLoadingIndicator and PlacementFailure before transitioning.
            eventHandler(RoktEvent.HideLoadingIndicator())
            if emitFailureEvent {
                eventHandler(RoktEvent.PlacementFailure(identifier: nil))
            }
            if isSelectionActive(selectionId, in: entry) {
                entry.state = .failed(FailedState(
                    reason: reason,
                    sessionGeneration: loading.sessionGeneration,
                    privacyGeneration: loading.privacyGeneration,
                    requestPrivacyControl: loading.requestPrivacyControl
                ))
            }
            implementation.cleanupStoreExecuteState(for: selectionId)
        case .success(let rawJson, let existingCacheGeneration, let isCacheHit):
            guard let inspection = PlacementResponseInspector.inspect(rawJson) else {
                eventHandler(RoktEvent.HideLoadingIndicator())
                eventHandler(RoktEvent.PlacementFailure(identifier: nil))
                if isSelectionActive(selectionId, in: entry) {
                    entry.state = .failed(FailedState(
                        reason: .transient,
                        sessionGeneration: loading.sessionGeneration,
                        privacyGeneration: loading.privacyGeneration,
                        requestPrivacyControl: loading.requestPrivacyControl
                    ))
                }
                implementation.cleanupStoreExecuteState(for: selectionId)
                return
            }
            guard !inspection.embeddedPlugins.isEmpty || !inspection.overlayPlugins.isEmpty else {
                eventHandler(RoktEvent.HideLoadingIndicator())
                eventHandler(RoktEvent.PlacementFailure(identifier: nil))
                if isSelectionActive(selectionId, in: entry) {
                    entry.state = .failed(FailedState(
                        reason: .noOffers,
                        sessionGeneration: loading.sessionGeneration,
                        privacyGeneration: loading.privacyGeneration,
                        requestPrivacyControl: loading.requestPrivacyControl
                    ))
                }
                implementation.cleanupStoreExecuteState(for: selectionId)
                return
            }

            let shouldWriteCache = !isCacheHit
                && !loading.effectivePrivacy.hasAnyOptOutOrGpc
                && implementation.isCacheEnabledAndConfigured(config: loading.requestConfig)
                && implementation.privacyControlMatches(loading.requestPrivacyControl)
            let cacheGeneration = shouldWriteCache ? UUID().uuidString : existingCacheGeneration

            var slicesByLocation: [String: LocationSlice] = [:]
            var sliceOrder: [String] = []
            var pluginIdToLocationKey: [String: String] = [:]
            var proxiesByExactSelector: [String: LayoutLoader] = [:]
            var unattachedPlugins: [String] = []

            for descriptor in inspection.embeddedPlugins {
                // Keep empty string selectors eligible for RoktLayout(location: ""), while nil
                // selectors remain in unattachedPlugins.
                guard let exactSelector = descriptor.targetElementSelector else {
                    unattachedPlugins.append(descriptor.pluginId)
                    continue
                }
                let locationKey = Self.normalizeLocation(exactSelector)
                if slicesByLocation[locationKey] != nil {
                    unattachedPlugins.append(descriptor.pluginId)
                    continue
                }
                let proxy = SlotLoaderProxy(
                    locationKey: locationKey,
                    exactSelector: exactSelector,
                    pluginId: descriptor.pluginId,
                    onClosedByUX: { [weak self] in
                        Task { @MainActor [weak self] in
                            self?.markSliceClosedByUX(
                                for: key,
                                selectionId: selectionId,
                                locationKey: locationKey
                            )
                        }
                    }
                )
                slicesByLocation[locationKey] = LocationSlice(
                    locationKey: locationKey,
                    exactSelector: exactSelector,
                    pluginId: descriptor.pluginId,
                    proxy: proxy
                )
                sliceOrder.append(locationKey)
                if !descriptor.pluginId.isEmpty {
                    pluginIdToLocationKey[descriptor.pluginId] = locationKey
                }
                proxiesByExactSelector[exactSelector] = proxy
            }

            let hasOverlays = !inspection.overlayPlugins.isEmpty
            let hasEmbedded = !inspection.embeddedPlugins.isEmpty

            var parsedEmbeddedPayload: LayoutPageExecutePayload?
            if hasEmbedded {
                let embeddedJson: String?
                if hasOverlays {
                    let embeddedIndices = Set(inspection.embeddedPlugins.map(\.index))
                    embeddedJson = PlacementResponseInspector.filteredResponseJson(
                        from: rawJson,
                        keepingIndices: embeddedIndices
                    )
                } else {
                    embeddedJson = rawJson
                }
                if let embeddedJson {
                    parsedEmbeddedPayload = implementation.processLayoutPageExecutePayload(
                        embeddedJson,
                        selectionId: selectionId,
                        viewName: key.identifier,
                        attributes: loading.cacheAttributes,
                        cacheGeneration: cacheGeneration,
                        config: loading.requestConfig,
                        privacyControl: loading.requestPrivacyControl
                    )
                }
            }

            if parsedEmbeddedPayload == nil {
                slicesByLocation.removeAll()
                sliceOrder.removeAll()
                pluginIdToLocationKey.removeAll()
                proxiesByExactSelector.removeAll()
            }

            var pendingOverlayPayload: PendingOverlayPayload?
            if hasOverlays {
                let overlayJson: String?
                if hasEmbedded {
                    let overlayIndices = Set(inspection.overlayPlugins.map(\.index))
                    overlayJson = PlacementResponseInspector.filteredResponseJson(
                        from: rawJson,
                        keepingIndices: overlayIndices
                    )
                } else {
                    overlayJson = rawJson
                }
                if let overlayJson {
                    let parsedOverlay: LayoutPageExecutePayload? = if parsedEmbeddedPayload != nil {
                        implementation.parseLayoutPageExecutePayload(
                            overlayJson,
                            selectionId: selectionId,
                            viewName: key.identifier,
                            attributes: loading.cacheAttributes,
                            cacheGeneration: cacheGeneration,
                            config: loading.requestConfig,
                            privacyControl: loading.requestPrivacyControl,
                            applyPageSideEffects: false
                        )
                    } else {
                        implementation.processLayoutPageExecutePayload(
                            overlayJson,
                            selectionId: selectionId,
                            viewName: key.identifier,
                            attributes: loading.cacheAttributes,
                            cacheGeneration: cacheGeneration,
                            config: loading.requestConfig,
                            privacyControl: loading.requestPrivacyControl
                        )
                    }
                    if let parsedOverlay {
                        let overlayIdentifiers: [String?] = inspection.overlayPlugins.map { descriptor in
                            if !descriptor.pluginId.isEmpty {
                                return descriptor.pluginId
                            }
                            if let selector = descriptor.targetElementSelector, !selector.isEmpty {
                                return selector
                            }
                            return nil
                        }
                        pendingOverlayPayload = PendingOverlayPayload(
                            layoutPage: parsedOverlay,
                            selectionId: selectionId,
                            renderExecuteId: parsedEmbeddedPayload != nil ? UUID().uuidString : selectionId,
                            overlayIdentifiers: overlayIdentifiers,
                            startDate: loading.startDate,
                            requestAttributes: loading.requestAttributes,
                            requestConfig: loading.requestConfig
                        )
                    }
                }
            }

            guard parsedEmbeddedPayload != nil || pendingOverlayPayload != nil else {
                eventHandler(RoktEvent.HideLoadingIndicator())
                eventHandler(RoktEvent.PlacementFailure(identifier: nil))
                if isSelectionActive(selectionId, in: entry) {
                    entry.state = .failed(FailedState(
                        reason: .transient,
                        sessionGeneration: loading.sessionGeneration,
                        privacyGeneration: loading.privacyGeneration,
                        requestPrivacyControl: loading.requestPrivacyControl
                    ))
                }
                implementation.cleanupStoreExecuteState(for: selectionId)
                return
            }

            if shouldWriteCache, let cacheGeneration {
                ExperienceCacheManager.cacheExperienceResponse(
                    viewName: key.identifier,
                    attributes: loading.cacheAttributes,
                    experienceResponse: rawJson,
                    generation: cacheGeneration
                )
            }

            let readyState = ReadyState(
                selectionId: selectionId,
                startDate: loading.startDate,
                sessionGeneration: loading.sessionGeneration,
                privacyGeneration: loading.privacyGeneration,
                requestPrivacyControl: loading.requestPrivacyControl,
                effectivePrivacy: loading.effectivePrivacy,
                requestAttributes: loading.requestAttributes,
                requestConfig: loading.requestConfig,
                slicesByLocation: slicesByLocation,
                sliceOrder: sliceOrder,
                pluginIdToLocationKey: pluginIdToLocationKey,
                unattachedPlugins: unattachedPlugins,
                activeExecuteIds: [selectionId],
                overlaysLaunched: false,
                pendingOverlayPayload: pendingOverlayPayload,
                triggerSlotId: loading.triggerSlotId,
                triggerSlotOnEvent: loading.triggerSlotOnEvent
            )
            entry.state = .ready(readyState)

            eventHandler(RoktEvent.HideLoadingIndicator())

            // Recheck validity in case the synchronous HideLoadingIndicator callback invalidated
            // this entry (e.g. via clearSession or opt-out).
            guard isSelectionActive(selectionId, in: entry),
                  validateActiveGenerations(for: key, entry: entry) else {
                return
            }

            let exactSlots = entry.slotAttachOrder.compactMap { slotId -> MountedSlot? in
                guard let mountedSlot = entry.mountedSlots[slotId],
                      slicesByLocation[mountedSlot.locationKey] != nil else { return nil }
                return mountedSlot
            }
            let fallbackSlots = entry.slotAttachOrder.compactMap { slotId -> MountedSlot? in
                guard let mountedSlot = entry.mountedSlots[slotId],
                      slicesByLocation[mountedSlot.locationKey] == nil else { return nil }
                return mountedSlot
            }
            for mountedSlot in exactSlots + fallbackSlots {
                bindMountedSlot(mountedSlot, in: entry, identifier: key.identifier)
            }

            if let parsedEmbeddedPayload {
                implementation.renderPlacementPage(
                    layoutPage: parsedEmbeddedPayload,
                    startDate: loading.startDate,
                    executeId: selectionId,
                    attributes: loading.requestAttributes,
                    config: loading.requestConfig,
                    layoutLoaders: proxiesByExactSelector,
                    eventHandler: eventHandler
                )
            }

            if pendingOverlayPayload != nil {
                flushPendingOverlaysIfVisible(for: key.pageScopeId)
                if hasPendingOverlayInScope(key.pageScopeId) {
                    schedulePendingOverlayUncoverWatch(for: key.pageScopeId)
                }
            }
        }
    }

    private func flushPendingOverlaysIfVisible(for pageScopeId: String) {
        if invalidatedScopes.contains(pageScopeId) {
            cancelPendingOverlayUncoverWatch(for: pageScopeId)
            return
        }
        guard let implementation else { return }
        let matchingKeys = entries.keys.filter { $0.pageScopeId == pageScopeId }
        for key in matchingKeys {
            guard isScopeVisible(pageScopeId) else { break }
            guard let entry = entries[key],
                  case .ready(var ready) = entry.state,
                  !ready.overlaysLaunched,
                  let pending = ready.pendingOverlayPayload else {
                continue
            }
            guard ready.sessionGeneration == implementation.sessionGeneration,
                  ready.privacyGeneration == implementation.privacyGeneration,
                  !implementation.isPrivacyControlStricter(than: ready.requestPrivacyControl) else {
                invalidateEntry(key: key, entry: entry, clearCache: false)
                continue
            }

            ready.overlaysLaunched = true
            ready.pendingOverlayPayload = nil
            ready.activeExecuteIds.remove(pending.renderExecuteId)
            entry.state = .ready(ready)

            launchedOverlaysByExecuteId[pending.renderExecuteId] = LaunchedOverlayExecution(
                triggerSlotId: ready.triggerSlotId,
                remainingIdentifiers: pending.overlayIdentifiers
            )

            let eventHandler = makeOverlayEventHandler(
                for: key,
                selectionId: pending.selectionId,
                renderExecuteId: pending.renderExecuteId
            )
            implementation.renderPlacementPage(
                layoutPage: pending.layoutPage,
                startDate: pending.startDate,
                executeId: pending.renderExecuteId,
                attributes: pending.requestAttributes,
                config: pending.requestConfig,
                layoutLoaders: nil,
                eventHandler: eventHandler
            )
            onOverlayLaunchedForTesting?(key, pending.renderExecuteId)
        }
        if !hasPendingOverlayInScope(pageScopeId) {
            cancelPendingOverlayUncoverWatch(for: pageScopeId)
        } else if coveringPresentedController(for: pageScopeId) != nil {
            schedulePendingOverlayUncoverWatch(for: pageScopeId)
        }
    }

    private func bindMountedSlot(
        _ slot: MountedSlot,
        in entry: PageEntry,
        identifier: String
    ) {
        guard slot.isTriggered,
              case .ready(var ready) = entry.state,
              let target = slot.target else {
            return
        }
        let resolvedLocationKey: String?
        let isFallbackBinding: Bool
        if let alreadyOwnedKey = ready.sliceOrder.first(where: {
            ready.slicesByLocation[$0]?.activeOwnerSlotId == slot.slotId
        }) {
            resolvedLocationKey = alreadyOwnedKey
            isFallbackBinding = ready.slicesByLocation[alreadyOwnedKey]?.ownedByFallback ?? false
        } else if ready.slicesByLocation[slot.locationKey] != nil {
            resolvedLocationKey = slot.locationKey
            isFallbackBinding = false
        } else if slot.locationKey.isEmpty || entry.mountedSlots.count == 1 {
            let exactClaimedKeys = Set(
                entry.mountedSlots.values
                    .filter { $0.slotId != slot.slotId && $0.isTriggered && !$0.locationKey.isEmpty }
                    .map(\.locationKey)
            )
            resolvedLocationKey = ready.sliceOrder.first(where: { candidateKey in
                guard let candidate = ready.slicesByLocation[candidateKey] else { return false }
                return !candidate.closed
                    && (slot.locationKey.isEmpty || !candidate.everClaimedByExactLocation)
                    && candidate.activeOwnerSlotId == nil
                    && !exactClaimedKeys.contains(candidateKey)
            })
            isFallbackBinding = resolvedLocationKey != nil
        } else {
            resolvedLocationKey = nil
            isFallbackBinding = false
        }

        guard let resolvedLocationKey,
              var slice = ready.slicesByLocation[resolvedLocationKey] else {
            target.clearEmbeddedView()
            return
        }
        if slice.closed {
            target.clearEmbeddedView()
            return
        }
        var displacedFallbackSlot: MountedSlot?
        if let ownerId = slice.activeOwnerSlotId, ownerId != slot.slotId {
            if !isFallbackBinding, slice.ownedByFallback {
                if let displaced = entry.mountedSlots[ownerId] {
                    if let displacedTarget = displaced.target {
                        slice.proxy.detachOwner(displacedTarget)
                        displacedTarget.clearEmbeddedView()
                    }
                    displacedFallbackSlot = displaced
                }
            } else {
                RoktLogger.shared.warning(
                    "Duplicate mounted RoktLayout for location '\(slot.location)' on page '\(identifier)'; "
                        + "keeping additional slot collapsed."
                )
                target.clearEmbeddedView()
                return
            }
        }
        let selectionId = ready.selectionId
        slice.activeOwnerSlotId = slot.slotId
        slice.ownedByFallback = isFallbackBinding
        if !isFallbackBinding {
            slice.everClaimedByExactLocation = true
        }
        slice.everAttached = true
        let pendingEvents = slice.pendingEvents
        slice.pendingEvents.removeAll()
        ready.slicesByLocation[resolvedLocationKey] = slice
        entry.state = .ready(ready)
        slice.proxy.attachOwner(target)

        for event in pendingEvents {
            guard isSelectionActive(selectionId, in: entry) else { break }
            slot.onEvent?(event)
        }

        if let displacedFallbackSlot {
            bindMountedSlot(displacedFallbackSlot, in: entry, identifier: identifier)
        }
    }

    private func markSliceClosedByUX(
        for key: PlacementPageKey,
        selectionId: String,
        locationKey: String
    ) {
        guard let entry = entries[key],
              case .ready(var ready) = entry.state,
              ready.selectionId == selectionId,
              var slice = ready.slicesByLocation[locationKey] else {
            return
        }
        slice.closed = true
        slice.intentionallyHidden = true
        slice.pendingEvents.removeAll()
        ready.slicesByLocation[locationKey] = slice
        entry.state = .ready(ready)
    }

    private func validateActiveGenerations(for key: PlacementPageKey, entry: PageEntry) -> Bool {
        guard let implementation else { return false }
        if invalidatedScopes.contains(key.pageScopeId) {
            invalidateEntry(key: key, entry: entry, clearCache: false)
            return false
        }
        switch entry.state {
        case .loading(let loading):
            let valid = loading.sessionGeneration == implementation.sessionGeneration
                && loading.privacyGeneration == implementation.privacyGeneration
                && !implementation.isPrivacyControlStricter(than: loading.requestPrivacyControl)
            if !valid {
                invalidateEntry(key: key, entry: entry, clearCache: false)
            }
            return valid
        case .ready(let ready):
            let valid = ready.sessionGeneration == implementation.sessionGeneration
                && ready.privacyGeneration == implementation.privacyGeneration
                && !implementation.isPrivacyControlStricter(than: ready.requestPrivacyControl)
            if !valid {
                invalidateEntry(key: key, entry: entry, clearCache: false)
            }
            return valid
        case .failed(let failed):
            let valid = failed.sessionGeneration == implementation.sessionGeneration
                && failed.privacyGeneration == implementation.privacyGeneration
                && !implementation.isPrivacyControlStricter(than: failed.requestPrivacyControl)
            if !valid {
                invalidateEntry(key: key, entry: entry, clearCache: false)
            }
            return valid
        case .idle:
            return true
        case .invalidated, .ended:
            return false
        }
    }

    @discardableResult
    private func checkAndInvalidateIfStricterPrivacy(
        key: PlacementPageKey,
        entry: PageEntry,
        attributes: [String: String]
    ) -> Bool {
        guard let implementation else { return false }
        let slotPrivacy = EffectivePrivacyPosture.resolve(
            attributes: attributes,
            privacyControl: implementation.privacyControl
        )
        switch entry.state {
        case .loading(let loading):
            if loading.effectivePrivacy.isStricter(slotPrivacy) {
                let markScope = implementation.isPrivacyControlStricter(than: loading.requestPrivacyControl)
                invalidateEntry(key: key, entry: entry, clearCache: true, markScopeInvalidated: markScope)
                return true
            }
        case .ready(let ready):
            if ready.effectivePrivacy.isStricter(slotPrivacy) {
                let markScope = implementation.isPrivacyControlStricter(than: ready.requestPrivacyControl)
                invalidateEntry(key: key, entry: entry, clearCache: true, markScopeInvalidated: markScope)
                return true
            }
        case .idle, .failed, .invalidated, .ended:
            break
        }
        return false
    }

    private func invalidateEntry(
        key: PlacementPageKey,
        entry: PageEntry,
        clearCache: Bool,
        cancelWatchIfIdle: Bool = true,
        markScopeInvalidated: Bool = true,
        terminal: Bool = true
    ) {
        if clearCache {
            if let implementation {
                implementation.clearExperienceCache()
            } else {
                ExperienceCacheManager.clearCache()
            }
        }
        switch entry.state {
        case .loading(let loading):
            // Commit the state transition before invoking partner callbacks so a reentrant
            // clearSession() or setPrivacyControl() inside HideLoadingIndicator cannot recurse.
            let mountedTriggerOnEvent = entry.mountedSlots[loading.triggerSlotId]?.onEvent
                ?? loading.triggerSlotOnEvent
            if markScopeInvalidated {
                invalidatedScopes.insert(key.pageScopeId)
            }
            entry.state = terminal ? .invalidated : .idle
            implementation?.cleanupStoreExecuteState(for: loading.selectionId)
            for slot in entry.mountedSlots.values {
                slot.target?.clearEmbeddedView()
            }
            let hideEvent = RoktEvent.HideLoadingIndicator()
            mountedTriggerOnEvent?(hideEvent)
            implementation?.deliverEventToViewListeners(viewName: key.identifier, roktEvent: hideEvent)
        case .ready(var ready):
            if markScopeInvalidated {
                invalidatedScopes.insert(key.pageScopeId)
            }
            ready.pendingOverlayPayload = nil
            let selectionId = ready.selectionId
            let executeIds = ready.activeExecuteIds
            entry.state = .ready(ready)
            let eventHandler = makePageEventHandler(for: key, selectionId: selectionId)
            // Keep slices in ready state while collapsing so event routing finds locationKey -> slot.
            for (locationKey, var slice) in ready.slicesByLocation {
                let collapsedRendered = slice.proxy.closeFromStore()
                slice.closed = true
                slice.intentionallyHidden = true
                slice.pendingEvents.removeAll()
                ready.slicesByLocation[locationKey] = slice
                if collapsedRendered {
                    let closeIdentifier = slice.pluginId.isEmpty ? slice.exactSelector : slice.pluginId
                    eventHandler(RoktEvent.PlacementClosed(identifier: closeIdentifier))
                }
            }
            if terminal {
                switch entry.state {
                case .ended:
                    break
                default:
                    entry.state = .invalidated
                }
            } else if isSelectionActive(selectionId, in: entry) {
                if invalidatedScopes.contains(key.pageScopeId) || shouldInvalidateEntryForCurrentGenerations(entry) {
                    invalidatedScopes.insert(key.pageScopeId)
                    entry.state = .invalidated
                } else {
                    entry.state = .idle
                }
            }
            for slot in entry.mountedSlots.values {
                slot.target?.clearEmbeddedView()
            }
            for executeId in executeIds {
                implementation?.cleanupStoreExecuteState(for: executeId)
            }
        case .failed:
            if markScopeInvalidated {
                invalidatedScopes.insert(key.pageScopeId)
            }
            entry.state = terminal ? .invalidated : .idle
            for slot in entry.mountedSlots.values {
                slot.target?.clearEmbeddedView()
            }
        case .idle, .invalidated, .ended:
            break
        }
        if cancelWatchIfIdle, !hasPendingOverlayInScope(key.pageScopeId) {
            cancelPendingOverlayUncoverWatch(for: key.pageScopeId)
        }
    }

    private func makePageEventHandler(
        for key: PlacementPageKey,
        selectionId: String
    ) -> (RoktEvent) -> Void {
        return { [weak self, weak implementation] event in
            let deliver = {
                guard let self,
                      let entry = self.entries[key],
                      self.isSelectionActive(selectionId, in: entry) else {
                    if Self.isLatePurchaseEvent(event) {
                        self?.deliverLatePurchaseEvent(event, key: key, selectionId: selectionId)
                    }
                    return
                }
                self.deliverEventToMountedSlots(event, in: entry, selectionId: selectionId)
                if event is RoktEvent.PlacementReady {
                    guard self.entries[key] === entry,
                          self.isSelectionActive(selectionId, in: entry) else {
                        return
                    }
                }
                implementation?.deliverEventToViewListeners(viewName: key.identifier, roktEvent: event)
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    deliver()
                }
            } else {
                Task { @MainActor in
                    deliver()
                }
            }
        }
    }

    private func makeOverlayEventHandler(
        for key: PlacementPageKey,
        selectionId: String,
        renderExecuteId: String
    ) -> (RoktEvent) -> Void {
        return { [weak self, weak implementation] event in
            let deliver = {
                guard let self,
                      var overlay = self.launchedOverlaysByExecuteId[renderExecuteId] else {
                    if Self.isLatePurchaseEvent(event) {
                        self?.deliverLatePurchaseEvent(event, key: key, selectionId: selectionId)
                    }
                    return
                }
                var shouldCleanup = false
                if let terminalIdentifier = self.terminalOverlayIdentifier(for: event) {
                    if let idx = overlay.remainingIdentifiers.firstIndex(of: terminalIdentifier) {
                        overlay.remainingIdentifiers.remove(at: idx)
                    } else if event is RoktEvent.PlacementFailure, terminalIdentifier == nil {
                        overlay.remainingIdentifiers.removeAll()
                    } else if !overlay.remainingIdentifiers.isEmpty {
                        return
                    }
                    shouldCleanup = overlay.remainingIdentifiers.isEmpty
                    if shouldCleanup {
                        self.launchedOverlaysByExecuteId.removeValue(forKey: renderExecuteId)
                    } else {
                        self.launchedOverlaysByExecuteId[renderExecuteId] = overlay
                    }
                }

                if let entry = self.entries[key],
                   let triggerSlot = entry.mountedSlots[overlay.triggerSlotId] {
                    triggerSlot.onEvent?(event)
                }
                if event is RoktEvent.PlacementReady {
                    guard let entry = self.entries[key],
                          self.isSelectionActive(selectionId, in: entry) else {
                        return
                    }
                }
                implementation?.deliverEventToViewListeners(viewName: key.identifier, roktEvent: event)
                if shouldCleanup {
                    implementation?.cleanupStoreExecuteState(for: renderExecuteId, deferPlatformEventCleanup: true)
                }
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    deliver()
                }
            } else {
                Task { @MainActor in
                    deliver()
                }
            }
        }
    }

    /// Sends a late purchase event to the page's mounted slots as live events are routed, and to Rokt.events listeners.
    private func deliverLatePurchaseEvent(_ event: RoktEvent, key: PlacementPageKey, selectionId: String) {
        if let entry = entries[key] {
            deliverEventToMountedSlots(event, in: entry, selectionId: selectionId)
        }
        implementation?.deliverEventToViewListeners(viewName: key.identifier, roktEvent: event)
    }

    /// A purchase can finish after its placement closed or its page ended, so its outcome, and the hide for the
    /// loading indicator a forward payment showed, skip the liveness checks.
    private static func isLatePurchaseEvent(_ event: RoktEvent) -> Bool {
        event is RoktEvent.CartItemInstantPurchase || event is RoktEvent.CartItemInstantPurchaseFailure
            || event is RoktEvent.InstantPurchaseDismissal || event is RoktEvent.HideLoadingIndicator
    }

    private func terminalOverlayIdentifier(for event: RoktEvent) -> String?? {
        if let e = event as? RoktEvent.PlacementClosed {
            return .some(e.identifier)
        }
        if let e = event as? RoktEvent.PlacementCompleted {
            return .some(e.identifier)
        }
        if let e = event as? RoktEvent.PlacementFailure {
            return .some(e.identifier)
        }
        return .none
    }

    private func isSelectionActive(_ selectionId: String, in entry: PageEntry) -> Bool {
        switch entry.state {
        case .loading(let loading):
            return loading.selectionId == selectionId
        case .ready(let ready):
            return ready.selectionId == selectionId
        case .idle, .failed, .invalidated, .ended:
            return false
        }
    }

    private func placementIdentifier(for event: RoktEvent) -> String? {
        if let e = event as? RoktEvent.PlacementReady { return e.identifier }
        if let e = event as? RoktEvent.PlacementInteractive { return e.identifier }
        if let e = event as? RoktEvent.PlacementCompleted { return e.identifier }
        if let e = event as? RoktEvent.PlacementClosed { return e.identifier }
        if let e = event as? RoktEvent.PlacementFailure { return e.identifier }
        if let e = event as? RoktEvent.OfferEngagement { return e.identifier }
        if let e = event as? RoktEvent.PositiveEngagement { return e.identifier }
        if let e = event as? RoktEvent.FirstPositiveEngagement { return e.identifier }
        if let e = event as? RoktEvent.OpenUrl { return e.identifier }
        if let e = event as? RoktEvent.CartItemInstantPurchase { return e.identifier }
        if let e = event as? RoktEvent.CartItemInstantPurchaseInitiated { return e.identifier }
        if let e = event as? RoktEvent.CartItemInstantPurchaseFailure { return e.identifier }
        if let e = event as? RoktEvent.CartItemDevicePay { return e.identifier }
        return nil
    }

    private func deliverEventToMountedSlots(
        _ event: RoktEvent,
        in entry: PageEntry,
        selectionId: String
    ) {
        if let sizeEvent = event as? RoktEvent.EmbeddedSizeChanged {
            let locationKey = Self.normalizeLocation(sizeEvent.identifier)
            if case .ready(var ready) = entry.state,
               ready.selectionId == selectionId {
                if let ownerId = ready.slicesByLocation[locationKey]?.activeOwnerSlotId,
                   let owner = entry.mountedSlots[ownerId] {
                    owner.onEvent?(event)
                    return
                }
                if let matching = entry.mountedSlots.values.first(where: {
                    $0.locationKey == locationKey && $0.isTriggered
                }) {
                    matching.onEvent?(event)
                    return
                }
                if var slice = ready.slicesByLocation[locationKey],
                   !slice.closed, !slice.everAttached {
                    slice.pendingEvents.append(event)
                    ready.slicesByLocation[locationKey] = slice
                    entry.state = .ready(ready)
                }
                return
            }
            if let matching = entry.mountedSlots.values.first(where: {
                $0.locationKey == locationKey && $0.isTriggered
            }) {
                matching.onEvent?(event)
            }
            return
        }

        if let placementId = placementIdentifier(for: event),
           !placementId.isEmpty,
           case .ready(var ready) = entry.state,
           ready.selectionId == selectionId {
            let locationKey = ready.pluginIdToLocationKey[placementId]
                ?? Self.normalizeLocation(placementId)
            if let ownerId = ready.slicesByLocation[locationKey]?.activeOwnerSlotId,
               let owner = entry.mountedSlots[ownerId] {
                owner.onEvent?(event)
                return
            }
            if let matching = entry.mountedSlots.values.first(where: {
                $0.locationKey == locationKey && $0.isTriggered
            }) {
                matching.onEvent?(event)
                return
            }
            if var slice = ready.slicesByLocation[locationKey] {
                if !slice.closed, !slice.everAttached {
                    slice.pendingEvents.append(event)
                    ready.slicesByLocation[locationKey] = slice
                    entry.state = .ready(ready)
                }
                return
            }
        }

        let triggerSlotId: String? = switch entry.state {
        case .loading(let loading) where loading.selectionId == selectionId:
            loading.triggerSlotId
        case .ready(let ready) where ready.selectionId == selectionId:
            ready.triggerSlotId
        default:
            entry.lastTriggerSlotId
        }
        if let triggerSlotId, let triggerSlot = entry.mountedSlots[triggerSlotId] {
            triggerSlot.onEvent?(event)
        } else if case .loading(let loading) = entry.state,
                  loading.selectionId == selectionId {
            loading.triggerSlotOnEvent?(event)
        } else if case .ready(let ready) = entry.state,
                  ready.selectionId == selectionId {
            ready.triggerSlotOnEvent?(event)
        }
    }
}

internal enum PlacementPageFetchResult {
    case success(rawJson: String, cacheGeneration: String?, isCacheHit: Bool)
    case failure(PlacementPageStore.FailureReason, emitFailureEvent: Bool)
}
