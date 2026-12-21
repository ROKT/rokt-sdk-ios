import Combine
import Foundation
import SwiftUI
import UIKit
internal import RoktUXHelper

internal protocol DeferredLayoutPresentationObserving: AnyObject {
    func canAcceptPresentation() -> Bool
    func markPresentationStarted()
}

class RoktLayoutViewModel: ObservableObject {

    enum State {
        case ready(AnyView)
        case empty
    }

    typealias AttributePreparer = (@escaping ([String: String]?) -> Void) -> Void

    private let identifier: String
    internal let location: String
    internal let usesPlacementStore: Bool
    private let slotId = UUID().uuidString
    private let config: RoktConfig?
    private let placementOptions: RoktPlacementOptions?
    private var onRoktEvent: ((RoktEvent) -> Void)?
    private let usesDeferredPreparation: Bool
    private var currentAttributes: [String: String]
    private var pageScopeId: String?
    private var isAnchorVisible = false
    private var isAttachedToStore = false
    private var preparedAttributes: [String: String]?
    private var isTriggeredProvider: (() -> Bool)?
    private var isMounted = false
    private var isPreparing = false
    private var executedForCurrentTrigger = false
    private var hasPendingBusyRetry = false
    private var preparationGeneration: UInt64 = 0
    private var deferredSessionGeneration: UInt64?
    private var deferredPrivacyGeneration: UInt64?
    private var acceptedSelectionSessionGeneration: UInt64?
    private var acceptedSelectionPrivacyGeneration: UInt64?
    private var invalidatedBySessionOrPrivacy = false
    private var lastInvalidationToken: AnyHashable?
    private var inFlightLoader: ScopedLayoutLoader?
    private var displayedLoader: ScopedLayoutLoader?
    private var onSizeChanged: ((CGFloat) -> Void)?
    @Published var state: State = .empty

    init(
        identifier: String,
        location: String,
        attributes: [String: String],
        config: RoktConfig?,
        placementOptions: RoktPlacementOptions?,
        onRoktEvent: ((RoktEvent) -> Void)?,
        usesPlacementStore: Bool = false
    ) {
        self.identifier = identifier
        self.location = location
        self.usesPlacementStore = usesPlacementStore
        usesDeferredPreparation = false
        currentAttributes = attributes
        preparedAttributes = attributes
        self.config = config
        self.placementOptions = placementOptions
        self.onRoktEvent = onRoktEvent
    }

    init(
        identifier: String,
        location: String,
        config: RoktConfig?,
        placementOptions: RoktPlacementOptions?,
        onRoktEvent: ((RoktEvent) -> Void)?
    ) {
        self.identifier = identifier
        self.location = location
        usesPlacementStore = false
        usesDeferredPreparation = true
        currentAttributes = [:]
        preparedAttributes = nil
        self.config = config
        self.placementOptions = placementOptions
        self.onRoktEvent = onRoktEvent
    }

    /// Inputs from the most recent `RoktLayout` body evaluation.
    ///
    /// SwiftUI runs `onAppear` and `onChange` actions with the view values captured when the
    /// modifier was created, which can be the previous render. Handlers read these instead so a
    /// rebuilt parent's preparer, binding, token and event callback are the ones used.
    struct RenderInputs {
        let isTriggered: () -> Bool
        let prepareAttributes: AttributePreparer?
        let invalidationToken: AnyHashable?
    }

    private(set) var renderInputs: RenderInputs?

    func updateRenderInputs(
        isTriggered: @escaping () -> Bool,
        prepareAttributes: AttributePreparer?,
        invalidationToken: AnyHashable?,
        onEvent: ((RoktEvent) -> Void)?,
        attributes: [String: String]? = nil
    ) {
        renderInputs = RenderInputs(
            isTriggered: isTriggered,
            prepareAttributes: prepareAttributes,
            invalidationToken: invalidationToken
        )
        if usesPlacementStore, let attributes {
            currentAttributes = attributes
        }
        updateEventHandler(onEvent)
    }

    func updateEventHandler(_ onEvent: ((RoktEvent) -> Void)?) {
        onRoktEvent = onEvent
    }

    func handlePageScopeResolved(_ scopeId: String, isTriggered: Bool) {
        guard usesPlacementStore else { return }
        let currentIdentifier = identifier
        let currentSlotId = slotId
        if let previousScopeId = pageScopeId, previousScopeId != scopeId {
            let wasAttached = isAttachedToStore
            isAttachedToStore = false
            runOnMainActor {
                let store = Rokt.shared.roktImplementation.placementPageStore
                if wasAttached {
                    store.detachSlot(
                        pageScopeId: previousScopeId,
                        identifier: currentIdentifier,
                        slotId: currentSlotId
                    )
                }
                store.endPageIfNoMountedSlots(pageScopeId: previousScopeId)
            }
        }
        pageScopeId = scopeId
        if isMounted {
            attachToStoreIfReady(isTriggered: isTriggered)
        } else if isAnchorVisible {
            runOnMainActor {
                Rokt.shared.roktImplementation.placementPageStore.setSlotVisibility(
                    pageScopeId: scopeId,
                    slotId: currentSlotId,
                    isVisible: true
                )
            }
        }
    }

    func handleHostControllerResolved(_ scopeId: String, hostController: UIViewController?) {
        guard usesPlacementStore, let hostController else { return }
        runOnMainActor {
            Rokt.shared.roktImplementation.placementPageStore.registerHostController(
                pageScopeId: scopeId,
                hostController: hostController
            )
        }
    }

    func handleVisibilityChanged(_ isVisible: Bool) {
        guard usesPlacementStore else { return }
        isAnchorVisible = isVisible
        guard let scopeId = pageScopeId else { return }
        let currentSlotId = slotId
        runOnMainActor {
            Rokt.shared.roktImplementation.placementPageStore.setSlotVisibility(
                pageScopeId: scopeId,
                slotId: currentSlotId,
                isVisible: isVisible
            )
        }
    }

    func handleEndPage(_ scopeId: String) {
        guard usesPlacementStore else { return }
        if pageScopeId == scopeId {
            isAttachedToStore = false
        }
        runOnMainActor {
            Rokt.shared.roktImplementation.placementPageStore.endPage(pageScopeId: scopeId)
        }
    }

    func handleAttributesChange(_ attributes: [String: String]) {
        currentAttributes = attributes
        guard usesPlacementStore, let scopeId = pageScopeId, isAttachedToStore else { return }
        let currentIdentifier = identifier
        let currentSlotId = slotId
        runOnMainActor {
            Rokt.shared.roktImplementation.placementPageStore.updateSlotAttributes(
                pageScopeId: scopeId,
                identifier: currentIdentifier,
                slotId: currentSlotId,
                attributes: attributes
            )
        }
    }

    private func attachToStoreIfReady(isTriggered: Bool) {
        guard usesPlacementStore, let scopeId = pageScopeId else { return }
        isAttachedToStore = true
        let currentSlotId = slotId
        let anchorVisible = isAnchorVisible
        let registration = PlacementSlotRegistration(
            slotId: currentSlotId,
            pageScopeId: scopeId,
            identifier: identifier,
            location: location,
            attributes: currentAttributes,
            config: config,
            placementOptions: placementOptions,
            onEvent: { [weak self] event in
                self?.onRoktEvent?(event)
            },
            isTriggered: isTriggered,
            target: self
        )
        runOnMainActor {
            let store = Rokt.shared.roktImplementation.placementPageStore
            // Attach first so any stricter per-call privacy attributes invalidate pending overlays
            // before visibility can flush them.
            store.attachSlot(registration)
            if anchorVisible {
                store.setSlotVisibility(pageScopeId: scopeId, slotId: currentSlotId, isVisible: true)
            }
        }
    }

    private func runOnMainActor(_ work: @MainActor @escaping () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                work()
            }
        } else {
            Task { @MainActor in
                work()
            }
        }
    }

    func handleAppear(
        isTriggered: @escaping () -> Bool,
        prepareAttributes: AttributePreparer?,
        invalidationToken: AnyHashable? = nil
    ) {
        if usesPlacementStore {
            isMounted = true
            isTriggeredProvider = isTriggered
            attachToStoreIfReady(isTriggered: isTriggered())
            return
        }
        invalidateStaleSessionStateIfNeeded()
        isMounted = true
        isTriggeredProvider = isTriggered
        lastInvalidationToken = invalidationToken
        executedForCurrentTrigger = false
        hasPendingBusyRetry = false
        if let attributes = preparedAttributes {
            if isTriggered() {
                execute(with: attributes, sessionGeneration: deferredSessionGeneration, eventHandler: onRoktEvent)
            }
            return
        }
        startPreparationIfNeeded(using: prepareAttributes)
    }

    func handleTriggerChange(
        _ isTriggered: Bool,
        isTriggeredProvider: @escaping () -> Bool,
        prepareAttributes: AttributePreparer?,
        invalidationToken: AnyHashable? = nil
    ) {
        if usesPlacementStore {
            self.isTriggeredProvider = isTriggeredProvider
            guard isMounted, let scopeId = pageScopeId else { return }
            if !isAttachedToStore {
                attachToStoreIfReady(isTriggered: isTriggered)
                return
            }
            let attributesSnapshot = currentAttributes
            let currentIdentifier = identifier
            let currentSlotId = slotId
            runOnMainActor {
                Rokt.shared.roktImplementation.placementPageStore.triggerSlot(
                    pageScopeId: scopeId,
                    identifier: currentIdentifier,
                    slotId: currentSlotId,
                    isTriggered: isTriggered,
                    attributes: attributesSnapshot
                )
            }
            return
        }
        invalidateStaleSessionStateIfNeeded()
        self.isTriggeredProvider = isTriggeredProvider
        let tokenChanged = usesDeferredPreparation && invalidationToken != lastInvalidationToken
        lastInvalidationToken = invalidationToken
        if !isTriggered {
            executedForCurrentTrigger = false
            hasPendingBusyRetry = false
            if tokenChanged {
                invalidatePreparedStateAndCloseDisplayedLayout()
            }
            return
        }
        guard isMounted else { return }
        if tokenChanged {
            executedForCurrentTrigger = false
            hasPendingBusyRetry = false
            invalidatePreparedStateAndCloseDisplayedLayout()
            guard !invalidatedBySessionOrPrivacy, isTriggeredProvider() else { return }
            startPreparationIfNeeded(using: prepareAttributes)
            return
        }
        if let attributes = preparedAttributes {
            if usesDeferredPreparation {
                guard isTriggeredProvider() else {
                    executedForCurrentTrigger = false
                    hasPendingBusyRetry = false
                    return
                }
                guard !executedForCurrentTrigger else { return }
            }
            execute(with: attributes, sessionGeneration: deferredSessionGeneration, eventHandler: onRoktEvent)
        } else {
            startPreparationIfNeeded(using: prepareAttributes)
        }
    }

    func handleInvalidationTokenChange(
        _ invalidationToken: AnyHashable?,
        isTriggeredProvider: @escaping () -> Bool,
        prepareAttributes: AttributePreparer?
    ) {
        guard usesDeferredPreparation else { return }
        guard invalidationToken != lastInvalidationToken else { return }
        lastInvalidationToken = invalidationToken
        invalidateStaleSessionStateIfNeeded()
        self.isTriggeredProvider = isTriggeredProvider
        executedForCurrentTrigger = false
        hasPendingBusyRetry = false
        invalidatePreparedStateAndCloseDisplayedLayout()
        guard !invalidatedBySessionOrPrivacy else { return }
        // A token change never prepares while the trigger is false: the next rising edge prepares
        // with current inputs, so providers keep the trigger gate on side effects.
        guard isMounted, isTriggeredProvider() else { return }
        startPreparationIfNeeded(using: prepareAttributes)
    }

    private func invalidatePreparedStateAndCloseDisplayedLayout() {
        isPreparing = false
        preparedAttributes = nil
        deferredSessionGeneration = nil
        deferredPrivacyGeneration = nil
        inFlightLoader = nil
        preparationGeneration &+= 1
        if displayedLoader != nil {
            displayedLoader = nil
            closeEmbedded()
        }
    }

    func handleDisappear() {
        if usesPlacementStore {
            isMounted = false
            isTriggeredProvider = nil
            if let scopeId = pageScopeId, isAttachedToStore {
                isAttachedToStore = false
                let currentIdentifier = identifier
                let currentSlotId = slotId
                runOnMainActor {
                    Rokt.shared.roktImplementation.placementPageStore.detachSlot(
                        pageScopeId: scopeId,
                        identifier: currentIdentifier,
                        slotId: currentSlotId
                    )
                }
            }
            return
        }
        isMounted = false
        isPreparing = false
        executedForCurrentTrigger = false
        hasPendingBusyRetry = false
        isTriggeredProvider = nil
        lastInvalidationToken = nil
        preparationGeneration &+= 1
        if usesDeferredPreparation {
            preparedAttributes = nil
            deferredSessionGeneration = nil
            deferredPrivacyGeneration = nil
            inFlightLoader = nil
            displayedLoader = nil
            closeEmbedded()
        }
    }

    private func invalidateStaleSessionStateIfNeeded() {
        guard usesDeferredPreparation else { return }
        let implementation = Rokt.shared.roktImplementation
        let currentSessionGeneration = implementation.sessionGeneration
        let currentPrivacyGeneration = implementation.privacyGeneration
        let acceptedSessionStale = acceptedSelectionSessionGeneration.map { $0 != currentSessionGeneration } ?? false
        let acceptedPrivacyStale = acceptedSelectionPrivacyGeneration.map { $0 != currentPrivacyGeneration } ?? false
        if acceptedSessionStale || acceptedPrivacyStale {
            invalidatedBySessionOrPrivacy = true
        }
        let preparedSessionStale = deferredSessionGeneration.map { $0 != currentSessionGeneration } ?? false
        let displayedSessionStale = displayedLoader.map { $0.sessionGeneration != currentSessionGeneration } ?? false
        let preparedPrivacyStale = deferredPrivacyGeneration.map { $0 != currentPrivacyGeneration } ?? false
        let displayedPrivacyStale = displayedLoader.map { $0.privacyGeneration != currentPrivacyGeneration } ?? false
        guard invalidatedBySessionOrPrivacy
            || preparedSessionStale
            || displayedSessionStale
            || preparedPrivacyStale
            || displayedPrivacyStale else {
            return
        }
        if displayedLoader != nil {
            invalidatedBySessionOrPrivacy = true
        }
        isPreparing = false
        preparedAttributes = nil
        executedForCurrentTrigger = false
        hasPendingBusyRetry = false
        preparationGeneration &+= 1
        inFlightLoader = nil
        if displayedLoader != nil {
            displayedLoader = nil
            closeEmbedded()
        }
        deferredSessionGeneration = nil
        deferredPrivacyGeneration = nil
    }

    private func startPreparationIfNeeded(using prepareAttributes: AttributePreparer?) {
        invalidateStaleSessionStateIfNeeded()
        guard !invalidatedBySessionOrPrivacy, !isPreparing, let prepareAttributes else { return }
        isPreparing = true
        preparationGeneration &+= 1
        let generation = preparationGeneration
        let implementation = Rokt.shared.roktImplementation
        let sessionGeneration = implementation.sessionGeneration
        let privacyGeneration = implementation.privacyGeneration
        deferredSessionGeneration = sessionGeneration
        deferredPrivacyGeneration = privacyGeneration
        let eventHandler = onRoktEvent
        prepareAttributes { [weak self] attributes in
            if Thread.isMainThread {
                self?.completePreparation(
                    attributes,
                    generation: generation,
                    sessionGeneration: sessionGeneration,
                    privacyGeneration: privacyGeneration,
                    eventHandler: eventHandler
                )
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.completePreparation(
                        attributes,
                        generation: generation,
                        sessionGeneration: sessionGeneration,
                        privacyGeneration: privacyGeneration,
                        eventHandler: eventHandler
                    )
                }
            }
        }
    }

    private func completePreparation(
        _ attributes: [String: String]?,
        generation: UInt64,
        sessionGeneration: UInt64,
        privacyGeneration: UInt64,
        eventHandler: ((RoktEvent) -> Void)?
    ) {
        guard isMounted, isPreparing, generation == preparationGeneration else { return }
        isPreparing = false
        let implementation = Rokt.shared.roktImplementation
        guard sessionGeneration == implementation.sessionGeneration,
              privacyGeneration == implementation.privacyGeneration else {
            let acceptedSessionStale = acceptedSelectionSessionGeneration.map {
                $0 != implementation.sessionGeneration
            } ?? false
            let acceptedPrivacyStale = acceptedSelectionPrivacyGeneration.map {
                $0 != implementation.privacyGeneration
            } ?? false
            if acceptedSessionStale || acceptedPrivacyStale || displayedLoader != nil {
                invalidatedBySessionOrPrivacy = true
            }
            deferredSessionGeneration = nil
            deferredPrivacyGeneration = nil
            return
        }
        guard let attributes else {
            deferredSessionGeneration = nil
            deferredPrivacyGeneration = nil
            return
        }
        preparedAttributes = attributes
        deferredSessionGeneration = sessionGeneration
        deferredPrivacyGeneration = privacyGeneration
        if isTriggeredProvider?() == true, !executedForCurrentTrigger {
            // The execution a preparation produces reports to the callback captured when it started.
            execute(with: attributes, sessionGeneration: sessionGeneration, eventHandler: eventHandler)
        }
    }

    private final class ScopedLayoutLoader: LayoutLoader, DeferredLayoutPresentationObserving {
        private weak var owner: RoktLayoutViewModel?
        let generation: UInt64
        let sessionGeneration: UInt64
        let privacyGeneration: UInt64

        init(
            owner: RoktLayoutViewModel,
            generation: UInt64,
            sessionGeneration: UInt64,
            privacyGeneration: UInt64
        ) {
            self.owner = owner
            self.generation = generation
            self.sessionGeneration = sessionGeneration
            self.privacyGeneration = privacyGeneration
        }

        func canAcceptPresentation() -> Bool {
            owner?.canAcceptLoad(from: self) ?? false
        }

        func markPresentationStarted() {
            owner?.acceptPresentationStarted(from: self)
        }

        func load<Content: View>(
            onSizeChanged: @escaping ((CGFloat) -> Void),
            @ViewBuilder injectedView: @escaping () -> Content
        ) {
            guard let owner, owner.canAcceptLoad(from: self) else {
                onSizeChanged(0)
                return
            }
            owner.acceptLoad(from: self, onSizeChanged: onSizeChanged, injectedView: injectedView)
        }

        func updateEmbeddedSize(_ size: CGFloat) {
            guard let owner, owner.canControlDisplayedLayout(from: self) else { return }
            owner.updateEmbeddedSize(size)
        }

        func closeEmbedded() {
            guard let owner, owner.canControlDisplayedLayout(from: self) else { return }
            owner.closeDisplayedLayout(from: self)
        }
    }

    private func canAcceptLoad(from loader: ScopedLayoutLoader) -> Bool {
        let implementation = Rokt.shared.roktImplementation
        return isMounted && !isPreparing && preparedAttributes != nil &&
            preparationGeneration == loader.generation &&
            loader.sessionGeneration == implementation.sessionGeneration &&
            loader.privacyGeneration == implementation.privacyGeneration &&
            inFlightLoader === loader
    }

    private func acceptLoad<Content: View>(
        from loader: ScopedLayoutLoader,
        onSizeChanged: @escaping ((CGFloat) -> Void),
        @ViewBuilder injectedView: @escaping () -> Content
    ) {
        if inFlightLoader === loader {
            inFlightLoader = nil
        }
        displayedLoader = loader
        if isTriggeredProvider?() == true {
            executedForCurrentTrigger = true
            hasPendingBusyRetry = false
        }
        load(onSizeChanged: onSizeChanged, injectedView: injectedView)
    }

    private func acceptPresentationStarted(from loader: ScopedLayoutLoader) {
        guard canAcceptLoad(from: loader) else { return }
        if hasPendingBusyRetry, isTriggeredProvider?() == true {
            executedForCurrentTrigger = true
            hasPendingBusyRetry = false
        }
    }

    private func canControlDisplayedLayout(from loader: ScopedLayoutLoader) -> Bool {
        isMounted && displayedLoader === loader
    }

    private func closeDisplayedLayout(from loader: ScopedLayoutLoader) {
        guard displayedLoader === loader else { return }
        displayedLoader = nil
        closeEmbedded()
    }

    private func retryExecuteAfterBusy(
        for generation: UInt64,
        sessionGeneration: UInt64,
        eventHandler: ((RoktEvent) -> Void)?
    ) {
        invalidateStaleSessionStateIfNeeded()
        guard isMounted,
              !isPreparing,
              !executedForCurrentTrigger,
              generation == preparationGeneration,
              sessionGeneration == Rokt.shared.roktImplementation.sessionGeneration,
              isTriggeredProvider?() == true,
              let attributes = preparedAttributes else {
            return
        }
        execute(with: attributes, sessionGeneration: sessionGeneration, eventHandler: eventHandler)
    }

    private func execute(
        with attributes: [String: String],
        sessionGeneration: UInt64?,
        eventHandler: ((RoktEvent) -> Void)?
    ) {
        if usesDeferredPreparation {
            let implementation = Rokt.shared.roktImplementation
            guard let sessionGeneration,
                  sessionGeneration == implementation.sessionGeneration,
                  deferredPrivacyGeneration == implementation.privacyGeneration else {
                invalidateStaleSessionStateIfNeeded()
                return
            }
        }
        let generation = preparationGeneration
        let deferredSession = usesDeferredPreparation ? sessionGeneration : nil
        let privacyGeneration = deferredPrivacyGeneration ?? Rokt.shared.roktImplementation.privacyGeneration
        let scopedLoader = deferredSession.map {
            ScopedLayoutLoader(
                owner: self,
                generation: generation,
                sessionGeneration: $0,
                privacyGeneration: privacyGeneration
            )
        }
        let loader: LayoutLoader = scopedLoader ?? self
        let previousInFlightLoader = inFlightLoader
        if let scopedLoader {
            inFlightLoader = scopedLoader
        }
        let idleRetry: (() -> Void)? = deferredSession.map { activeSession in
            { [weak self] in
                // A busy retry reports to the same callback the rejected attempt was given.
                self?.retryExecuteAfterBusy(
                    for: generation,
                    sessionGeneration: activeSession,
                    eventHandler: eventHandler
                )
            }
        }
        let accepted = Rokt.shared.roktImplementation.swiftUiExecute(
            viewName: identifier,
            attributes: attributes,
            layout: loader,
            config: config,
            placementOptions: placementOptions,
            onRoktEvent: eventHandler,
            replaceInFlightLayout: !usesDeferredPreparation,
            onIdleRetry: idleRetry,
            expectedSessionGeneration: deferredSession
        )
        if accepted {
            if usesDeferredPreparation {
                acceptedSelectionSessionGeneration = sessionGeneration
                acceptedSelectionPrivacyGeneration = privacyGeneration
            }
            executedForCurrentTrigger = true
            hasPendingBusyRetry = false
        } else if let scopedLoader, inFlightLoader === scopedLoader {
            inFlightLoader = previousInFlightLoader
            if previousInFlightLoader != nil {
                hasPendingBusyRetry = true
            }
        }
    }
}

extension RoktLayoutViewModel: SlotRenderTarget {
    internal func renderEmbeddedView(_ view: AnyView) {
        state = .ready(view)
    }

    internal func clearEmbeddedView() {
        state = .empty
    }
}

extension RoktLayoutViewModel: LayoutLoader {
    func load<Content: View>(
        onSizeChanged: @escaping ((CGFloat) -> Void),
        @ViewBuilder injectedView: @escaping () -> Content
    ) {
        self.onSizeChanged = onSizeChanged
        state = .ready(AnyView(injectedView()))
    }

    func updateEmbeddedSize(_ size: CGFloat) {}

    func closeEmbedded() {
        // Publishes the collapse before emptying so hosts sizing themselves from
        // EmbeddedSizeChanged do not keep the space reserved.
        onSizeChanged?(0)
        onSizeChanged = nil
        state = .empty
    }
}
