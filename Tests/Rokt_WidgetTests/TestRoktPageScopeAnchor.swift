import Combine
import SwiftUI
import UIKit
import XCTest
@testable import Rokt_Widget

final class TestRoktPageScopeAnchor: XCTestCase {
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

    private var window: UIWindow!
    private var previousAnimationsEnabled = true

    override func setUp() {
        super.setUp()
        previousAnimationsEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        if let windowScene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: windowScene)
            window.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 812))
        }
    }

    override func tearDown() {
        window.rootViewController?.dismiss(animated: false)
        window.rootViewController = nil
        window.isHidden = true
        window = nil
        pumpRunLoop(duration: 0.05)
        UIView.setAnimationsEnabled(previousAnimationsEnabled)
        super.tearDown()
    }

    // MARK: - 1. NavigationView

    func testNavigationView_pushBackPopRepushAndStackedSameIdentifier() {
        final class NavState: ObservableObject {
            @Published var showSecond = false
            @Published var showStacked = false
        }

        struct AnchoredScreen: View {
            let label: String
            let recorder: ScopeRecorder
            let secondaryRecorder: ScopeRecorder?

            var body: some View {
                VStack {
                    Text(label)
                        .roktPageScopeAnchor(
                            onScopeResolved: recorder.recordResolved,
                            onVisibilityChanged: recorder.recordVisibility,
                            onEndPage: recorder.recordEndPage
                        )
                    if let secondaryRecorder {
                        Text("\(label)-slot-2")
                            .roktPageScopeAnchor(
                                onScopeResolved: secondaryRecorder.recordResolved,
                                onVisibilityChanged: secondaryRecorder.recordVisibility,
                                onEndPage: secondaryRecorder.recordEndPage
                            )
                    }
                }
            }
        }

        struct RootNavView: View {
            @ObservedObject var state: NavState
            let firstRecorder: ScopeRecorder
            let firstSlot2Recorder: ScopeRecorder
            let secondRecorder: ScopeRecorder
            let stackedRecorder: ScopeRecorder

            var body: some View {
                NavigationView {
                    VStack {
                        AnchoredScreen(
                            label: "Product-1",
                            recorder: firstRecorder,
                            secondaryRecorder: firstSlot2Recorder
                        )
                        NavigationLink(
                            destination: VStack {
                                AnchoredScreen(
                                    label: "Product-2",
                                    recorder: secondRecorder,
                                    secondaryRecorder: nil
                                )
                                NavigationLink(
                                    destination: AnchoredScreen(
                                        label: "Product-3",
                                        recorder: stackedRecorder,
                                        secondaryRecorder: nil
                                    ),
                                    isActive: $state.showStacked
                                ) {
                                    EmptyView()
                                }
                            },
                            isActive: $state.showSecond
                        ) {
                            EmptyView()
                        }
                    }
                }
                .navigationViewStyle(.stack)
            }
        }

        let navState = NavState()
        let firstRecorder = ScopeRecorder()
        let firstSlot2Recorder = ScopeRecorder()
        let secondRecorder = ScopeRecorder()
        let stackedRecorder = ScopeRecorder()

        presentRoot(
            UIHostingController(
                rootView: RootNavView(
                    state: navState,
                    firstRecorder: firstRecorder,
                    firstSlot2Recorder: firstSlot2Recorder,
                    secondRecorder: secondRecorder,
                    stackedRecorder: stackedRecorder
                )
            )
        )

        XCTAssertTrue(waitForCondition { firstRecorder.latestScopeId != nil && firstSlot2Recorder.latestScopeId != nil })
        let scope1 = tryUnwrap(firstRecorder.latestScopeId)
        XCTAssertEqual(firstSlot2Recorder.latestScopeId, scope1, "Multiple slots on one screen must share pageScopeId")
        XCTAssertTrue(waitForCondition { firstRecorder.visibilityEvents.last == true })

        // Push second screen (same identifier stacked: product -> product)
        navState.showSecond = true
        XCTAssertTrue(waitForCondition { secondRecorder.latestScopeId != nil })
        let scope2 = tryUnwrap(secondRecorder.latestScopeId)
        XCTAssertNotEqual(scope2, scope1, "Stacked screens must have distinct pageScopeIds")
        XCTAssertTrue(waitForCondition { firstRecorder.visibilityEvents.last == false })
        XCTAssertTrue(firstRecorder.endedIds.isEmpty, "Forward push must not end the previous screen")

        // Push third stacked screen
        navState.showStacked = true
        XCTAssertTrue(waitForCondition { stackedRecorder.latestScopeId != nil })
        let scope3 = tryUnwrap(stackedRecorder.latestScopeId)
        XCTAssertNotEqual(scope3, scope2)
        XCTAssertNotEqual(scope3, scope1)
        XCTAssertTrue(secondRecorder.endedIds.isEmpty)

        // Pop third screen back to second
        navState.showStacked = false
        XCTAssertTrue(waitForCondition { stackedRecorder.endedIds == [scope3] })
        XCTAssertTrue(waitForCondition { secondRecorder.visibilityEvents.last == true })
        XCTAssertEqual(secondRecorder.latestScopeId, scope2, "Back navigation must reuse pageScopeId")
        XCTAssertTrue(secondRecorder.endedIds.isEmpty)

        // Pop second screen back to first
        navState.showSecond = false
        XCTAssertTrue(waitForCondition { secondRecorder.endedIds == [scope2] })
        XCTAssertTrue(waitForCondition { firstRecorder.visibilityEvents.last == true })
        XCTAssertEqual(firstRecorder.latestScopeId, scope1)
        XCTAssertTrue(firstRecorder.endedIds.isEmpty)

        // Re-push second screen -> must receive a fresh pageScopeId
        let secondPriorCount = secondRecorder.resolvedIds.count
        navState.showSecond = true
        XCTAssertTrue(waitForCondition { secondRecorder.resolvedIds.count > secondPriorCount })
        let scope2Repushed = tryUnwrap(secondRecorder.latestScopeId)
        XCTAssertNotEqual(scope2Repushed, scope2, "Pop + re-push must create a fresh pageScopeId")
        XCTAssertNotEqual(scope2Repushed, scope1)
    }

    // MARK: - 2. NavigationStack (iOS 16+)

    func testNavigationStack_pushBackPopRepushAndStackedSameIdentifier() {
        guard #available(iOS 16.0, *) else { return }

        final class StackState: ObservableObject {
            @Published var path: [Int] = []
        }

        @available(iOS 16.0, *)
        struct StackRootView: View {
            @ObservedObject var state: StackState
            let rootRecorder: ScopeRecorder
            let recorderForStep: (Int) -> ScopeRecorder

            var body: some View {
                NavigationStack(path: $state.path) {
                    Text("Root")
                        .roktPageScopeAnchor(
                            onScopeResolved: rootRecorder.recordResolved,
                            onVisibilityChanged: rootRecorder.recordVisibility,
                            onEndPage: rootRecorder.recordEndPage
                        )
                        .navigationDestination(for: Int.self) { step in
                            let recorder = recorderForStep(step)
                            Text("Product-\(step)")
                                .roktPageScopeAnchor(
                                    onScopeResolved: recorder.recordResolved,
                                    onVisibilityChanged: recorder.recordVisibility,
                                    onEndPage: recorder.recordEndPage
                                )
                        }
                }
            }
        }

        let stackState = StackState()
        let rootRecorder = ScopeRecorder()
        let step1Recorder = ScopeRecorder()
        let step2Recorder = ScopeRecorder()

        presentRoot(
            UIHostingController(
                rootView: StackRootView(
                    state: stackState,
                    rootRecorder: rootRecorder,
                    recorderForStep: { $0 == 1 ? step1Recorder : step2Recorder }
                )
            )
        )

        XCTAssertTrue(waitForCondition { rootRecorder.latestScopeId != nil })
        let rootScope = tryUnwrap(rootRecorder.latestScopeId)

        // Push step 1
        stackState.path.append(1)
        XCTAssertTrue(waitForCondition { step1Recorder.latestScopeId != nil })
        let step1Scope = tryUnwrap(step1Recorder.latestScopeId)
        XCTAssertNotEqual(step1Scope, rootScope)
        XCTAssertTrue(rootRecorder.endedIds.isEmpty)

        // Push step 2 (stacked same-identifier product -> product)
        stackState.path.append(2)
        XCTAssertTrue(waitForCondition { step2Recorder.latestScopeId != nil })
        let step2Scope = tryUnwrap(step2Recorder.latestScopeId)
        XCTAssertNotEqual(step2Scope, step1Scope)
        XCTAssertNotEqual(step2Scope, rootScope)
        XCTAssertTrue(step1Recorder.endedIds.isEmpty)

        // Pop step 2 back to step 1 -> step 1 reused, step 2 ended
        stackState.path.removeLast()
        XCTAssertTrue(waitForCondition { step2Recorder.endedIds == [step2Scope] })
        XCTAssertTrue(waitForCondition { step1Recorder.visibilityEvents.last == true })
        XCTAssertEqual(step1Recorder.latestScopeId, step1Scope)
        XCTAssertTrue(step1Recorder.endedIds.isEmpty)

        // Pop step 1 back to root -> step 1 ended, root reused
        stackState.path.removeLast()
        XCTAssertTrue(waitForCondition { step1Recorder.endedIds == [step1Scope] })
        XCTAssertTrue(waitForCondition { rootRecorder.visibilityEvents.last == true })
        XCTAssertEqual(rootRecorder.latestScopeId, rootScope)
        XCTAssertTrue(rootRecorder.endedIds.isEmpty)

        // Re-push step 1 -> fresh pageScopeId
        let step1PriorCount = step1Recorder.resolvedIds.count
        stackState.path.append(1)
        XCTAssertTrue(waitForCondition { step1Recorder.resolvedIds.count > step1PriorCount })
        let step1Repushed = tryUnwrap(step1Recorder.latestScopeId)
        XCTAssertNotEqual(step1Repushed, step1Scope)
        XCTAssertNotEqual(step1Repushed, rootScope)
    }

    // MARK: - 3. TabView

    func testTabView_switchAwayAndBackReusesScopeAndTabsHaveDistinctScopes() {
        final class TabState: ObservableObject {
            @Published var selectedTab = 0
        }

        struct TabRootView: View {
            @ObservedObject var state: TabState
            let tab0Recorder: ScopeRecorder
            let tab1Recorder: ScopeRecorder

            var body: some View {
                TabView(selection: $state.selectedTab) {
                    Text("Tab 0")
                        .roktPageScopeAnchor(
                            onScopeResolved: tab0Recorder.recordResolved,
                            onVisibilityChanged: tab0Recorder.recordVisibility,
                            onEndPage: tab0Recorder.recordEndPage
                        )
                        .tabItem { Text("Zero") }
                        .tag(0)

                    Text("Tab 1")
                        .roktPageScopeAnchor(
                            onScopeResolved: tab1Recorder.recordResolved,
                            onVisibilityChanged: tab1Recorder.recordVisibility,
                            onEndPage: tab1Recorder.recordEndPage
                        )
                        .tabItem { Text("One") }
                        .tag(1)
                }
            }
        }

        let tabState = TabState()
        let tab0Recorder = ScopeRecorder()
        let tab1Recorder = ScopeRecorder()

        presentRoot(
            UIHostingController(
                rootView: TabRootView(
                    state: tabState,
                    tab0Recorder: tab0Recorder,
                    tab1Recorder: tab1Recorder
                )
            )
        )

        XCTAssertTrue(waitForCondition { tab0Recorder.latestScopeId != nil })
        let scopeTab0 = tryUnwrap(tab0Recorder.latestScopeId)
        XCTAssertTrue(waitForCondition { tab0Recorder.visibilityEvents.last == true })

        // Switch to tab 1
        tabState.selectedTab = 1
        XCTAssertTrue(waitForCondition { tab1Recorder.latestScopeId != nil })
        let scopeTab1 = tryUnwrap(tab1Recorder.latestScopeId)
        XCTAssertNotEqual(scopeTab1, scopeTab0)
        XCTAssertTrue(waitForCondition { tab0Recorder.visibilityEvents.last == false })
        XCTAssertTrue(tab0Recorder.endedIds.isEmpty, "Tab switch must not end tab 0 scope")

        // Switch back to tab 0
        tabState.selectedTab = 0
        XCTAssertTrue(waitForCondition { tab0Recorder.visibilityEvents.last == true })
        XCTAssertEqual(tab0Recorder.latestScopeId, scopeTab0, "Returning to tab 0 must reuse scope")
        XCTAssertTrue(tab0Recorder.endedIds.isEmpty)
        XCTAssertTrue(tab1Recorder.endedIds.isEmpty, "Tab switch must not end tab 1 scope")
    }

    // MARK: - 4 & 5. .sheet and .fullScreenCover

    // Modal presentation tests live in Example/Tests/RoktPageScopeAnchorModalTests.swift
    // because SPM unit tests run without a host app and cannot complete modal transitions.

    // MARK: - 6. Child UIHostingController in UIKit

    func testChildUIHostingControllerInUIKit_removeChildTriggersEndPage() {
        let parentVC = UIViewController()
        presentRoot(parentVC)

        let recorder = ScopeRecorder()
        let childHostingVC = UIHostingController(
            rootView: Text("Embedded SwiftUI")
                .roktPageScopeAnchor(
                    onScopeResolved: recorder.recordResolved,
                    onVisibilityChanged: recorder.recordVisibility,
                    onEndPage: recorder.recordEndPage
                )
        )

        parentVC.addChild(childHostingVC)
        childHostingVC.view.frame = parentVC.view.bounds
        parentVC.view.addSubview(childHostingVC.view)
        childHostingVC.didMove(toParent: parentVC)

        XCTAssertTrue(waitForCondition { recorder.latestScopeId != nil })
        let childScope = tryUnwrap(recorder.latestScopeId)

        // Remove child hosting VC while parent UIKit VC stays alive
        childHostingVC.willMove(toParent: nil)
        childHostingVC.view.removeFromSuperview()
        childHostingVC.removeFromParent()

        XCTAssertTrue(waitForCondition { recorder.endedIds == [childScope] })
    }

    func testChildUIHostingControllerInUIKit_pushAndPopParentUIKitController() {
        let rootVC = UIViewController()
        let navController = UINavigationController(rootViewController: rootVC)
        presentRoot(navController)

        let recorder = ScopeRecorder()
        let parentVC = UIViewController()
        let childHostingVC = UIHostingController(
            rootView: Text("Child SwiftUI in pushed UIKit VC")
                .roktPageScopeAnchor(
                    onScopeResolved: recorder.recordResolved,
                    onVisibilityChanged: recorder.recordVisibility,
                    onEndPage: recorder.recordEndPage
                )
        )
        parentVC.addChild(childHostingVC)
        childHostingVC.view.frame = parentVC.view.bounds
        parentVC.view.addSubview(childHostingVC.view)
        childHostingVC.didMove(toParent: parentVC)

        navController.pushViewController(parentVC, animated: false)
        XCTAssertTrue(waitForCondition { recorder.latestScopeId != nil })
        let childScope = tryUnwrap(recorder.latestScopeId)

        // Push another UIKit VC on top -> visibility false, scope NOT ended
        navController.pushViewController(UIViewController(), animated: false)
        XCTAssertTrue(waitForCondition { recorder.visibilityEvents.last == false })
        XCTAssertTrue(recorder.endedIds.isEmpty)

        // Pop back to parentVC -> visibility true, same scope reused
        navController.popViewController(animated: false)
        XCTAssertTrue(waitForCondition { recorder.visibilityEvents.last == true })
        XCTAssertEqual(recorder.latestScopeId, childScope)
        XCTAssertTrue(recorder.endedIds.isEmpty)

        // Pop parentVC -> triggers endPage once
        navController.popViewController(animated: false)
        XCTAssertTrue(waitForCondition { recorder.endedIds == [childScope] })
    }

    // MARK: - 7. Custom SwiftUI Router Inside One UIHostingController

    func testCustomSwiftUIRouterInSingleHostingController_fallbackSharesScopeWithoutCrashOrLeak() {
        final class RouterState: ObservableObject {
            @Published var route = "A"
        }

        struct CustomRouterView: View {
            @ObservedObject var state: RouterState
            let recorderA: ScopeRecorder
            let recorderB: ScopeRecorder

            var body: some View {
                if state.route == "A" {
                    Text("Route A")
                        .roktPageScopeAnchor(
                            onScopeResolved: recorderA.recordResolved,
                            onVisibilityChanged: recorderA.recordVisibility,
                            onEndPage: recorderA.recordEndPage
                        )
                } else {
                    Text("Route B")
                        .roktPageScopeAnchor(
                            onScopeResolved: recorderB.recordResolved,
                            onVisibilityChanged: recorderB.recordVisibility,
                            onEndPage: recorderB.recordEndPage
                        )
                }
            }
        }

        let routerState = RouterState()
        let recorderA = ScopeRecorder()
        let recorderB = ScopeRecorder()
        weak var weakHost: UIViewController?

        autoreleasepool {
            let host = UIHostingController(
                rootView: CustomRouterView(
                    state: routerState,
                    recorderA: recorderA,
                    recorderB: recorderB
                )
            )
            weakHost = host
            presentRoot(host)

            XCTAssertTrue(waitForCondition { recorderA.latestScopeId != nil })
            let scopeA = tryUnwrap(recorderA.latestScopeId)

            // Swap views inside the single UIHostingController
            routerState.route = "B"
            XCTAssertTrue(waitForCondition { recorderB.latestScopeId != nil })
            let scopeB = tryUnwrap(recorderB.latestScopeId)

            // Documented single-controller caveat: both routes share the enclosing host's scope
            XCTAssertEqual(scopeB, scopeA)
            XCTAssertTrue(waitForCondition { recorderB.visibilityEvents.last == true })
            XCTAssertTrue(recorderA.endedIds.isEmpty)
            XCTAssertTrue(recorderB.endedIds.isEmpty)

            // Tearing down the single hosting controller ends the shared scope cleanly
            window.rootViewController = nil
        }

        XCTAssertTrue(waitForCondition { weakHost == nil })
        let expectedScope = tryUnwrap(recorderA.latestScopeId)
        XCTAssertEqual(recorderA.endedIds + recorderB.endedIds, [expectedScope])
    }

    // MARK: - 8. Scroll-off, Redraw, Deallocation, and Idempotency

    func testScrollOffAndRedraw_doNotTriggerEndPage() {
        final class ScrollState: ObservableObject {
            @Published var isSlotMounted = true
            @Published var redrawCounter = 0
        }

        struct ScrollScreen: View {
            @ObservedObject var state: ScrollState
            let recorder: ScopeRecorder

            var body: some View {
                VStack {
                    Text("Counter \(state.redrawCounter)")
                    if state.isSlotMounted {
                        Text("Slot")
                            .roktPageScopeAnchor(
                                onScopeResolved: recorder.recordResolved,
                                onVisibilityChanged: recorder.recordVisibility,
                                onEndPage: recorder.recordEndPage
                            )
                    }
                }
            }
        }

        let state = ScrollState()
        let recorder = ScopeRecorder()
        presentRoot(UIHostingController(rootView: ScrollScreen(state: state, recorder: recorder)))

        XCTAssertTrue(waitForCondition { recorder.latestScopeId != nil })
        let originalScope = tryUnwrap(recorder.latestScopeId)

        // SwiftUI redraw must keep the same scope
        state.redrawCounter += 1
        pumpRunLoop(duration: 0.05)
        XCTAssertTrue(recorder.endedIds.isEmpty)
        XCTAssertEqual(recorder.latestScopeId, originalScope)

        // Scroll-off (unmount slot while hosting VC stays alive) must not end the page
        state.isSlotMounted = false
        XCTAssertTrue(waitForCondition { recorder.visibilityEvents.last == false })
        XCTAssertTrue(recorder.endedIds.isEmpty)

        // Scroll-back (remount slot) must reuse the exact same pageScopeId
        state.isSlotMounted = true
        XCTAssertTrue(waitForCondition { recorder.visibilityEvents.last == true })
        XCTAssertEqual(recorder.latestScopeId, originalScope)
        XCTAssertTrue(recorder.endedIds.isEmpty)
    }

    func testPoppedHostingControllerAndAnchorObjectsDeallocateCleanly() {
        let rootVC = UIViewController()
        let navController = UINavigationController(rootViewController: rootVC)
        presentRoot(navController)

        let recorder = ScopeRecorder()
        weak var weakHost: UIViewController?
        weak var weakSentinel: RoktPageScopeDeallocSentinel?
        weak var weakAnchor: RoktPageScopeAnchorViewController?

        autoreleasepool {
            let pushedHost = UIHostingController(
                rootView: Text("Dealloc target")
                    .roktPageScopeAnchor(
                        onScopeResolved: recorder.recordResolved,
                        onVisibilityChanged: recorder.recordVisibility,
                        onEndPage: recorder.recordEndPage,
                        onControllerCreated: { weakAnchor = $0 }
                    )
            )
            weakHost = pushedHost
            navController.pushViewController(pushedHost, animated: false)

            XCTAssertTrue(waitForCondition { recorder.latestScopeId != nil })
            weakSentinel = RoktPageScopeDeallocSentinel.existingSentinel(for: pushedHost)
            XCTAssertNotNil(weakSentinel)
            XCTAssertNotNil(weakAnchor)

            navController.popViewController(animated: false)
            let popScopeId = tryUnwrap(recorder.latestScopeId)
            XCTAssertTrue(
                waitForCondition { recorder.endedIds == [popScopeId] },
                "Popping a still-retained host must trigger endPage before deallocation"
            )
        }

        let scopeId = tryUnwrap(recorder.latestScopeId)
        XCTAssertTrue(waitForCondition { weakHost == nil && weakSentinel == nil && weakAnchor == nil })
        XCTAssertEqual(recorder.endedIds, [scopeId], "endPage must fire strictly once across pop and deallocation")
    }

    func testDeferredEndCheckFiresAfterAnchorDismantledAndDeallocated() {
        let parentVC = UIViewController()
        let childHost = UIHostingController(rootView: EmptyView())
        presentRoot(parentVC)

        parentVC.addChild(childHost)
        parentVC.view.addSubview(childHost.view)
        childHost.didMove(toParent: parentVC)

        var resolvedScopeId: String?
        var endedIds: [String] = []
        weak var weakAnchor: RoktPageScopeAnchorViewController?

        autoreleasepool {
            let anchor = RoktPageScopeAnchorViewController()
            weakAnchor = anchor
            anchor.onScopeResolved = { resolvedScopeId = $0 }
            anchor.onEndPage = { endedIds.append($0) }
            childHost.addChild(anchor)
            childHost.view.addSubview(anchor.view)
            anchor.didMove(toParent: childHost)
            anchor.viewDidAppear(false)
            XCTAssertTrue(anchor.resolvedHostController === childHost)

            // Dismantle and deallocate the anchor while the host is still attached, then detach
            // the host before the deferred main-queue check runs.
            anchor.handleDismantle()
            anchor.willMove(toParent: nil)
            anchor.view.removeFromSuperview()
            anchor.removeFromParent()
        }

        XCTAssertNil(weakAnchor, "Anchor must be deallocated before deferred end check runs")
        let scopeId = tryUnwrap(resolvedScopeId)
        XCTAssertTrue(endedIds.isEmpty)

        childHost.willMove(toParent: nil)
        childHost.view.removeFromSuperview()
        childHost.removeFromParent()

        XCTAssertTrue(
            waitForCondition { endedIds == [scopeId] },
            "Deferred end check must still fire endPage after anchor deallocation"
        )
    }

    func testSentinelEndPageIsIdempotent() {
        var ended: [String] = []
        autoreleasepool {
            let sentinel = RoktPageScopeDeallocSentinel(pageScopeId: "scope-idempotent")
            sentinel.registerEndHandler { ended.append($0) }
            sentinel.endIfNeeded()
            sentinel.endIfNeeded()
        }
        XCTAssertEqual(ended, ["scope-idempotent"])
    }

    // MARK: - Helpers

    private func presentRoot(_ viewController: UIViewController) {
        window.rootViewController = viewController
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        pumpRunLoop(duration: 0.05)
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
