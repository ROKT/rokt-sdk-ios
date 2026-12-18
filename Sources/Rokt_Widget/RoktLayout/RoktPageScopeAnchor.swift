// periphery:ignore:all
import Combine
import Foundation
import ObjectiveC
import SwiftUI
import UIKit

/// Resolves the enclosing screen-level hosting `UIViewController` for a SwiftUI anchor without
/// method swizzling.
internal enum RoktPageScopeAnchorResolver {
    internal static func resolveHostController(from anchorController: UIViewController) -> UIViewController? {
        guard let startController = nearestEnclosingController(from: anchorController) else {
            return nil
        }

        var current = startController
        while let parent = current.parent {
            if isScreenContainer(parent) {
                return current
            }
            if isHostingController(current), !isHostingController(parent) {
                return current
            }
            current = parent
        }
        return current
    }

    private static func nearestEnclosingController(from anchorController: UIViewController) -> UIViewController? {
        if let parent = anchorController.parent {
            return parent
        }
        var responder: UIResponder? = anchorController.viewIfLoaded?.next
        while let current = responder {
            if let controller = current as? UIViewController, controller !== anchorController {
                return controller
            }
            responder = current.next
        }
        return nil
    }

    private static func isScreenContainer(_ controller: UIViewController) -> Bool {
        controller is UINavigationController
            || controller is UITabBarController
            || controller is UISplitViewController
            || controller is UIPageViewController
    }

    private static func isHostingController(_ controller: UIViewController) -> Bool {
        var currentClass: AnyClass? = type(of: controller)
        while let cls = currentClass {
            let className = NSStringFromClass(cls)
            if className.contains("UIHostingController")
                || (className.contains("SwiftUI") && className.contains("HostingController")) {
                return true
            }
            currentClass = class_getSuperclass(cls)
        }
        return false
    }
}

/// Associated-object sentinel attached to a resolved hosting `UIViewController` to hold its stable
/// `pageScopeId` and fire `onEndPage` at most once when the controller pops, dismisses, or deallocates.
internal final class RoktPageScopeDeallocSentinel {
    private static var associatedKey: UInt8 = 0

    internal let pageScopeId: String
    private let lock = NSLock()
    private var hasEnded = false
    private var endHandler: ((String) -> Void)?

    internal init(pageScopeId: String = UUID().uuidString) {
        self.pageScopeId = pageScopeId
    }

    deinit {
        endIfNeeded()
    }

    internal static func sentinel(for hostController: UIViewController) -> RoktPageScopeDeallocSentinel {
        if let existing = objc_getAssociatedObject(hostController, &associatedKey) as? RoktPageScopeDeallocSentinel,
           !existing.isEnded {
            return existing
        }
        let sentinel = RoktPageScopeDeallocSentinel()
        objc_setAssociatedObject(
            hostController,
            &associatedKey,
            sentinel,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        return sentinel
    }

    internal static func existingSentinel(for hostController: UIViewController) -> RoktPageScopeDeallocSentinel? {
        objc_getAssociatedObject(hostController, &associatedKey) as? RoktPageScopeDeallocSentinel
    }

    internal var isEnded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return hasEnded
    }

    internal func registerEndHandler(_ handler: @escaping (String) -> Void) {
        let previousHandler: ((String) -> Void)?
        lock.lock()
        if hasEnded {
            lock.unlock()
            return
        }
        previousHandler = endHandler
        endHandler = handler
        lock.unlock()
        _ = previousHandler
    }

    internal func cancelWithoutEnding() {
        let previousHandler: ((String) -> Void)?
        lock.lock()
        hasEnded = true
        previousHandler = endHandler
        endHandler = nil
        lock.unlock()
        _ = previousHandler
    }

    internal func endIfNeeded() {
        let handlerToCall: ((String) -> Void)?
        lock.lock()
        if hasEnded {
            lock.unlock()
            return
        }
        hasEnded = true
        handlerToCall = endHandler
        endHandler = nil
        lock.unlock()

        guard let handlerToCall else { return }
        let scopeId = pageScopeId
        if Thread.isMainThread {
            handlerToCall(scopeId)
        } else {
            DispatchQueue.main.async {
                handlerToCall(scopeId)
            }
        }
    }
}

/// Non-interactive, zero-size view controller embedded by ``RoktPageScopeAnchor`` to observe
/// appearance and parent transitions without swizzling UIKit methods.
internal final class RoktPageScopeAnchorViewController: UIViewController {
    internal var onScopeResolved: ((String) -> Void)?
    internal var onHostControllerResolved: ((String, UIViewController?) -> Void)?
    internal var onVisibilityChanged: ((Bool) -> Void)?
    internal var onEndPage: ((String) -> Void)?
    internal var onViewDidAppear: (() -> Void)?

    internal private(set) weak var resolvedHostController: UIViewController?
    internal private(set) weak var resolvedSentinel: RoktPageScopeDeallocSentinel?

    private final class AnchorView: UIView {
        var onWindowChanged: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChanged?(window)
        }
    }

    private var fallbackSentinel: RoktPageScopeDeallocSentinel?
    private var lastReportedScopeId: String?
    private var isCurrentlyVisible = false
    private var hostObservedWithParent = false
    private var hostObservedAsModal = false
    private var hostObservedUnderAncestor = false
    private weak var observedRootAncestor: UIViewController?

    override func loadView() {
        let anchorView = AnchorView(frame: .zero)
        anchorView.backgroundColor = .clear
        anchorView.isUserInteractionEnabled = false
        anchorView.accessibilityElementsHidden = true
        anchorView.onWindowChanged = { [weak self] newWindow in
            self?.handleWindowChanged(newWindow)
        }
        view = anchorView
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent != nil {
            resolveScopeIfNeeded(allowFallback: false)
        } else {
            updateVisibility(false)
            endScopeIfHostEnded()
            scheduleDeferredEndCheck()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        resolveScopeIfNeeded(allowFallback: false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        resolveScopeIfNeeded(allowFallback: true)
        recordHostAttachmentState()
        updateVisibility(isHostUncovered)
        onViewDidAppear?()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        updateVisibility(false)
        endScopeIfHostEnded()
        scheduleDeferredEndCheck()
    }

    internal func handleDismantle() {
        updateVisibility(false)
        endScopeIfHostEnded()
        scheduleDeferredEndCheck()
    }

    internal func handleSwiftUIAppear() {
        guard viewIfLoaded?.window != nil else { return }
        resolveScopeIfNeeded(allowFallback: false)
        recordHostAttachmentState()
        updateVisibility(isHostUncovered)
    }

    internal func handleSwiftUIDisappear() {
        updateVisibility(false)
        endScopeIfHostEnded()
        scheduleDeferredEndCheck()
    }

    internal func resolveScopeIfNeeded(allowFallback: Bool) {
        if let host = RoktPageScopeAnchorResolver.resolveHostController(from: self) {
            let needsBind = resolvedHostController !== host
                || resolvedSentinel == nil
                || (resolvedSentinel?.isEnded ?? true)
            if needsBind {
                if let previousFallback = fallbackSentinel {
                    previousFallback.cancelWithoutEnding()
                    fallbackSentinel = nil
                }
                hostObservedWithParent = false
                hostObservedAsModal = false
                hostObservedUnderAncestor = false
                observedRootAncestor = nil
                resolvedHostController = host
                let sentinel = RoktPageScopeDeallocSentinel.sentinel(for: host)
                resolvedSentinel = sentinel
                if let onEndPage {
                    sentinel.registerEndHandler(onEndPage)
                }
                recordHostAttachmentState()
                reportScopeIfNeeded(sentinel.pageScopeId)
            } else if let sentinel = resolvedSentinel, let onEndPage {
                sentinel.registerEndHandler(onEndPage)
            }
            return
        }

        guard allowFallback, resolvedHostController == nil else { return }

        let sentinel: RoktPageScopeDeallocSentinel
        if let existing = fallbackSentinel, !existing.isEnded {
            sentinel = existing
        } else {
            sentinel = RoktPageScopeDeallocSentinel()
            fallbackSentinel = sentinel
        }
        resolvedSentinel = sentinel
        if let onEndPage {
            sentinel.registerEndHandler(onEndPage)
        }
        reportScopeIfNeeded(sentinel.pageScopeId)
    }

    private static func rootAncestor(of controller: UIViewController) -> UIViewController {
        var current = controller
        while let parent = current.parent {
            current = parent
        }
        return current
    }

    private func handleWindowChanged(_ newWindow: UIWindow?) {
        if newWindow != nil {
            resolveScopeIfNeeded(allowFallback: false)
            recordHostAttachmentState()
            updateVisibility(isHostUncovered)
        } else {
            updateVisibility(false)
            endScopeIfHostEnded()
            scheduleDeferredEndCheck()
        }
    }

    /// A presenter covered by a non-full-screen sheet stays attached to its window; treat it as
    /// not visible while it (or an ancestor) is presenting another controller.
    private var isHostUncovered: Bool {
        var current = resolvedHostController
        while let controller = current {
            if controller.presentedViewController != nil {
                return false
            }
            current = controller.parent
        }
        return true
    }

    private func recordHostAttachmentState() {
        guard let host = resolvedHostController else { return }
        if host.parent != nil {
            hostObservedWithParent = true
        }
        if host.presentingViewController != nil {
            hostObservedAsModal = true
        }
        let root = Self.rootAncestor(of: host)
        if root !== host, root.viewIfLoaded?.window != nil {
            observedRootAncestor = root
            hostObservedUnderAncestor = true
        }
    }

    private func reportScopeIfNeeded(_ scopeId: String) {
        onHostControllerResolved?(scopeId, resolvedHostController)
        guard lastReportedScopeId != scopeId else { return }
        lastReportedScopeId = scopeId
        onScopeResolved?(scopeId)
    }

    private func updateVisibility(_ visible: Bool) {
        guard isCurrentlyVisible != visible else { return }
        isCurrentlyVisible = visible
        onVisibilityChanged?(visible)
    }

    private func endScopeIfHostEnded() {
        guard let host = resolvedHostController else { return }
        guard Self.isHostEnding(
            host,
            hostObservedWithParent: hostObservedWithParent,
            hostObservedAsModal: hostObservedAsModal,
            hostObservedUnderAncestor: hostObservedUnderAncestor,
            observedRootAncestor: observedRootAncestor
        ) else {
            return
        }
        resolvedSentinel?.endIfNeeded()
    }

    private func scheduleDeferredEndCheck() {
        guard let host = resolvedHostController,
              let sentinel = resolvedSentinel,
              !sentinel.isEnded else {
            return
        }
        let observedWithParent = hostObservedWithParent
        let observedAsModal = hostObservedAsModal
        let observedUnderAncestor = hostObservedUnderAncestor
        let rootAncestor = observedRootAncestor
        let checkHostEnding: () -> Void = { [weak self, weak host, weak sentinel, weak rootAncestor] in
            guard let host, let sentinel, !sentinel.isEnded else { return }
            if let self {
                guard resolvedHostController === host, resolvedSentinel === sentinel else { return }
                guard !isCurrentlyVisible else { return }
            }
            if Self.isHostEnding(
                host,
                hostObservedWithParent: observedWithParent,
                hostObservedAsModal: observedAsModal,
                hostObservedUnderAncestor: observedUnderAncestor,
                observedRootAncestor: rootAncestor
            ) {
                sentinel.endIfNeeded()
            }
        }
        DispatchQueue.main.async { [weak host] in
            checkHostEnding()
            if let coordinator = host?.transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { _ in
                    DispatchQueue.main.async {
                        checkHostEnding()
                    }
                }
            }
        }
    }

    private static func isHostEnding(
        _ host: UIViewController,
        hostObservedWithParent: Bool,
        hostObservedAsModal: Bool,
        hostObservedUnderAncestor: Bool,
        observedRootAncestor: UIViewController?
    ) -> Bool {
        var current: UIViewController? = host
        while let controller = current {
            if controller.isBeingDismissed || controller.isMovingFromParent {
                return true
            }
            current = controller.parent
        }

        if hostObservedWithParent, host.parent == nil, host.viewIfLoaded?.window == nil {
            return true
        }

        if hostObservedAsModal,
           host.presentingViewController == nil,
           host.presentedViewController == nil,
           host.viewIfLoaded?.window == nil {
            return true
        }

        if hostObservedUnderAncestor {
            let currentRoot = Self.rootAncestor(of: host)
            let detachedFromObservedRoot = observedRootAncestor == nil || currentRoot !== observedRootAncestor
            if detachedFromObservedRoot,
               currentRoot.presentingViewController == nil,
               currentRoot.presentedViewController == nil,
               currentRoot.viewIfLoaded?.window == nil {
                return true
            }
        }

        return false
    }
}

/// Zero-size, non-interactive `UIViewControllerRepresentable` that binds a SwiftUI subtree to its
/// enclosing screen-level hosting `UIViewController` scope.
internal struct RoktPageScopeAnchor: UIViewControllerRepresentable {
    internal let onScopeResolved: (String) -> Void
    internal let onHostControllerResolved: (String, UIViewController?) -> Void
    internal let onVisibilityChanged: (Bool) -> Void
    internal let onEndPage: (String) -> Void
    internal let onControllerCreated: ((RoktPageScopeAnchorViewController) -> Void)?

    internal init(
        onScopeResolved: @escaping (String) -> Void,
        onHostControllerResolved: @escaping (String, UIViewController?) -> Void = { _, _ in },
        onVisibilityChanged: @escaping (Bool) -> Void = { _ in },
        onEndPage: @escaping (String) -> Void,
        onControllerCreated: ((RoktPageScopeAnchorViewController) -> Void)? = nil
    ) {
        self.onScopeResolved = onScopeResolved
        self.onHostControllerResolved = onHostControllerResolved
        self.onVisibilityChanged = onVisibilityChanged
        self.onEndPage = onEndPage
        self.onControllerCreated = onControllerCreated
    }

    internal func makeUIViewController(context _: Context) -> RoktPageScopeAnchorViewController {
        let controller = RoktPageScopeAnchorViewController()
        controller.onScopeResolved = onScopeResolved
        controller.onHostControllerResolved = onHostControllerResolved
        controller.onVisibilityChanged = onVisibilityChanged
        controller.onEndPage = onEndPage
        onControllerCreated?(controller)
        return controller
    }

    internal func updateUIViewController(_ uiViewController: RoktPageScopeAnchorViewController, context _: Context) {
        uiViewController.onScopeResolved = onScopeResolved
        uiViewController.onHostControllerResolved = onHostControllerResolved
        uiViewController.onVisibilityChanged = onVisibilityChanged
        uiViewController.onEndPage = onEndPage
        if let sentinel = uiViewController.resolvedSentinel {
            sentinel.registerEndHandler(onEndPage)
        }
    }

    internal static func dismantleUIViewController(_ uiViewController: RoktPageScopeAnchorViewController, coordinator _: ()) {
        uiViewController.handleDismantle()
    }
}

private struct RoktPageScopeAnchorContainer: View {
    private final class ControllerBridge: ObservableObject {
        weak var controller: RoktPageScopeAnchorViewController?
    }

    @StateObject private var bridge = ControllerBridge()
    let onScopeResolved: (String) -> Void
    let onHostControllerResolved: (String, UIViewController?) -> Void
    let onVisibilityChanged: (Bool) -> Void
    let onEndPage: (String) -> Void
    let onControllerCreated: ((RoktPageScopeAnchorViewController) -> Void)?

    var body: some View {
        RoktPageScopeAnchor(
            onScopeResolved: onScopeResolved,
            onHostControllerResolved: onHostControllerResolved,
            onVisibilityChanged: onVisibilityChanged,
            onEndPage: onEndPage,
            onControllerCreated: { controller in
                bridge.controller = controller
                onControllerCreated?(controller)
            }
        )
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            bridge.controller?.handleSwiftUIAppear()
        }
        .onDisappear {
            bridge.controller?.handleSwiftUIDisappear()
        }
    }
}

internal extension View {
    func roktPageScopeAnchor(
        onScopeResolved: @escaping (String) -> Void,
        onHostControllerResolved: @escaping (String, UIViewController?) -> Void = { _, _ in },
        onVisibilityChanged: @escaping (Bool) -> Void = { _ in },
        onEndPage: @escaping (String) -> Void,
        onControllerCreated: ((RoktPageScopeAnchorViewController) -> Void)? = nil
    ) -> some View {
        background(
            RoktPageScopeAnchorContainer(
                onScopeResolved: onScopeResolved,
                onHostControllerResolved: onHostControllerResolved,
                onVisibilityChanged: onVisibilityChanged,
                onEndPage: onEndPage,
                onControllerCreated: onControllerCreated
            )
        )
    }
}
