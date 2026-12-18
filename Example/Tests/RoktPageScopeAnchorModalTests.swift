import Combine
import SwiftUI
import UIKit
import XCTest
@testable import Rokt_Widget

final class RoktPageScopeAnchorModalTests: XCTestCase {
    private final class ScopeRecorder {
        var resolvedIds: [String] = []
        var visibilityEvents: [Bool] = []
        var endedIds: [String] = []

        var latestScopeId: String? {
            resolvedIds.last
        }

        func recordResolved(_ id: String) {
            resolvedIds.append(id)
        }

        func recordVisibility(_ visible: Bool) {
            visibilityEvents.append(visible)
        }

        func recordEndPage(_ id: String) {
            endedIds.append(id)
        }
    }

    private final class ModalState: ObservableObject {
        @Published var isPresented = false
    }

    private struct SheetRootView: View {
        @ObservedObject var state: ModalState
        let rootRecorder: ScopeRecorder
        let sheetRecorder: ScopeRecorder
        let onSheetControllerCreated: (RoktPageScopeAnchorViewController) -> Void

        var body: some View {
            Text("Root")
                .roktPageScopeAnchor(
                    onScopeResolved: rootRecorder.recordResolved,
                    onVisibilityChanged: rootRecorder.recordVisibility,
                    onEndPage: rootRecorder.recordEndPage
                )
                .sheet(isPresented: $state.isPresented) {
                    Text("Sheet")
                        .roktPageScopeAnchor(
                            onScopeResolved: sheetRecorder.recordResolved,
                            onVisibilityChanged: sheetRecorder.recordVisibility,
                            onEndPage: sheetRecorder.recordEndPage,
                            onControllerCreated: onSheetControllerCreated
                        )
                }
        }
    }

    private struct FullScreenCoverRootView: View {
        @ObservedObject var state: ModalState
        let rootRecorder: ScopeRecorder
        let coverRecorder: ScopeRecorder
        let onCoverControllerCreated: (RoktPageScopeAnchorViewController) -> Void

        var body: some View {
            Text("Root")
                .roktPageScopeAnchor(
                    onScopeResolved: rootRecorder.recordResolved,
                    onVisibilityChanged: rootRecorder.recordVisibility,
                    onEndPage: rootRecorder.recordEndPage
                )
                .fullScreenCover(isPresented: $state.isPresented) {
                    Text("Cover")
                        .roktPageScopeAnchor(
                            onScopeResolved: coverRecorder.recordResolved,
                            onVisibilityChanged: coverRecorder.recordVisibility,
                            onEndPage: coverRecorder.recordEndPage,
                            onControllerCreated: onCoverControllerCreated
                        )
                }
        }
    }

    private var window: UIWindow?
    private var originalRootViewController: UIViewController?
    private var previousAnimationsEnabled = true

    override func setUp() {
        super.setUp()
        previousAnimationsEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        window = windows.first(where: \.isKeyWindow) ?? windows.first
        originalRootViewController = window?.rootViewController
        dismissAnyPresentedController(on: originalRootViewController)
        window?.rootViewController = nil
        pumpRunLoop(duration: 0.2)
    }

    override func tearDown() {
        dismissAnyPresentedController(on: window?.rootViewController)
        window?.rootViewController = originalRootViewController
        window?.makeKeyAndVisible()
        originalRootViewController = nil
        window = nil
        pumpRunLoop(duration: 0.05)
        UIView.setAnimationsEnabled(previousAnimationsEnabled)
        super.tearDown()
    }

    // MARK: - 4. .sheet

    func testSheet_presentDismissEndsPageAndRepresentGetsFreshScope() throws {
        let hostWindow = try XCTUnwrap(window, "Example host app must provide a live UIWindow")
        let modalState = ModalState()
        let rootRecorder = ScopeRecorder()
        let sheetRecorder = ScopeRecorder()
        weak var sheetAnchor: RoktPageScopeAnchorViewController?
        var sheetDidAppearCount = 0

        let rootHost = UIHostingController(
            rootView: SheetRootView(
                state: modalState,
                rootRecorder: rootRecorder,
                sheetRecorder: sheetRecorder,
                onSheetControllerCreated: { controller in
                    sheetAnchor = controller
                    controller.onViewDidAppear = {
                        sheetDidAppearCount += 1
                    }
                }
            )
        )
        presentRoot(rootHost, in: hostWindow)

        XCTAssertTrue(
            waitForRootReady(on: rootHost, in: hostWindow, recorder: rootRecorder),
            modalDiagnostic(
                label: "sheetRoot",
                window: hostWindow,
                presenter: rootHost,
                anchor: nil,
                didAppearCount: 0,
                recorder: rootRecorder
            )
        )
        let rootScope = tryUnwrap(rootRecorder.latestScopeId)

        // Present SwiftUI .sheet
        dismissAnyPresentedController(on: rootHost)
        modalState.isPresented = true
        let resolved1 = waitForCondition {
            sheetRecorder.latestScopeId != nil
                && sheetRecorder.visibilityEvents.last == true
                && sheetDidAppearCount >= 1
        }
        XCTAssertTrue(
            resolved1,
            modalDiagnostic(
                label: "sheet1",
                window: hostWindow,
                presenter: rootHost,
                anchor: sheetAnchor,
                didAppearCount: sheetDidAppearCount,
                recorder: sheetRecorder
            )
        )
        let sheetScope1 = tryUnwrap(sheetRecorder.latestScopeId)
        XCTAssertNotEqual(sheetScope1, rootScope)
        let modalHost1 = try XCTUnwrap(sheetAnchor?.resolvedHostController, "Sheet must resolve a modal hosting controller")
        XCTAssertFalse(modalHost1 === rootHost, "Sheet must resolve its modal hosting controller, not root")
        XCTAssertTrue(
            modalHost1 === rootHost.presentedViewController || modalHost1.presentingViewController === rootHost,
            "Sheet anchor must bind to the presented modal hosting controller"
        )
        XCTAssertGreaterThanOrEqual(sheetDidAppearCount, 1, "Anchor viewDidAppear must fire inside presented sheet")

        // Dismiss sheet -> triggers endPage once
        modalState.isPresented = false
        XCTAssertTrue(
            waitForCondition { sheetRecorder.endedIds == [sheetScope1] && rootHost.presentedViewController == nil },
            modalDiagnostic(
                label: "sheetDismiss1",
                window: hostWindow,
                presenter: rootHost,
                anchor: sheetAnchor,
                didAppearCount: sheetDidAppearCount,
                recorder: sheetRecorder
            )
        )
        XCTAssertEqual(sheetRecorder.visibilityEvents.last, false)
        XCTAssertTrue(rootRecorder.endedIds.isEmpty)

        // Re-present sheet -> fresh pageScopeId
        let sheetPriorCount = sheetRecorder.resolvedIds.count
        let priorDidAppearCount = sheetDidAppearCount
        modalState.isPresented = true
        let resolved2 = waitForCondition {
            sheetRecorder.resolvedIds.count > sheetPriorCount
                && sheetRecorder.visibilityEvents.last == true
                && sheetDidAppearCount > priorDidAppearCount
        }
        XCTAssertTrue(
            resolved2,
            modalDiagnostic(
                label: "sheet2",
                window: hostWindow,
                presenter: rootHost,
                anchor: sheetAnchor,
                didAppearCount: sheetDidAppearCount,
                recorder: sheetRecorder
            )
        )
        let sheetScope2 = tryUnwrap(sheetRecorder.latestScopeId)
        XCTAssertNotEqual(sheetScope2, sheetScope1)
        XCTAssertNotEqual(sheetScope2, rootScope)
        let modalHost2 = try XCTUnwrap(sheetAnchor?.resolvedHostController, "Re-presented sheet must resolve modal host")
        XCTAssertFalse(modalHost2 === rootHost, "Re-presented sheet must resolve its modal hosting controller, not root")
        XCTAssertGreaterThan(sheetDidAppearCount, priorDidAppearCount)

        modalState.isPresented = false
        XCTAssertTrue(
            waitForCondition {
                sheetRecorder.endedIds == [sheetScope1, sheetScope2] && rootHost.presentedViewController == nil
            }
        )
    }

    // MARK: - 5. .fullScreenCover

    func testFullScreenCover_presentDismissEndsPageAndRepresentGetsFreshScope() throws {
        let hostWindow = try XCTUnwrap(window, "Example host app must provide a live UIWindow")
        let modalState = ModalState()
        let rootRecorder = ScopeRecorder()
        let coverRecorder = ScopeRecorder()
        weak var coverAnchor: RoktPageScopeAnchorViewController?
        var coverDidAppearCount = 0

        let rootHost = UIHostingController(
            rootView: FullScreenCoverRootView(
                state: modalState,
                rootRecorder: rootRecorder,
                coverRecorder: coverRecorder,
                onCoverControllerCreated: { controller in
                    coverAnchor = controller
                    controller.onViewDidAppear = {
                        coverDidAppearCount += 1
                    }
                }
            )
        )
        presentRoot(rootHost, in: hostWindow)

        XCTAssertTrue(
            waitForRootReady(on: rootHost, in: hostWindow, recorder: rootRecorder),
            modalDiagnostic(
                label: "coverRoot",
                window: hostWindow,
                presenter: rootHost,
                anchor: nil,
                didAppearCount: 0,
                recorder: rootRecorder
            )
        )
        let rootScope = tryUnwrap(rootRecorder.latestScopeId)

        // Present SwiftUI .fullScreenCover
        dismissAnyPresentedController(on: rootHost)
        modalState.isPresented = true
        let resolved1 = waitForCondition {
            coverRecorder.latestScopeId != nil
                && coverRecorder.visibilityEvents.last == true
                && coverDidAppearCount >= 1
        }
        XCTAssertTrue(
            resolved1,
            modalDiagnostic(
                label: "cover1",
                window: hostWindow,
                presenter: rootHost,
                anchor: coverAnchor,
                didAppearCount: coverDidAppearCount,
                recorder: coverRecorder
            )
        )
        let coverScope1 = tryUnwrap(coverRecorder.latestScopeId)
        XCTAssertNotEqual(coverScope1, rootScope)
        let modalHost1 = try XCTUnwrap(
            coverAnchor?.resolvedHostController,
            "fullScreenCover must resolve a modal hosting controller"
        )
        XCTAssertFalse(modalHost1 === rootHost, "fullScreenCover must resolve its modal hosting controller, not root")
        XCTAssertTrue(
            modalHost1 === rootHost.presentedViewController || modalHost1.presentingViewController === rootHost,
            "fullScreenCover anchor must bind to the presented modal hosting controller"
        )
        XCTAssertGreaterThanOrEqual(
            coverDidAppearCount,
            1,
            "Anchor viewDidAppear must fire inside presented fullScreenCover"
        )

        // Dismiss fullScreenCover -> triggers endPage once
        modalState.isPresented = false
        XCTAssertTrue(
            waitForCondition { coverRecorder.endedIds == [coverScope1] && rootHost.presentedViewController == nil },
            modalDiagnostic(
                label: "coverDismiss1",
                window: hostWindow,
                presenter: rootHost,
                anchor: coverAnchor,
                didAppearCount: coverDidAppearCount,
                recorder: coverRecorder
            )
        )
        XCTAssertEqual(coverRecorder.visibilityEvents.last, false)
        XCTAssertTrue(rootRecorder.endedIds.isEmpty)

        // Re-present fullScreenCover -> fresh pageScopeId
        let coverPriorCount = coverRecorder.resolvedIds.count
        let priorDidAppearCount = coverDidAppearCount
        modalState.isPresented = true
        let resolved2 = waitForCondition {
            coverRecorder.resolvedIds.count > coverPriorCount
                && coverRecorder.visibilityEvents.last == true
                && coverDidAppearCount > priorDidAppearCount
        }
        XCTAssertTrue(
            resolved2,
            modalDiagnostic(
                label: "cover2",
                window: hostWindow,
                presenter: rootHost,
                anchor: coverAnchor,
                didAppearCount: coverDidAppearCount,
                recorder: coverRecorder
            )
        )
        let coverScope2 = tryUnwrap(coverRecorder.latestScopeId)
        XCTAssertNotEqual(coverScope2, coverScope1)
        XCTAssertNotEqual(coverScope2, rootScope)
        let modalHost2 = try XCTUnwrap(coverAnchor?.resolvedHostController, "Re-presented cover must resolve modal host")
        XCTAssertFalse(modalHost2 === rootHost, "Re-presented cover must resolve its modal hosting controller, not root")
        XCTAssertGreaterThan(coverDidAppearCount, priorDidAppearCount)

        modalState.isPresented = false
        XCTAssertTrue(
            waitForCondition {
                coverRecorder.endedIds == [coverScope1, coverScope2] && rootHost.presentedViewController == nil
            }
        )
    }

    // MARK: - Helpers

    private func presentRoot(_ viewController: UIViewController, in hostWindow: UIWindow) {
        hostWindow.rootViewController = viewController
        hostWindow.makeKeyAndVisible()
        hostWindow.layoutIfNeeded()
        _ = waitForCondition(timeout: 2.0) {
            viewController.viewIfLoaded?.window != nil
        }
        pumpRunLoop(duration: 0.05)
        dismissAnyPresentedController(on: viewController)
    }

    private func waitForRootReady(
        on rootHost: UIViewController,
        in hostWindow: UIWindow,
        recorder: ScopeRecorder
    ) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 5.0
        return waitForCondition(timeout: 5.0) {
            if rootHost.presentedViewController != nil {
                let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
                if remaining > 0 {
                    dismissAnyPresentedController(on: rootHost, timeout: min(2.0, remaining))
                }
                if recorder.visibilityEvents.last != true {
                    hostWindow.rootViewController = nil
                    hostWindow.layoutIfNeeded()
                    hostWindow.rootViewController = rootHost
                    hostWindow.makeKeyAndVisible()
                    hostWindow.layoutIfNeeded()
                }
            }
            return recorder.latestScopeId != nil
                && recorder.visibilityEvents.last == true
                && rootHost.presentedViewController == nil
        }
    }

    private func dismissAnyPresentedController(
        on presenter: UIViewController?,
        timeout: TimeInterval = 2.0
    ) {
        guard let presenter, timeout > 0 else { return }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            guard let presented = presenter.presentedViewController else { return }
            if presented.isBeingPresented || presented.isBeingDismissed
                || presenter.transitionCoordinator != nil
                || presented.transitionCoordinator != nil {
                pumpRunLoop(duration: 0.02)
                continue
            }
            var dismissed = false
            presenter.dismiss(animated: false) {
                dismissed = true
            }
            let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
            _ = waitForCondition(timeout: remaining) {
                dismissed && presenter.presentedViewController == nil && presenter.transitionCoordinator == nil
            }
            pumpRunLoop(duration: 0.05)
        }
    }

    private func modalDiagnostic(
        label: String,
        window: UIWindow,
        presenter: UIViewController,
        anchor: RoktPageScopeAnchorViewController?,
        didAppearCount: Int,
        recorder: ScopeRecorder
    ) -> String {
        let presented = presenter.presentedViewController
        let anchorView = anchor?.viewIfLoaded
        return [
            "\(label): isKeyWindow=\(window.isKeyWindow)",
            "hasWindowScene=\(window.windowScene != nil)",
            "presentedVC=\(String(describing: presented))",
            "anchorCreated=\(anchor != nil)",
            "anchorDidAppearCount=\(didAppearCount)",
            "anchorInWindow=\(anchorView?.window != nil)",
            "anchorParent=\(String(describing: anchor?.parent))",
            "resolvedHost=\(String(describing: anchor?.resolvedHostController))",
            "scopeId=\(String(describing: recorder.latestScopeId))",
            "visibility=\(recorder.visibilityEvents)",
            "endedIds=\(recorder.endedIds)"
        ].joined(separator: ", ")
    }

    private func waitForCondition(timeout: TimeInterval = 5.0, condition: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if condition() {
                return true
            }
            pumpRunLoop(duration: 0.02)
        }
        return condition()
    }

    private func pumpRunLoop(duration: TimeInterval) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: duration))
    }

    private func tryUnwrap(_ value: String?, file: StaticString = #filePath, line: UInt = #line) -> String {
        guard let value else {
            XCTFail("Expected non-nil pageScopeId", file: file, line: line)
            return ""
        }
        return value
    }
}
