import Foundation
import SwiftUI
internal import RoktUXHelper

internal protocol SlotRenderTarget: AnyObject {
    func renderEmbeddedView(_ view: AnyView)
    func clearEmbeddedView()
}

/// Store-owned `LayoutLoader` proxy registered under the server's exact `targetElementSelector`.
///
/// Enforces a single-bind guard so duplicate-selector plugins cannot overwrite the first plugin's
/// view, and forwards the loaded view and collapse signal to whichever mounted slot holds render
/// ownership for this slice.
internal final class SlotLoaderProxy: LayoutLoader {
    // periphery:ignore
    internal let locationKey: String
    // periphery:ignore
    internal let exactSelector: String
    // periphery:ignore
    internal let pluginId: String

    private var onSizeChanged: ((CGFloat) -> Void)?
    private var viewBuilder: (() -> AnyView)?
    private var hasBoundPlugin = false
    private var isClosed = false
    private weak var activeOwner: SlotRenderTarget?
    private let onClosedByUX: () -> Void

    // periphery:ignore
    internal var isLoaded: Bool {
        hasBoundPlugin && !isClosed
    }

    // periphery:ignore
    internal var hasClosed: Bool {
        isClosed
    }

    internal init(
        locationKey: String,
        exactSelector: String,
        pluginId: String,
        onClosedByUX: @escaping () -> Void
    ) {
        self.locationKey = locationKey
        self.exactSelector = exactSelector
        self.pluginId = pluginId
        self.onClosedByUX = onClosedByUX
    }

    internal func attachOwner(_ owner: SlotRenderTarget) {
        activeOwner = owner
        guard !isClosed, let viewBuilder else {
            owner.clearEmbeddedView()
            return
        }
        owner.renderEmbeddedView(viewBuilder())
    }

    internal func detachOwner(_ owner: SlotRenderTarget) {
        guard activeOwner === owner else { return }
        activeOwner = nil
    }

    /// Collapses the slice from store invalidation (session reset, opt-out, or stricter per-call
    /// privacy signal). Returns `true` if a rendered slice was collapsed and needs `PlacementClosed`.
    @discardableResult
    internal func closeFromStore() -> Bool {
        guard !isClosed else { return false }
        let wasRendered = hasBoundPlugin
        isClosed = true
        let sizeHandler = onSizeChanged
        onSizeChanged = nil
        viewBuilder = nil
        if wasRendered {
            // Publish height 0 before clearing the SwiftUI view so hosts sizing themselves from
            // EmbeddedSizeChanged release space before PlacementClosed arrives.
            sizeHandler?(0)
        }
        activeOwner?.clearEmbeddedView()
        return wasRendered
    }

    internal func load<Content: View>(
        onSizeChanged: @escaping ((CGFloat) -> Void),
        @ViewBuilder injectedView: @escaping () -> Content
    ) {
        if isClosed {
            onSizeChanged(0)
            return
        }
        // Single-bind guard: duplicate-selector plugins in the same response must not overwrite
        // the first plugin bound to this selector.
        guard !hasBoundPlugin else { return }
        hasBoundPlugin = true
        self.onSizeChanged = onSizeChanged
        let builder: () -> AnyView = { AnyView(injectedView()) }
        viewBuilder = builder
        if let activeOwner {
            activeOwner.renderEmbeddedView(builder())
        }
    }

    internal func updateEmbeddedSize(_ size: CGFloat) {}

    internal func closeEmbedded() {
        guard !isClosed else { return }
        isClosed = true
        let sizeHandler = onSizeChanged
        onSizeChanged = nil
        viewBuilder = nil
        sizeHandler?(0)
        activeOwner?.clearEmbeddedView()
        onClosedByUX()
    }
}
