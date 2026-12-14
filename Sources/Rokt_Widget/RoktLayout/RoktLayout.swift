import SwiftUI
internal import RoktUXHelper

/// Provides asynchronously prepared placement attributes for a mounted ``RoktLayout``.
public struct RoktLayoutDeferredAttributes {
    let prepare: (@escaping ([String: String]?) -> Void) -> Void

    /// Creates a deferred attribute provider.
    ///
    /// - Parameter prepare: Preparation closure invoked when the view mounts. Call its completion
    ///   handler with the prepared attributes dictionary, or `nil` if preparation fails and should
    ///   be retried on a later trigger.
    public init(_ prepare: @escaping (@escaping ([String: String]?) -> Void) -> Void) {
        self.prepare = prepare
    }
}

public struct RoktLayout: View {
    @Binding var sdkTriggered: Bool
    @StateObject private var viewModel: RoktLayoutViewModel
    private let prepareAttributes: RoktLayoutViewModel.AttributePreparer?

    public init(
        sdkTriggered: Binding<Bool>,
        identifier: String,
        location: String = "",
        attributes: [String: String] = [:],
        config: RoktConfig? = nil,
        placementOptions: RoktPlacementOptions? = nil,
    ) {
        _sdkTriggered = sdkTriggered
        prepareAttributes = nil
        self._viewModel = .init(
            wrappedValue: .init(
                identifier: identifier,
                location: location,
                attributes: attributes,
                config: config,
                placementOptions: placementOptions,
                onRoktEvent: nil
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
        prepareAttributes = nil
        self._viewModel = .init(
            wrappedValue: .init(
                identifier: identifier,
                location: location,
                attributes: attributes,
                config: config,
                placementOptions: placementOptions,
                onRoktEvent: onEvent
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
    ///   - deferredAttributes: Deferred attribute provider invoked when the view mounts.
    ///     Completions arriving after the view unmounts are ignored.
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
        prepareAttributes = deferredAttributes.prepare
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
        VStack {
            switch viewModel.state {
            case .ready(let anyView):
                anyView
            case .empty:
                EmptyView()
            }
        }
        .onAppear {
            viewModel.handleAppear(
                isTriggered: { _sdkTriggered.wrappedValue },
                prepareAttributes: prepareAttributes
            )
        }
        .onChange(of: sdkTriggered) { isTriggered in
            viewModel.handleTriggerChange(
                isTriggered,
                isTriggeredProvider: { _sdkTriggered.wrappedValue },
                prepareAttributes: prepareAttributes
            )
        }
        .onDisappear {
            viewModel.handleDisappear()
        }
    }
}
