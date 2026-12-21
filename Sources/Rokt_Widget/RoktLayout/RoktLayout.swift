import SwiftUI
internal import RoktUXHelper

/// Provides asynchronously prepared placement attributes for a mounted ``RoktLayout``.
public struct RoktLayoutDeferredAttributes {
    let prepare: (@escaping ([String: String]?) -> Void) -> Void
    let invalidationToken: AnyHashable?

    /// Creates a deferred attribute provider using the default mount-scoped preparation behavior.
    ///
    /// - Parameter prepare: Preparation closure invoked when the view mounts. Call its completion
    ///   handler with the prepared attributes dictionary, or `nil` if preparation fails and should
    ///   be retried on a later trigger.
    public init(_ prepare: @escaping (@escaping ([String: String]?) -> Void) -> Void) {
        invalidationToken = nil
        self.prepare = prepare
    }

    /// Creates a deferred attribute provider with an explicit invalidation token.
    ///
    /// - Parameters:
    ///   - invalidationToken: Optional hashable token observed while the view is mounted. When
    ///     the token changes, any cached or in-flight preparation and pending request are dropped,
    ///     any currently displayed embedded placement is closed immediately (an already-presented
    ///     overlay or bottom sheet stays up), and fresh attributes are prepared immediately if
    ///     `sdkTriggered` is `true`; otherwise `prepare` is not called until the next
    ///     `false -> true` transition. After a session reset or stricter privacy change once this
    ///     view has started a selection, token changes close any displayed placement and do not
    ///     prepare or select again on this view instance; create a new view instance (for example
    ///     with `.id(token)`) to select again.
    ///   - prepare: Preparation closure invoked to produce placement attributes. Call its
    ///     completion handler with the prepared attributes dictionary, or `nil` if preparation
    ///     fails and should be retried on a later trigger.
    public init(
        invalidationToken: AnyHashable?,
        _ prepare: @escaping (@escaping ([String: String]?) -> Void) -> Void
    ) {
        self.invalidationToken = invalidationToken
        self.prepare = prepare
    }
}

public struct RoktLayout: View {
    @Binding var sdkTriggered: Bool
    @StateObject private var viewModel: RoktLayoutViewModel
    private let attributes: [String: String]
    private let prepareAttributes: RoktLayoutViewModel.AttributePreparer?
    private let invalidationToken: AnyHashable?
    private let onEvent: ((RoktEvent) -> Void)?

    public init(
        sdkTriggered: Binding<Bool>,
        identifier: String,
        location: String = "",
        attributes: [String: String] = [:],
        config: RoktConfig? = nil,
        placementOptions: RoktPlacementOptions? = nil,
    ) {
        _sdkTriggered = sdkTriggered
        self.attributes = attributes
        prepareAttributes = nil
        invalidationToken = nil
        onEvent = nil
        _viewModel = .init(
            wrappedValue: .init(
                identifier: identifier,
                location: location,
                attributes: attributes,
                config: config,
                placementOptions: placementOptions,
                onRoktEvent: nil,
                usesPlacementStore: true
            )
        )
    }

    public init(
        sdkTriggered: Binding<Bool>,
        identifier: String,
        location: String = "",
        attributes: [String: String] = [:],
        config: RoktConfig? = nil,
        placementOptions: RoktPlacementOptions? = nil,
        onEvent: ((RoktEvent) -> Void)? = nil
    ) {
        _sdkTriggered = sdkTriggered
        self.attributes = attributes
        prepareAttributes = nil
        invalidationToken = nil
        self.onEvent = onEvent
        _viewModel = .init(
            wrappedValue: .init(
                identifier: identifier,
                location: location,
                attributes: attributes,
                config: config,
                placementOptions: placementOptions,
                onRoktEvent: onEvent,
                usesPlacementStore: true
            )
        )
    }

    /// Creates a SwiftUI Rokt placement view whose attributes are prepared asynchronously before
    /// executing the placement request.
    ///
    /// The view stays mounted while preparation runs and executes once preparation completes and
    /// `sdkTriggered` is `true`, without mutating the caller's binding.
    ///
    /// - Parameters:
    ///   - sdkTriggered: Binding that enables placement execution when `true`.
    ///   - identifier: The identifier for the view / page where you are displaying the placement.
    ///   - location: The location name for an embedded placement.
    ///   - deferredAttributes: Deferred attribute provider invoked when the view mounts, and
    ///     re-invoked after an `invalidationToken` change immediately if `sdkTriggered` is `true`
    ///     or on the next `false -> true` trigger transition, unless a session reset or stricter
    ///     privacy change has invalidated an active selection on this view (in which case the view
    ///     stays empty until a new view instance is created, for example with `.id(token)`).
    ///     Completions arriving after the view unmounts or after an invalidation are ignored.
    ///   - config: Optional Rokt configuration for this placement.
    ///   - placementOptions: Optional placement options containing timing data.
    ///   - onEvent: Optional callback invoked for placement events.
    public init(
        sdkTriggered: Binding<Bool>,
        identifier: String,
        location: String = "",
        deferredAttributes: RoktLayoutDeferredAttributes,
        config: RoktConfig? = nil,
        placementOptions: RoktPlacementOptions? = nil,
        onEvent: ((RoktEvent) -> Void)? = nil
    ) {
        _sdkTriggered = sdkTriggered
        attributes = [:]
        prepareAttributes = deferredAttributes.prepare
        invalidationToken = deferredAttributes.invalidationToken
        self.onEvent = onEvent
        _viewModel = .init(
            wrappedValue: .init(
                identifier: identifier,
                location: location,
                config: config,
                placementOptions: placementOptions,
                onRoktEvent: onEvent
            )
        )
    }

    public var body: some View {
        let binding = _sdkTriggered
        viewModel.updateRenderInputs(
            isTriggered: { binding.wrappedValue },
            prepareAttributes: prepareAttributes,
            invalidationToken: invalidationToken,
            onEvent: onEvent,
            attributes: attributes
        )
        let base = VStack {
            switch viewModel.state {
            case .ready(let anyView):
                anyView
            case .empty:
                EmptyView()
            }
        }
        .onAppear {
            guard let inputs = viewModel.renderInputs else { return }
            viewModel.handleAppear(
                isTriggered: inputs.isTriggered,
                prepareAttributes: inputs.prepareAttributes,
                invalidationToken: inputs.invalidationToken
            )
        }
        .onChange(of: sdkTriggered) { isTriggered in
            guard let inputs = viewModel.renderInputs else { return }
            viewModel.handleTriggerChange(
                isTriggered,
                isTriggeredProvider: inputs.isTriggered,
                prepareAttributes: inputs.prepareAttributes,
                invalidationToken: inputs.invalidationToken
            )
        }
        .onChange(of: invalidationToken) { newToken in
            guard let inputs = viewModel.renderInputs else { return }
            viewModel.handleInvalidationTokenChange(
                newToken,
                isTriggeredProvider: inputs.isTriggered,
                prepareAttributes: inputs.prepareAttributes
            )
        }
        .onDisappear {
            viewModel.handleDisappear()
        }

        return applyPlacementStoreModifiers(to: base)
    }

    @ViewBuilder
    private func applyPlacementStoreModifiers<Content: View>(to base: Content) -> some View {
        if viewModel.usesPlacementStore {
            base
                .onChange(of: attributes) { updatedAttributes in
                    viewModel.handleAttributesChange(updatedAttributes)
                }
                .roktPageScopeAnchor(
                    onScopeResolved: { scopeId in
                        viewModel.handlePageScopeResolved(
                            scopeId,
                            isTriggered: _sdkTriggered.wrappedValue
                        )
                    },
                    onHostControllerResolved: { scopeId, hostController in
                        viewModel.handleHostControllerResolved(
                            scopeId,
                            hostController: hostController
                        )
                    },
                    onVisibilityChanged: { isVisible in
                        viewModel.handleVisibilityChanged(isVisible)
                    },
                    onEndPage: { scopeId in
                        viewModel.handleEndPage(scopeId)
                    }
                )
        } else {
            base
        }
    }
}
