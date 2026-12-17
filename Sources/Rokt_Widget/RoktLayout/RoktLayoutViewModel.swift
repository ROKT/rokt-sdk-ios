import Combine
import Foundation
import SwiftUI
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
    private let config: RoktConfig?
    private let placementOptions: RoktPlacementOptions?
    private var onRoktEvent: ((RoktEvent) -> Void)?
    private let usesDeferredPreparation: Bool
    private var preparedAttributes: [String: String]?
    private var isTriggeredProvider: (() -> Bool)?
    private var isMounted = false
    private var isPreparing = false
    private var executedForCurrentTrigger = false
    private var hasPendingBusyRetry = false
    private var preparationGeneration: UInt64 = 0
    private var deferredSessionGeneration: UInt64?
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
        onRoktEvent: ((RoktEvent) -> Void)?
    ) {
        self.identifier = identifier
        self.location = location
        usesDeferredPreparation = false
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
        usesDeferredPreparation = true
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
        onEvent: ((RoktEvent) -> Void)?
    ) {
        renderInputs = RenderInputs(
            isTriggered: isTriggered,
            prepareAttributes: prepareAttributes,
            invalidationToken: invalidationToken
        )
        updateEventHandler(onEvent)
    }

    func updateEventHandler(_ onEvent: ((RoktEvent) -> Void)?) {
        onRoktEvent = onEvent
    }

    func handleAppear(
        isTriggered: @escaping () -> Bool,
        prepareAttributes: AttributePreparer?,
        invalidationToken: AnyHashable? = nil
    ) {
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
            guard isTriggeredProvider() else { return }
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
        // A token change never prepares while the trigger is false: the next rising edge prepares
        // with current inputs, so providers keep the trigger gate on side effects.
        guard isMounted, isTriggeredProvider() else { return }
        startPreparationIfNeeded(using: prepareAttributes)
    }

    private func invalidatePreparedStateAndCloseDisplayedLayout() {
        isPreparing = false
        preparedAttributes = nil
        deferredSessionGeneration = nil
        inFlightLoader = nil
        preparationGeneration &+= 1
        if displayedLoader != nil {
            displayedLoader = nil
            closeEmbedded()
        }
    }

    func handleDisappear() {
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
            inFlightLoader = nil
            displayedLoader = nil
            closeEmbedded()
        }
    }

    private func invalidateStaleSessionStateIfNeeded() {
        guard usesDeferredPreparation else { return }
        let currentSessionGeneration = Rokt.shared.roktImplementation.sessionGeneration
        let preparedSessionStale = deferredSessionGeneration.map { $0 != currentSessionGeneration } ?? false
        let displayedSessionStale = displayedLoader.map { $0.sessionGeneration != currentSessionGeneration } ?? false
        guard preparedSessionStale || displayedSessionStale else {
            return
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
    }

    private func startPreparationIfNeeded(using prepareAttributes: AttributePreparer?) {
        invalidateStaleSessionStateIfNeeded()
        guard !isPreparing, let prepareAttributes else { return }
        isPreparing = true
        preparationGeneration &+= 1
        let generation = preparationGeneration
        let sessionGeneration = Rokt.shared.roktImplementation.sessionGeneration
        deferredSessionGeneration = sessionGeneration
        let eventHandler = onRoktEvent
        prepareAttributes { [weak self] attributes in
            if Thread.isMainThread {
                self?.completePreparation(
                    attributes,
                    generation: generation,
                    sessionGeneration: sessionGeneration,
                    eventHandler: eventHandler
                )
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.completePreparation(
                        attributes,
                        generation: generation,
                        sessionGeneration: sessionGeneration,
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
        eventHandler: ((RoktEvent) -> Void)?
    ) {
        guard isMounted, isPreparing, generation == preparationGeneration else { return }
        isPreparing = false
        guard sessionGeneration == Rokt.shared.roktImplementation.sessionGeneration else {
            deferredSessionGeneration = nil
            return
        }
        guard let attributes else {
            deferredSessionGeneration = nil
            return
        }
        preparedAttributes = attributes
        deferredSessionGeneration = sessionGeneration
        if isTriggeredProvider?() == true, !executedForCurrentTrigger {
            // The execution a preparation produces reports to the callback captured when it started.
            execute(with: attributes, sessionGeneration: sessionGeneration, eventHandler: eventHandler)
        }
    }

    private final class ScopedLayoutLoader: LayoutLoader, DeferredLayoutPresentationObserving {
        private weak var owner: RoktLayoutViewModel?
        let generation: UInt64
        let sessionGeneration: UInt64

        init(owner: RoktLayoutViewModel, generation: UInt64, sessionGeneration: UInt64) {
            self.owner = owner
            self.generation = generation
            self.sessionGeneration = sessionGeneration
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
        isMounted && !isPreparing && preparedAttributes != nil &&
            preparationGeneration == loader.generation &&
            loader.sessionGeneration == Rokt.shared.roktImplementation.sessionGeneration &&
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
            guard let sessionGeneration,
                  sessionGeneration == Rokt.shared.roktImplementation.sessionGeneration else {
                invalidateStaleSessionStateIfNeeded()
                return
            }
        }
        let generation = preparationGeneration
        let deferredSession = usesDeferredPreparation ? sessionGeneration : nil
        let scopedLoader = deferredSession.map {
            ScopedLayoutLoader(owner: self, generation: generation, sessionGeneration: $0)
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
