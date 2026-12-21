import Foundation
import RoktContracts
import SwiftUI
import UIKit
import XCTest
@testable import Rokt_Widget
@testable internal import RoktUXHelper

@MainActor
final class TestPlacementPageStore: XCTestCase {
    private struct PendingOffersRequest {
        let url: URL
        let parameters: RoktHTTPParameters?
        let completionQueue: DispatchQueue
        let completionHandler: ((RoktHTTPRequestResult) -> Void)?

        func complete(statusCode: Int, data: Data?, error: Error? = nil) {
            let result = RoktHTTPRequestResult(
                httpURLResponse: HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: nil,
                    headerFields: nil
                ),
                responseData: data,
                responseError: error,
                jsonSerialisedResponseData: .success(NSNull())
            )
            completionQueue.async {
                completionHandler?(result)
            }
        }
    }

    private final class ControlledOffersHTTPClient: HTTPClientAdapter {
        private let lock = NSLock()
        private var pendingRequests: [PendingOffersRequest] = []
        private var waiters: [(count: Int, handler: () -> Void)] = []

        var requestCount: Int {
            lock.withLock { pendingRequests.count }
        }

        func request(at index: Int) -> PendingOffersRequest {
            lock.withLock { pendingRequests[index] }
        }

        func onRequestCount(_ count: Int, perform handler: @escaping () -> Void) {
            let shouldFireNow: Bool = lock.withLock {
                if pendingRequests.count >= count {
                    return true
                }
                waiters.append((count: count, handler: handler))
                return false
            }
            if shouldFireNow {
                handler()
            }
        }

        func updateTimeout(timeout: Double) {}

        @discardableResult
        func startRequestWith(
            urlAddress: String,
            method: RoktHTTPMethod,
            parameters: RoktHTTPParameters?,
            parameterArray: RoktHTTPParameterArray?,
            headers: RoktHTTPHeaders?,
            onRequestStart: (() -> Void)?,
            requestTimeout: TimeInterval?,
            completionQueue: DispatchQueue,
            completionHandler: ((RoktHTTPRequestResult) -> Void)?
        ) -> URLRequest? {
            onRequestStart?()
            let url = URL(string: urlAddress) ?? URL(string: Environment.Prod.gatewayBaseURL)!
            let pending = PendingOffersRequest(
                url: url,
                parameters: parameters,
                completionQueue: completionQueue,
                completionHandler: completionHandler
            )
            let matchedHandlers: [() -> Void] = lock.withLock {
                pendingRequests.append(pending)
                let currentCount = pendingRequests.count
                var ready: [() -> Void] = []
                waiters.removeAll { waiter in
                    if currentCount >= waiter.count {
                        ready.append(waiter.handler)
                        return true
                    }
                    return false
                }
                return ready
            }
            matchedHandlers.forEach { $0() }
            return nil
        }

        func downloadFile(
            source urlAddress: String,
            destinationURL: URL,
            options: [RoktDownloadOptions],
            parameters: RoktHTTPParameters?,
            headers: RoktHTTPHeaders?,
            requestTimeout: TimeInterval?,
            completionQueue: DispatchQueue,
            completionHandler: ((RoktDownloadResult) -> Void)?
        ) {}
    }

    private final class StubInitHTTPClient: HTTPClientAdapter {
        private let data: Data

        init(data: Data) {
            self.data = data
        }

        func updateTimeout(timeout: Double) {}

        @discardableResult
        func startRequestWith(
            urlAddress: String,
            method: RoktHTTPMethod,
            parameters: RoktHTTPParameters?,
            parameterArray: RoktHTTPParameterArray?,
            headers: RoktHTTPHeaders?,
            onRequestStart: (() -> Void)?,
            requestTimeout: TimeInterval?,
            completionQueue: DispatchQueue,
            completionHandler: ((RoktHTTPRequestResult) -> Void)?
        ) -> URLRequest? {
            onRequestStart?()
            let url = URL(string: urlAddress) ?? URL(string: Environment.Prod.gatewayBaseURL)!
            let result = RoktHTTPRequestResult(
                httpURLResponse: HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                ),
                responseData: data,
                responseError: nil,
                jsonSerialisedResponseData: .success(NSNull())
            )
            completionQueue.async {
                completionHandler?(result)
            }
            return nil
        }

        func downloadFile(
            source urlAddress: String,
            destinationURL: URL,
            options: [RoktDownloadOptions],
            parameters: RoktHTTPParameters?,
            headers: RoktHTTPHeaders?,
            requestTimeout: TimeInterval?,
            completionQueue: DispatchQueue,
            completionHandler: ((RoktDownloadResult) -> Void)?
        ) {}
    }

    private final class RecordingSlotTarget: SlotRenderTarget {
        private(set) var isRendered = false
        private(set) var renderCount = 0
        private(set) var clearCount = 0

        func renderEmbeddedView(_ view: AnyView) {
            isRendered = true
            renderCount += 1
        }

        func clearEmbeddedView() {
            isRendered = false
            clearCount += 1
        }
    }

    private var savedImplementation: RoktInternalImplementation?
    private var activeWindow: UIWindow?

    override func setUp() {
        super.setUp()
        savedImplementation = Rokt.shared.roktImplementation
        ExperienceCacheManager.clearCache()
    }

    override func tearDown() {
        activeWindow?.isHidden = true
        activeWindow?.rootViewController = nil
        activeWindow = nil
        ExperienceCacheManager.clearCache()
        if let savedImplementation {
            Rokt.shared.roktImplementation = savedImplementation
        }
        savedImplementation = nil
        super.tearDown()
    }

    private func waitForCondition(
        _ condition: () -> Bool,
        timeout: TimeInterval = 5.0
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private func makeRealImplementation(
        tagId: String = "tag-store-test",
        cacheEnabled: Bool = false,
        httpClient: ControlledOffersHTTPClient,
        linkHandler: LinkHandler = LinkHandler()
    ) -> RoktInternalImplementation {
        let impl = RoktInternalImplementation(linkHandler: linkHandler)
        impl.diagnosticsSender = { _, _, _ in }
        impl.makeTxnInitServiceOverride = { requestedTagId, _ in
            let initBody = Data(
                """
                {
                  "session_id": "sess-\(requestedTagId)",
                  "session_token": { "token": "jwt", "expires_at": 32503680000000 },
                  "feature_flags": {
                    "rokt-tracking-status": true,
                    "mobile-sdk-use-sdk-cache": \(cacheEnabled ? "true" : "false")
                  },
                  "fonts": []
                }
                """.utf8
            )
            return TxnInitService(
                environment: .Prod,
                accountId: requestedTagId,
                sdkVersion: "5.7.0",
                layoutSchemaVersion: "1.0",
                httpClient: StubInitHTTPClient(data: initBody)
            )
        }
        impl.makeOffersServiceOverride = { requestedTagId in
            OffersService(
                environment: .Prod,
                accountId: requestedTagId,
                sdkVersion: "5.7.0",
                layoutSchemaVersion: "2.8",
                sessionManager: TxnSessionManager(),
                httpClient: httpClient,
                maxRetries: 0,
                sleep: { _ in },
                triggeredEvents: { [] },
                captureEvents: { _ in }
            )
        }
        impl.initWith(roktTagId: tagId, mParticleKitDetails: nil)
        waitForCondition { impl.isInitialized }
        XCTAssertTrue(impl.isInitialized)
        Rokt.shared.roktImplementation = impl
        return impl
    }

    private func baseRenderFixture() throws -> [String: Any] {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "offers_render_shoppable", withExtension: "json"),
            "offers_render_shoppable.json missing from the test bundle"
        )
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func makeEmbeddedPlugin(
        from template: [String: Any],
        id: String,
        selector: String?
    ) throws -> [String: Any] {
        var wrapper = template
        var plugin = try XCTUnwrap(wrapper["plugin"] as? [String: Any])
        plugin["id"] = id
        if let selector {
            plugin["target_element_selector"] = selector
        } else {
            plugin.removeValue(forKey: "target_element_selector")
        }
        wrapper["plugin"] = plugin
        return wrapper
    }

    private func makeBottomSheetPlugin(
        from template: [String: Any],
        id: String
    ) throws -> [String: Any] {
        var wrapper = template
        var plugin = try XCTUnwrap(wrapper["plugin"] as? [String: Any])
        plugin["id"] = id
        plugin.removeValue(forKey: "target_element_selector")
        var config = try XCTUnwrap(plugin["config"] as? [String: Any])
        let schema = try XCTUnwrap(config["outer_layout_schema"] as? String)
        let target = #"{"type":"Column","node":{"styles":{"elements":{"#
        let replacement = [
            #"{"type":"BottomSheet","node":{"#,
            #""allowBackdropToClose":true,"styles":{"elements":{"#,
            #""wrapper":[{"default":{"background":{"backgroundColor":{"#,
            ##""light":"#aa000000","dark":"#aaffffff"}}}}],"##
        ].joined()
        XCTAssertTrue(schema.contains(target))
        config["outer_layout_schema"] = schema.replacingOccurrences(of: target, with: replacement)
        plugin["config"] = config
        wrapper["plugin"] = plugin
        return wrapper
    }

    private func encodeFixture(
        base: [String: Any],
        plugins: [[String: Any]]
    ) throws -> Data {
        var root = base
        root["plugins"] = plugins
        return try JSONSerialization.data(withJSONObject: root)
    }

    private func makeEmbeddedFixture(selectors: [(id: String, selector: String?)]) throws -> Data {
        let base = try baseRenderFixture()
        let templatePlugins = try XCTUnwrap(base["plugins"] as? [[String: Any]])
        let template = try XCTUnwrap(templatePlugins.first)
        let built = try selectors.map { item in
            try makeEmbeddedPlugin(from: template, id: item.id, selector: item.selector)
        }
        return try encodeFixture(base: base, plugins: built)
    }

    private func makeBottomSheetFixture(id: String = "sheet-plugin") throws -> Data {
        let base = try baseRenderFixture()
        let templatePlugins = try XCTUnwrap(base["plugins"] as? [[String: Any]])
        let template = try XCTUnwrap(templatePlugins.first)
        let sheet = try makeBottomSheetPlugin(from: template, id: id)
        return try encodeFixture(base: base, plugins: [sheet])
    }

    // MARK: - Required PR 2a Tests

    func testTwoSdkTriggeredSlotsSameIdentifierMakeSingleRequestAndRenderCaseInsensitiveLocations() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let fixture = try makeEmbeddedFixture(selectors: [
            (id: "plugin-top", selector: "TopBanner"),
            (id: "plugin-top-dup", selector: "TopBanner"),
            (id: "plugin-bottom", selector: "BottomCard")
        ])

        let topTarget = RecordingSlotTarget()
        let bottomTarget = RecordingSlotTarget()
        let untrimmedTarget = RecordingSlotTarget()

        let reqStarted = expectation(description: "Single offers request started")
        httpClient.onRequestCount(1) { reqStarted.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-1", slotId: "slot-top", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "slot-top",
            pageScopeId: "page-1",
            identifier: "CheckoutConfirmation",
            location: "topbanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: topTarget
        ))
        store.attachSlot(PlacementSlotRegistration(
            slotId: "slot-bottom",
            pageScopeId: "page-1",
            identifier: "CheckoutConfirmation",
            location: "BOTTOMCARD",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: bottomTarget
        ))
        store.attachSlot(PlacementSlotRegistration(
            slotId: "slot-padded",
            pageScopeId: "page-1",
            identifier: "CheckoutConfirmation",
            location: " TopBanner ",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: untrimmedTarget
        ))

        wait(for: [reqStarted], timeout: 5.0)
        XCTAssertEqual(httpClient.requestCount, 1)

        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { topTarget.isRendered && bottomTarget.isRendered }

        XCTAssertEqual(httpClient.requestCount, 1)
        XCTAssertTrue(topTarget.isRendered)
        XCTAssertEqual(topTarget.renderCount, 1, "Single-bind guard must ignore duplicate selector plugin")
        XCTAssertTrue(bottomTarget.isRendered)
        XCTAssertEqual(bottomTarget.renderCount, 1)
        XCTAssertFalse(untrimmedTarget.isRendered, "Location matching must not trim whitespace")
    }

    func testOverlaysLaunchOncePerPageAndHoldPendingWhileOwningHostIsNotVisible() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let sheetFixture = try makeBottomSheetFixture(id: "overlay-1")

        var launchedKeys: [PlacementPageKey] = []
        store.onOverlayLaunchedForTesting = { key, _ in
            launchedKeys.append(key)
        }

        // Case 1: Covered host holds overlay pending until visible, then launches once for two slots.
        let keyA = PlacementPageKey(pageScopeId: "page-A", identifier: "CheckoutOverlay")
        let targetA1 = RecordingSlotTarget()
        let targetA2 = RecordingSlotTarget()

        let req1Started = expectation(description: "Overlay request A started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-A", slotId: "a1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "a1",
            pageScopeId: "page-A",
            identifier: "CheckoutOverlay",
            location: "Slot1",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetA1
        ))
        store.attachSlot(PlacementSlotRegistration(
            slotId: "a2",
            pageScopeId: "page-A",
            identifier: "CheckoutOverlay",
            location: "Slot2",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetA2
        ))

        wait(for: [req1Started], timeout: 5.0)
        XCTAssertEqual(httpClient.requestCount, 1)

        // Screen B covers screen A before response arrives.
        store.setSlotVisibility(pageScopeId: "page-A", slotId: "a1", isVisible: false)
        httpClient.request(at: 0).complete(statusCode: 200, data: sheetFixture)
        waitForCondition { store.hasPendingOverlay(for: keyA) }

        XCTAssertTrue(store.hasPendingOverlay(for: keyA))
        XCTAssertFalse(store.overlaysLaunched(for: keyA))
        XCTAssertTrue(launchedKeys.isEmpty)

        // Return to screen A: overlay launches once even when both slots report visible.
        store.setSlotVisibility(pageScopeId: "page-A", slotId: "a1", isVisible: true)
        store.setSlotVisibility(pageScopeId: "page-A", slotId: "a2", isVisible: true)

        XCTAssertFalse(store.hasPendingOverlay(for: keyA))
        XCTAssertTrue(store.overlaysLaunched(for: keyA))
        XCTAssertEqual(launchedKeys, [keyA])

        // Case 2: Ending page while overlay is pending discards it without launching.
        let keyB = PlacementPageKey(pageScopeId: "page-B", identifier: "CheckoutOverlay")
        let targetB = RecordingSlotTarget()
        let req2Started = expectation(description: "Overlay request B started")
        httpClient.onRequestCount(2) { req2Started.fulfill() }

        store.attachSlot(PlacementSlotRegistration(
            slotId: "b1",
            pageScopeId: "page-B",
            identifier: "CheckoutOverlay",
            location: "Slot1",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetB
        ))
        wait(for: [req2Started], timeout: 5.0)

        httpClient.request(at: 1).complete(statusCode: 200, data: sheetFixture)
        waitForCondition { store.hasPendingOverlay(for: keyB) }
        XCTAssertTrue(store.hasPendingOverlay(for: keyB))

        store.endPage(pageScopeId: "page-B")
        store.setSlotVisibility(pageScopeId: "page-B", slotId: "b1", isVisible: true)
        XCTAssertFalse(store.hasActiveEntry(for: keyB))
        XCTAssertEqual(launchedKeys, [keyA])
    }

    func testPlaceholderSelectPlacementsKeepsGlobalIsExecutingGate() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let fixture = try makeEmbeddedFixture(selectors: [(id: "p1", selector: "TopBanner")])

        let req1Started = expectation(description: "First selectPlacements request started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }

        impl.execute(
            viewName: "LegacyScreen",
            attributes: [:],
            placements: nil,
            config: nil
        )
        wait(for: [req1Started], timeout: 5.0)
        XCTAssertEqual(httpClient.requestCount, 1)

        // Concurrent placeholder selectPlacements must still be rejected by global isExecuting.
        var secondFailureReceived = false
        impl.execute(
            viewName: "LegacyScreen2",
            attributes: [:],
            placements: nil,
            config: nil,
            onRoktEvent: { event in
                if event is RoktEvent.PlacementFailure {
                    secondFailureReceived = true
                }
            }
        )
        XCTAssertTrue(secondFailureReceived)
        XCTAssertEqual(httpClient.requestCount, 1)

        // SwiftUI PlacementPageStore runs independently per (pageScopeId, identifier).
        let req2Started = expectation(description: "SwiftUI store request started while placeholder executes")
        httpClient.onRequestCount(2) { req2Started.fulfill() }
        let slotTarget = RecordingSlotTarget()
        store.setSlotVisibility(pageScopeId: "swiftui-page", slotId: "s1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s1",
            pageScopeId: "swiftui-page",
            identifier: "SwiftUIScreen",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: slotTarget
        ))

        wait(for: [req2Started], timeout: 5.0)
        XCTAssertEqual(httpClient.requestCount, 2)

        httpClient.request(at: 1).complete(statusCode: 200, data: fixture)
        waitForCondition { slotTarget.isRendered }
        XCTAssertTrue(slotTarget.isRendered)

        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
    }

    func testLazyScrollOffAndBackNavigationReuseSliceWhilePoppedHostEndsPage() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let fixture = try makeEmbeddedFixture(selectors: [(id: "p-top", selector: "TopBanner")])

        let req1Started = expectation(description: "Screen A request started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }

        let targetA = RecordingSlotTarget()
        let screenAController = UIHostingController(rootView: Text("Screen A"))
        let navController = UINavigationController(rootViewController: screenAController)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = navController
        window.makeKeyAndVisible()
        activeWindow = window

        let sentinelA = RoktPageScopeDeallocSentinel.sentinel(for: screenAController)
        sentinelA.registerEndHandler { scopeId in
            Task { @MainActor in
                store.endPage(pageScopeId: scopeId)
            }
        }
        let scopeA = sentinelA.pageScopeId

        store.setSlotVisibility(pageScopeId: scopeA, slotId: "slot-a", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "slot-a",
            pageScopeId: scopeA,
            identifier: "ProductScreen",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetA
        ))

        wait(for: [req1Started], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { targetA.isRendered }
        XCTAssertEqual(httpClient.requestCount, 1)

        // Lazy scroll-off and scroll-back reuses slice with no second request.
        store.detachSlot(pageScopeId: scopeA, identifier: "ProductScreen", slotId: "slot-a")
        let returningTarget = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "slot-a-recreated",
            pageScopeId: scopeA,
            identifier: "ProductScreen",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: returningTarget
        ))
        XCTAssertTrue(returningTarget.isRendered)
        XCTAssertEqual(httpClient.requestCount, 1)

        // Stacked screen with the same identifier gets a distinct pageScopeId and its own request.
        let screenBController = UIHostingController(rootView: Text("Screen B"))
        navController.pushViewController(screenBController, animated: false)
        let sentinelB = RoktPageScopeDeallocSentinel.sentinel(for: screenBController)
        sentinelB.registerEndHandler { scopeId in
            Task { @MainActor in
                store.endPage(pageScopeId: scopeId)
            }
        }
        let scopeB = sentinelB.pageScopeId
        XCTAssertNotEqual(scopeA, scopeB)

        let req2Started = expectation(description: "Stacked same-identifier screen B request started")
        httpClient.onRequestCount(2) { req2Started.fulfill() }
        let targetB = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "slot-b",
            pageScopeId: scopeB,
            identifier: "ProductScreen",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetB
        ))
        wait(for: [req2Started], timeout: 5.0)
        httpClient.request(at: 1).complete(statusCode: 200, data: fixture)
        waitForCondition { targetB.isRendered }
        XCTAssertEqual(httpClient.requestCount, 2)

        // Pop B (back navigation to A): B ends, A still reuses its slice with no new request.
        navController.popViewController(animated: false)
        sentinelB.endIfNeeded()
        waitForCondition {
            !store.hasActiveEntry(for: PlacementPageKey(pageScopeId: scopeB, identifier: "ProductScreen"))
        }
        XCTAssertTrue(
            store.hasActiveEntry(for: PlacementPageKey(pageScopeId: scopeA, identifier: "ProductScreen"))
        )

        let backTargetA = RecordingSlotTarget()
        store.detachSlot(pageScopeId: scopeA, identifier: "ProductScreen", slotId: "slot-a-recreated")
        store.attachSlot(PlacementSlotRegistration(
            slotId: "slot-a-back",
            pageScopeId: scopeA,
            identifier: "ProductScreen",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: backTargetA
        ))
        XCTAssertTrue(backTargetA.isRendered)
        XCTAssertEqual(httpClient.requestCount, 2)

        // Ending host A clears its entry so a fresh host starts a new selection.
        sentinelA.endIfNeeded()
        waitForCondition {
            !store.hasActiveEntry(for: PlacementPageKey(pageScopeId: scopeA, identifier: "ProductScreen"))
        }
        XCTAssertFalse(
            store.hasActiveEntry(for: PlacementPageKey(pageScopeId: scopeA, identifier: "ProductScreen"))
        )
    }

    func testClearSessionAndOptOutCollapseAlreadyRenderedSlotsEmitSizeZeroAndClosedAndLeaveLateSlotsEmpty() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let fixture = try makeEmbeddedFixture(selectors: [(id: "p-clear", selector: "TopBanner")])

        // Part 1: clearSession collapses already-rendered slot, emits SizeChanged(0) then Closed.
        var clearEvents: [RoktEvent] = []
        let target1 = RecordingSlotTarget()
        let req1Started = expectation(description: "ClearSession request started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-clear", slotId: "s1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s1",
            pageScopeId: "page-clear",
            identifier: "ClearView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: { clearEvents.append($0) },
            isTriggered: true,
            target: target1
        ))
        wait(for: [req1Started], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { target1.isRendered }
        clearEvents.removeAll()

        impl.clearSession()

        XCTAssertFalse(target1.isRendered)
        let sizeZeroIndex = clearEvents.firstIndex {
            ($0 as? RoktEvent.EmbeddedSizeChanged)?.updatedHeight == 0
        }
        let closedIndex = clearEvents.firstIndex { $0 is RoktEvent.PlacementClosed }
        XCTAssertNotNil(sizeZeroIndex, "EmbeddedSizeChanged(0) must fire on clearSession collapse")
        XCTAssertNotNil(closedIndex, "PlacementClosed must fire on clearSession collapse")
        if let sizeZeroIndex, let closedIndex {
            XCTAssertLessThan(sizeZeroIndex, closedIndex)
        }

        let lateTarget1 = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s1-late",
            pageScopeId: "page-clear",
            identifier: "ClearView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: false,
            target: lateTarget1
        ))
        XCTAssertFalse(lateTarget1.isRendered)

        // Part 2: setter opt-out collapses already-rendered slot, emits SizeChanged(0) then Closed.
        var optOutEvents: [RoktEvent] = []
        let target2 = RecordingSlotTarget()
        let req2Started = expectation(description: "OptOut request started")
        httpClient.onRequestCount(2) { req2Started.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-optout", slotId: "s2", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s2",
            pageScopeId: "page-optout",
            identifier: "OptOutView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: { optOutEvents.append($0) },
            isTriggered: true,
            target: target2
        ))
        wait(for: [req2Started], timeout: 5.0)
        httpClient.request(at: 1).complete(statusCode: 200, data: fixture)
        waitForCondition { target2.isRendered }
        optOutEvents.removeAll()

        impl.setPrivacyControl(RoktPrivacyControl(noTargeting: true))

        XCTAssertFalse(target2.isRendered)
        let optOutSizeZeroIndex = optOutEvents.firstIndex {
            ($0 as? RoktEvent.EmbeddedSizeChanged)?.updatedHeight == 0
        }
        let optOutClosedIndex = optOutEvents.firstIndex { $0 is RoktEvent.PlacementClosed }
        XCTAssertNotNil(optOutSizeZeroIndex, "EmbeddedSizeChanged(0) must fire on opt-out collapse")
        XCTAssertNotNil(optOutClosedIndex, "PlacementClosed must fire on opt-out collapse")
        if let optOutSizeZeroIndex, let optOutClosedIndex {
            XCTAssertLessThan(optOutSizeZeroIndex, optOutClosedIndex)
        }

        let lateTarget2 = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s2-late",
            pageScopeId: "page-optout",
            identifier: "OptOutView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: false,
            target: lateTarget2
        ))
        XCTAssertFalse(lateTarget2.isRendered)
    }

    func testLateSlotWithPerCallNoTargetingOrGpcDuringLoadingAndAfterRenderInvalidatesPageAndCollapsesSlices() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let fixture = try makeEmbeddedFixture(selectors: [(id: "p-priv", selector: "TopBanner")])

        // Part 1: Late slot with per-call noTargeting="true" during Loading invalidates page.
        let loadingTarget1 = RecordingSlotTarget()
        let loadingTarget2 = RecordingSlotTarget()
        let req1Started = expectation(description: "Loading privacy request started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-load-priv", slotId: "l1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "l1",
            pageScopeId: "page-load-priv",
            identifier: "PrivacyView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: loadingTarget1
        ))
        wait(for: [req1Started], timeout: 5.0)

        store.attachSlot(PlacementSlotRegistration(
            slotId: "l2",
            pageScopeId: "page-load-priv",
            identifier: "PrivacyView",
            location: "BottomCard",
            attributes: ["noTargeting": "true"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: false,
            target: loadingTarget2
        ))

        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        XCTAssertFalse(loadingTarget1.isRendered)
        XCTAssertFalse(loadingTarget2.isRendered)
        XCTAssertFalse(
            store.hasActiveEntry(for: PlacementPageKey(pageScopeId: "page-load-priv", identifier: "PrivacyView"))
        )

        // Part 2: Late slot with per-call gpcEnabled="true" after Ready collapses rendered slices.
        var collapseEvents: [RoktEvent] = []
        let readyTarget1 = RecordingSlotTarget()
        let readyTarget2 = RecordingSlotTarget()
        let req2Started = expectation(description: "Ready privacy request started")
        httpClient.onRequestCount(2) { req2Started.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-ready-priv", slotId: "r1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "r1",
            pageScopeId: "page-ready-priv",
            identifier: "PrivacyView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: { collapseEvents.append($0) },
            isTriggered: true,
            target: readyTarget1
        ))
        wait(for: [req2Started], timeout: 5.0)
        httpClient.request(at: 1).complete(statusCode: 200, data: fixture)
        waitForCondition { readyTarget1.isRendered }
        collapseEvents.removeAll()

        store.attachSlot(PlacementSlotRegistration(
            slotId: "r2",
            pageScopeId: "page-ready-priv",
            identifier: "PrivacyView",
            location: "BottomCard",
            attributes: ["gpcEnabled": "true"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: false,
            target: readyTarget2
        ))

        XCTAssertFalse(readyTarget1.isRendered)
        XCTAssertFalse(readyTarget2.isRendered)
        let sizeZeroIndex = collapseEvents.firstIndex {
            ($0 as? RoktEvent.EmbeddedSizeChanged)?.updatedHeight == 0
        }
        let closedIndex = collapseEvents.firstIndex { $0 is RoktEvent.PlacementClosed }
        XCTAssertNotNil(sizeZeroIndex)
        XCTAssertNotNil(closedIndex)
        if let sizeZeroIndex, let closedIndex {
            XCTAssertLessThan(sizeZeroIndex, closedIndex)
        }
    }

    func testCachingEnabledWithTwoSlotsUsesTriggerInputs() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(cacheEnabled: true, httpClient: httpClient)
        let store = impl.placementPageStore
        let fixture = try makeEmbeddedFixture(selectors: [
            (id: "p-cache-1", selector: "TopBanner"),
            (id: "p-cache-2", selector: "BottomCard")
        ])

        let triggerConfig = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(
                cacheDuration: 300,
                cacheAttributes: ["email": "trigger@example.com"]
            ))
            .build()
        let lateSlotConfig = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(
                cacheDuration: 0,
                cacheAttributes: ["email": "late@example.com"]
            ))
            .build()

        let topTarget = RecordingSlotTarget()
        let bottomTarget = RecordingSlotTarget()
        let req1Started = expectation(description: "Cache fill request started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-cache-1", slotId: "c1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "c1",
            pageScopeId: "page-cache-1",
            identifier: "CachedScreen",
            location: "TopBanner",
            attributes: ["email": "trigger@example.com"],
            config: triggerConfig,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: topTarget
        ))
        store.attachSlot(PlacementSlotRegistration(
            slotId: "c2",
            pageScopeId: "page-cache-1",
            identifier: "CachedScreen",
            location: "BottomCard",
            attributes: ["email": "late@example.com"],
            config: lateSlotConfig,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: bottomTarget
        ))

        wait(for: [req1Started], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { topTarget.isRendered && bottomTarget.isRendered }
        XCTAssertEqual(httpClient.requestCount, 1)

        // Wait briefly for async file cache write to flush, then verify a new page with trigger inputs hits cache.
        let cachedEntry = {
            ExperienceCacheManager.getCachedExperienceResponse(
                viewName: "CachedScreen",
                attributes: ["email": "trigger@example.com"],
                cacheDuration: 300
            )
        }
        waitForCondition { cachedEntry() != nil }
        XCTAssertNotNil(cachedEntry(), "Cache must be keyed by trigger slot attributes and config")
        XCTAssertNil(
            ExperienceCacheManager.getCachedExperienceResponse(
                viewName: "CachedScreen",
                attributes: ["email": "late@example.com"],
                cacheDuration: 300
            ),
            "Late slot attributes must not be used as cache key"
        )

        let secondPageTarget = RecordingSlotTarget()
        store.setSlotVisibility(pageScopeId: "page-cache-2", slotId: "c3", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "c3",
            pageScopeId: "page-cache-2",
            identifier: "CachedScreen",
            location: "TopBanner",
            attributes: ["email": "trigger@example.com"],
            config: triggerConfig,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: secondPageTarget
        ))
        waitForCondition { secondPageTarget.isRendered }
        XCTAssertTrue(secondPageTarget.isRendered)
        XCTAssertEqual(httpClient.requestCount, 1, "Second page with trigger inputs must serve from cache")
    }

    func testEndPageDuringLoadingEmitsHideLoadingIndicator() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore

        var slotEvents: [RoktEvent] = []
        let target = RecordingSlotTarget()
        let reqStarted = expectation(description: "Loading request started")
        httpClient.onRequestCount(1) { reqStarted.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-pop-loading", slotId: "p1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "p1",
            pageScopeId: "page-pop-loading",
            identifier: "PopLoadingView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: { slotEvents.append($0) },
            isTriggered: true,
            target: target
        ))
        wait(for: [reqStarted], timeout: 5.0)
        slotEvents.removeAll()

        store.endPage(pageScopeId: "page-pop-loading")

        XCTAssertTrue(
            slotEvents.contains { $0 is RoktEvent.HideLoadingIndicator },
            "Ending a loading page must emit HideLoadingIndicator"
        )
    }

    func testClearSessionInvalidationIsTerminalAcrossRetriggerReattachLateSlotAndAttributeUpdate() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let fixture = try makeEmbeddedFixture(selectors: [
            (id: "p-retrigger-top", selector: "TopBanner"),
            (id: "p-retrigger-bottom", selector: "BottomCard")
        ])

        var postInvalidationShowLoadingCount = 0
        var trackPostInvalidationEvents = false
        for viewName in ["RetriggerView", "SiblingView"] {
            impl.mapEvents(viewName: viewName) { event in
                if trackPostInvalidationEvents, event is RoktEvent.ShowLoadingIndicator {
                    postInvalidationShowLoadingCount += 1
                }
            }
        }

        let target = RecordingSlotTarget()
        let siblingTarget = RecordingSlotTarget()
        let req1Started = expectation(description: "First request started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-retrigger", slotId: "s1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s1",
            pageScopeId: "page-retrigger",
            identifier: "RetriggerView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: target
        ))
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s2-mounted",
            pageScopeId: "page-retrigger",
            identifier: "RetriggerView",
            location: "BottomCard",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: siblingTarget
        ))
        wait(for: [req1Started], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { target.isRendered && siblingTarget.isRendered }
        XCTAssertTrue(target.isRendered)
        XCTAssertTrue(siblingTarget.isRendered)

        trackPostInvalidationEvents = true
        impl.clearSession()
        XCTAssertFalse(target.isRendered)
        XCTAssertFalse(siblingTarget.isRendered)

        // false -> true re-trigger flips on both mounted slots must start no request.
        store.triggerSlot(
            pageScopeId: "page-retrigger",
            identifier: "RetriggerView",
            slotId: "s1",
            isTriggered: false,
            attributes: ["email": "new@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-retrigger",
            identifier: "RetriggerView",
            slotId: "s1",
            isTriggered: true,
            attributes: ["email": "new@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-retrigger",
            identifier: "RetriggerView",
            slotId: "s2-mounted",
            isTriggered: false,
            attributes: ["email": "new@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-retrigger",
            identifier: "RetriggerView",
            slotId: "s2-mounted",
            isTriggered: true,
            attributes: ["email": "new@example.com"]
        )
        store.updateSlotAttributes(
            pageScopeId: "page-retrigger",
            identifier: "RetriggerView",
            slotId: "s1",
            attributes: ["email": "updated@example.com"]
        )

        // Scroll-off and scroll-back re-attach on the invalidated screen must start no request.
        store.detachSlot(pageScopeId: "page-retrigger", identifier: "RetriggerView", slotId: "s1")
        let reattachedTarget = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s1-reattached",
            pageScopeId: "page-retrigger",
            identifier: "RetriggerView",
            location: "TopBanner",
            attributes: ["email": "new@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: reattachedTarget
        ))

        // Late triggered slots on the same screen (same or sibling identifier) stay empty.
        let lateSameIdTarget = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s2-late",
            pageScopeId: "page-retrigger",
            identifier: "RetriggerView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: lateSameIdTarget
        ))
        let lateSiblingTarget = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s3-sibling",
            pageScopeId: "page-retrigger",
            identifier: "SiblingView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: lateSiblingTarget
        ))

        XCTAssertEqual(postInvalidationShowLoadingCount, 0)
        XCTAssertEqual(httpClient.requestCount, 1)
        XCTAssertFalse(target.isRendered)
        XCTAssertFalse(siblingTarget.isRendered)
        XCTAssertFalse(reattachedTarget.isRendered)
        XCTAssertFalse(lateSameIdTarget.isRendered)
        XCTAssertFalse(lateSiblingTarget.isRendered)

        // A new screen instance selects again.
        trackPostInvalidationEvents = false
        let newScreenTarget = RecordingSlotTarget()
        let req2Started = expectation(description: "New screen instance request started")
        httpClient.onRequestCount(2) { req2Started.fulfill() }
        store.setSlotVisibility(pageScopeId: "page-retrigger-new", slotId: "s-new", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s-new",
            pageScopeId: "page-retrigger-new",
            identifier: "RetriggerView",
            location: "TopBanner",
            attributes: ["email": "new@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: newScreenTarget
        ))
        wait(for: [req2Started], timeout: 5.0)
        httpClient.request(at: 1).complete(statusCode: 200, data: fixture)
        waitForCondition { newScreenTarget.isRendered }
        XCTAssertTrue(newScreenTarget.isRendered)
        XCTAssertEqual(httpClient.requestCount, 2)
    }

    func testMalformedJsonResponseRetriesOnFreshTrigger() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let validFixture = try makeEmbeddedFixture(selectors: [(id: "p-valid", selector: "TopBanner")])

        let target = RecordingSlotTarget()
        let req1Started = expectation(description: "Malformed response request started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-malformed", slotId: "m1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "m1",
            pageScopeId: "page-malformed",
            identifier: "MalformedView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: target
        ))
        wait(for: [req1Started], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: Data("not-json".utf8))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertFalse(target.isRendered)

        let req2Started = expectation(description: "Retry after malformed JSON started")
        httpClient.onRequestCount(2) { req2Started.fulfill() }
        store.triggerSlot(
            pageScopeId: "page-malformed",
            identifier: "MalformedView",
            slotId: "m1",
            isTriggered: true,
            attributes: [:]
        )
        wait(for: [req2Started], timeout: 5.0)
        httpClient.request(at: 1).complete(statusCode: 200, data: validFixture)
        waitForCondition { target.isRendered }
        XCTAssertEqual(httpClient.requestCount, 2)
    }

    func testDelayedOverlayDoesNotOverwriteNewerSessionId() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let sheetFixture = try makeBottomSheetFixture(id: "overlay-session")

        let key = PlacementPageKey(pageScopeId: "page-session", identifier: "OverlaySessionView")
        let target = RecordingSlotTarget()
        let reqStarted = expectation(description: "Overlay session request started")
        httpClient.onRequestCount(1) { reqStarted.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-session", slotId: "o1", isVisible: false)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "o1",
            pageScopeId: "page-session",
            identifier: "OverlaySessionView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: target
        ))
        wait(for: [reqStarted], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: sheetFixture)
        waitForCondition { store.hasPendingOverlay(for: key) }
        XCTAssertTrue(store.hasPendingOverlay(for: key))

        impl.setSessionId(sessionId: "newer-partner-session-id")
        store.setSlotVisibility(pageScopeId: "page-session", slotId: "o1", isVisible: true)
        waitForCondition { store.overlaysLaunched(for: key) }
        XCTAssertTrue(store.overlaysLaunched(for: key))

        XCTAssertEqual(impl.getSessionId(), "newer-partner-session-id")
    }

    func testPendingOverlayFlushesWhenCoveringControllerDismissesWithoutVisibilityEvent() throws {
        final class StubPresentingController: UIViewController {
            var stubPresented: UIViewController?
            override var presentedViewController: UIViewController? { stubPresented }
        }

        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let sheetFixture = try makeBottomSheetFixture(id: "overlay-sheet-dismiss")

        let host = StubPresentingController()
        host.stubPresented = UIViewController()
        let key = PlacementPageKey(pageScopeId: "page-sheet", identifier: "SheetOverlayView")
        let target = RecordingSlotTarget()
        let reqStarted = expectation(description: "Sheet overlay request started")
        httpClient.onRequestCount(1) { reqStarted.fulfill() }

        store.registerHostController(pageScopeId: "page-sheet", hostController: host)
        store.setSlotVisibility(pageScopeId: "page-sheet", slotId: "sh1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "sh1",
            pageScopeId: "page-sheet",
            identifier: "SheetOverlayView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: target
        ))
        wait(for: [reqStarted], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: sheetFixture)
        waitForCondition { store.hasPendingOverlay(for: key) }
        XCTAssertFalse(store.overlaysLaunched(for: key))

        // Dismiss covering sheet without sending any new setSlotVisibility call.
        host.stubPresented = nil
        waitForCondition { store.overlaysLaunched(for: key) }
        XCTAssertTrue(store.overlaysLaunched(for: key))
    }

    func testEmptyLocationBindsFirstUnboundEmbeddedSliceAndRebindsAfterDetach() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let fixture = try makeEmbeddedFixture(selectors: [(id: "p-1", selector: "RoktEmbedded1")])

        let firstTarget = RecordingSlotTarget()
        let reqStarted = expectation(description: "Empty location request started")
        httpClient.onRequestCount(1) { reqStarted.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-empty-loc", slotId: "slot-1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "slot-1",
            pageScopeId: "page-empty-loc",
            identifier: "DefaultLocView",
            location: "",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: firstTarget
        ))

        wait(for: [reqStarted], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { firstTarget.isRendered }
        XCTAssertTrue(firstTarget.isRendered)

        // Detach and remount with a fresh slot id omitting location: must reuse the slice.
        store.detachSlot(pageScopeId: "page-empty-loc", identifier: "DefaultLocView", slotId: "slot-1")
        let secondTarget = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "slot-2",
            pageScopeId: "page-empty-loc",
            identifier: "DefaultLocView",
            location: "",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: secondTarget
        ))
        XCTAssertTrue(secondTarget.isRendered)
        XCTAssertEqual(httpClient.requestCount, 1)
    }

    func testClearSessionBypassesCacheForAllSiblingIdentifiers() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(cacheEnabled: true, httpClient: httpClient)
        let store = impl.placementPageStore
        let fixtureA = try makeEmbeddedFixture(selectors: [(id: "p-a", selector: "TopBanner")])
        let fixtureB = try makeEmbeddedFixture(selectors: [(id: "p-b", selector: "TopBanner")])
        let cacheConfig = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: 60))
            .build()

        let reqsInitial = expectation(description: "Initial sibling requests started")
        httpClient.onRequestCount(2) { reqsInitial.fulfill() }

        let targetA1 = RecordingSlotTarget()
        let targetB1 = RecordingSlotTarget()
        store.setSlotVisibility(pageScopeId: "page-cache-1", slotId: "a1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "a1",
            pageScopeId: "page-cache-1",
            identifier: "SiblingA",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: cacheConfig,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetA1
        ))
        store.attachSlot(PlacementSlotRegistration(
            slotId: "b1",
            pageScopeId: "page-cache-1",
            identifier: "SiblingB",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: cacheConfig,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetB1
        ))

        wait(for: [reqsInitial], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixtureA)
        httpClient.request(at: 1).complete(statusCode: 200, data: fixtureB)
        waitForCondition { targetA1.isRendered && targetB1.isRendered }

        // Clear session and immediately mount two sibling identifiers in the same pass.
        impl.clearSession()

        let reqsAfterClear = expectation(description: "Both sibling requests bypass cache after clearSession")
        httpClient.onRequestCount(4) { reqsAfterClear.fulfill() }

        let targetA2 = RecordingSlotTarget()
        let targetB2 = RecordingSlotTarget()
        store.setSlotVisibility(pageScopeId: "page-cache-2", slotId: "a2", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "a2",
            pageScopeId: "page-cache-2",
            identifier: "SiblingA",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: cacheConfig,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetA2
        ))
        store.attachSlot(PlacementSlotRegistration(
            slotId: "b2",
            pageScopeId: "page-cache-2",
            identifier: "SiblingB",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: cacheConfig,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetB2
        ))

        wait(for: [reqsAfterClear], timeout: 5.0)
        XCTAssertEqual(httpClient.requestCount, 4)
    }

    func testRelaxingPrivacyControlKeepsRenderedPlacementActive() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let fixture = try makeEmbeddedFixture(selectors: [(id: "p-priv", selector: "TopBanner")])

        impl.setPrivacyControl(RoktPrivacyControl(noFunctional: true))

        var closedEvents = 0
        let target = RecordingSlotTarget()
        let reqStarted = expectation(description: "Privacy request started")
        httpClient.onRequestCount(1) { reqStarted.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-relax", slotId: "r1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "r1",
            pageScopeId: "page-relax",
            identifier: "RelaxView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: { event in
                if event is RoktEvent.PlacementClosed {
                    closedEvents += 1
                }
            },
            isTriggered: true,
            target: target
        ))

        wait(for: [reqStarted], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { target.isRendered }
        XCTAssertTrue(target.isRendered)

        // Relaxing consent (true -> false) must not collapse the rendered placement.
        impl.setPrivacyControl(RoktPrivacyControl(noFunctional: false))
        XCTAssertTrue(target.isRendered)
        XCTAssertEqual(closedEvents, 0)

        // Re-triggering after relaxation must keep the entry ready without collapsing.
        store.triggerSlot(
            pageScopeId: "page-relax",
            identifier: "RelaxView",
            slotId: "r1",
            isTriggered: true,
            attributes: [:]
        )
        XCTAssertTrue(target.isRendered)
        XCTAssertEqual(closedEvents, 0)

        // Tightening consent (turning a flag on) must still collapse and emit PlacementClosed.
        impl.setPrivacyControl(RoktPrivacyControl(noTargeting: true))
        XCTAssertFalse(target.isRendered)
        XCTAssertEqual(closedEvents, 1)
    }

    func testMixedResponseWithUnrenderableHalfStillRendersSurvivingHalf() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let base = try baseRenderFixture()
        let templatePlugins = try XCTUnwrap(base["plugins"] as? [[String: Any]])
        let template = try XCTUnwrap(templatePlugins.first)

        // Case 1: valid embedded + unrenderable overlay -> embedded still renders.
        let validEmbedded = try makeEmbeddedPlugin(from: template, id: "emb-ok", selector: "TopBanner")
        var brokenOverlay = try makeBottomSheetPlugin(from: template, id: "ov-bad")
        var brokenOverlayPlugin = try XCTUnwrap(brokenOverlay["plugin"] as? [String: Any])
        var brokenOverlayConfig = try XCTUnwrap(brokenOverlayPlugin["config"] as? [String: Any])
        brokenOverlayConfig["outer_layout_schema"] = #"{"layout":{"type":"Overlay"}}"#
        brokenOverlayPlugin["config"] = brokenOverlayConfig
        brokenOverlay["plugin"] = brokenOverlayPlugin
        let fixtureEmbeddedSurvives = try encodeFixture(base: base, plugins: [validEmbedded, brokenOverlay])

        let embTarget = RecordingSlotTarget()
        let req1 = expectation(description: "Mixed response 1 started")
        httpClient.onRequestCount(1) { req1.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-mix-1", slotId: "m1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "m1",
            pageScopeId: "page-mix-1",
            identifier: "MixedEmbeddedView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: embTarget
        ))
        wait(for: [req1], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixtureEmbeddedSurvives)
        waitForCondition { embTarget.isRendered }
        XCTAssertTrue(embTarget.isRendered)

        // Case 2: unrenderable embedded + valid overlay -> overlay still launches.
        var brokenEmbedded = try makeEmbeddedPlugin(from: template, id: "emb-bad", selector: "TopBanner")
        var brokenEmbeddedPlugin = try XCTUnwrap(brokenEmbedded["plugin"] as? [String: Any])
        var brokenEmbeddedConfig = try XCTUnwrap(brokenEmbeddedPlugin["config"] as? [String: Any])
        brokenEmbeddedConfig["outer_layout_schema"] = NSNull()
        brokenEmbeddedPlugin["config"] = brokenEmbeddedConfig
        brokenEmbedded["plugin"] = brokenEmbeddedPlugin
        let validOverlay = try makeBottomSheetPlugin(from: template, id: "ov-ok")
        let fixtureOverlaySurvives = try encodeFixture(base: base, plugins: [brokenEmbedded, validOverlay])

        let overlayKey = PlacementPageKey(pageScopeId: "page-mix-2", identifier: "MixedOverlayView")
        let ovTarget = RecordingSlotTarget()
        let req2 = expectation(description: "Mixed response 2 started")
        httpClient.onRequestCount(2) { req2.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-mix-2", slotId: "m2", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "m2",
            pageScopeId: "page-mix-2",
            identifier: "MixedOverlayView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: ovTarget
        ))
        wait(for: [req2], timeout: 5.0)
        httpClient.request(at: 1).complete(statusCode: 200, data: fixtureOverlaySurvives)
        waitForCondition { store.overlaysLaunched(for: overlayKey) }
        XCTAssertTrue(store.overlaysLaunched(for: overlayKey))
    }

    func testUninitializedStartSelectionDoesNotConsumeCacheBypass() {
        let impl = RoktInternalImplementation()
        impl.diagnosticsSender = { _, _, _ in }
        impl.clearSession()

        let store = impl.placementPageStore
        let target = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "u1",
            pageScopeId: "page-uninit",
            identifier: "UninitView",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: target
        ))

        let (_, bypassAfterUninitAttempt) = impl.latchPrivacyAndCacheBypassForStore()
        XCTAssertTrue(bypassAfterUninitAttempt)
    }

    func testExactClaimedSliceDoesNotFallBackToUnrelatedSlotOnDetachOrReenter() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let fixture = try makeEmbeddedFixture(selectors: [(id: "p-top", selector: "top")])

        let topTarget = RecordingSlotTarget()
        let bottomTarget = RecordingSlotTarget()
        let reqStarted = expectation(description: "Two-slot request started")
        httpClient.onRequestCount(1) { reqStarted.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-scroll", slotId: "top-1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "top-1",
            pageScopeId: "page-scroll",
            identifier: "ScrollView",
            location: "top",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: topTarget
        ))
        store.attachSlot(PlacementSlotRegistration(
            slotId: "bottom-1",
            pageScopeId: "page-scroll",
            identifier: "ScrollView",
            location: "bottom",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: bottomTarget
        ))

        wait(for: [reqStarted], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { topTarget.isRendered }
        XCTAssertTrue(topTarget.isRendered)
        XCTAssertFalse(bottomTarget.isRendered)

        // Detaching "top" leaves "bottom" as the only mounted slot; "top"'s offer must not jump into "bottom".
        store.detachSlot(pageScopeId: "page-scroll", identifier: "ScrollView", slotId: "top-1")
        XCTAssertFalse(bottomTarget.isRendered)

        // Remounting "top" restores ownership to "top".
        let topTarget2 = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "top-2",
            pageScopeId: "page-scroll",
            identifier: "ScrollView",
            location: "top",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: topTarget2
        ))
        XCTAssertTrue(topTarget2.isRendered)
        XCTAssertFalse(bottomTarget.isRendered)

        // Detaching both slots and re-entering with "bottom" mounting first must not bind "top"'s slice to "bottom".
        store.detachSlot(pageScopeId: "page-scroll", identifier: "ScrollView", slotId: "top-2")
        store.detachSlot(pageScopeId: "page-scroll", identifier: "ScrollView", slotId: "bottom-1")

        let bottomTarget2 = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "bottom-2",
            pageScopeId: "page-scroll",
            identifier: "ScrollView",
            location: "bottom",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: bottomTarget2
        ))
        XCTAssertFalse(bottomTarget2.isRendered)

        let topTarget3 = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "top-3",
            pageScopeId: "page-scroll",
            identifier: "ScrollView",
            location: "top",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: topTarget3
        ))
        XCTAssertTrue(topTarget3.isRendered)
        XCTAssertFalse(bottomTarget2.isRendered)
        XCTAssertEqual(httpClient.requestCount, 1)
    }

    func testLateMountedSlotReceivesItsOwnPlacementReadyWithoutLeakingToTriggerSlot() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let fixture = try makeEmbeddedFixture(selectors: [
            (id: "p-loc1", selector: "Location1"),
            (id: "p-loc2", selector: "Location2")
        ])

        var loc1ReadyIds: [String] = []
        var loc1InteractiveIds: [String] = []
        var loc2ReadyIds: [String] = []
        var loc2InteractiveIds: [String] = []

        let reqStarted = expectation(description: "Two-placement request started")
        httpClient.onRequestCount(1) { reqStarted.fulfill() }

        let target1 = RecordingSlotTarget()
        store.setSlotVisibility(pageScopeId: "page-late-mount", slotId: "slot-1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "slot-1",
            pageScopeId: "page-late-mount",
            identifier: "LateMountView",
            location: "Location1",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: { event in
                if let ready = event as? RoktEvent.PlacementReady {
                    loc1ReadyIds.append(ready.identifier ?? "")
                } else if let interactive = event as? RoktEvent.PlacementInteractive {
                    loc1InteractiveIds.append(interactive.identifier ?? "")
                }
            },
            isTriggered: true,
            target: target1
        ))

        wait(for: [reqStarted], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { target1.isRendered && !loc1ReadyIds.isEmpty }
        // Allow any synchronous/main-queue callbacks from Location2's proxy load to settle.
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertTrue(target1.isRendered)
        XCTAssertEqual(loc1ReadyIds.count, 1)
        XCTAssertTrue(["p-loc1", "Location1"].contains(loc1ReadyIds[0]))

        // Mount Location2 after Location1 has already rendered: it must render from the same
        // selection and receive its own buffered PlacementReady without leaking to Location1.
        let target2 = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "slot-2",
            pageScopeId: "page-late-mount",
            identifier: "LateMountView",
            location: "Location2",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: { event in
                if let ready = event as? RoktEvent.PlacementReady {
                    loc2ReadyIds.append(ready.identifier ?? "")
                } else if let interactive = event as? RoktEvent.PlacementInteractive {
                    loc2InteractiveIds.append(interactive.identifier ?? "")
                }
            },
            isTriggered: true,
            target: target2
        ))
        waitForCondition { target2.isRendered && !loc2ReadyIds.isEmpty }

        XCTAssertTrue(target2.isRendered)
        XCTAssertEqual(httpClient.requestCount, 1)
        XCTAssertEqual(loc1ReadyIds.count, 1)
        XCTAssertEqual(loc2ReadyIds.count, 1)
        XCTAssertTrue(["p-loc2", "Location2"].contains(loc2ReadyIds[0]))
        XCTAssertNotEqual(loc1ReadyIds[0], loc2ReadyIds[0])
        XCTAssertFalse(loc1InteractiveIds.contains(loc2ReadyIds[0]))
    }

    func testConcurrentColdStartSelectionsRetainFirstSelectionSessionAttributionOnTap() throws {
        let httpClient = ControlledOffersHTTPClient()
        let eventsClient = MockTxnEventsHTTPClient()
        let sessionStore = InMemoryTxnSessionStore()
        let impl = makeRealImplementation(httpClient: httpClient)
        impl.txnSessionStore = sessionStore
        impl.makeOffersServiceOverride = { requestedTagId in
            OffersService(
                environment: .Prod,
                accountId: requestedTagId,
                sdkVersion: "5.7.0",
                layoutSchemaVersion: "2.8",
                sessionManager: TxnSessionManager(roktTagId: requestedTagId, store: sessionStore),
                httpClient: httpClient,
                maxRetries: 0,
                sleep: { _ in },
                triggeredEvents: { [] },
                captureEvents: { _ in }
            )
        }
        impl.makeTxnEventServiceOverride = { requestedTagId in
            TxnEventService(
                environment: .Prod,
                accountId: requestedTagId,
                sdkVersion: "5.7.0",
                sessionManager: TxnSessionManager(roktTagId: requestedTagId, store: sessionStore),
                httpClient: eventsClient,
                baseBackoff: 0,
                sleep: { _ in }
            )
        }

        // Start from a cold state with no persisted session.
        impl.clearSession()

        let base = try baseRenderFixture()
        let templatePlugins = try XCTUnwrap(base["plugins"] as? [[String: Any]])
        let template = try XCTUnwrap(templatePlugins.first)

        var baseA = base
        baseA["session_id"] = "sess-first"
        baseA["session_token"] = ["token": "jwt-first", "expires_at": 32503680000000]
        let pluginA = try makeEmbeddedPlugin(from: template, id: "p-a", selector: "TopBanner")
        let fixtureA = try encodeFixture(base: baseA, plugins: [pluginA])

        var baseB = base
        baseB["session_id"] = "sess-second"
        baseB["session_token"] = ["token": "jwt-second", "expires_at": 32503680000000]
        let pluginB = try makeEmbeddedPlugin(from: template, id: "p-b", selector: "TopBanner")
        let fixtureB = try encodeFixture(base: baseB, plugins: [pluginB])

        let store = impl.placementPageStore
        let bothStarted = expectation(description: "Both concurrent cold-start selections started")
        httpClient.onRequestCount(2) { bothStarted.fulfill() }

        let targetA = RecordingSlotTarget()
        let targetB = RecordingSlotTarget()
        store.setSlotVisibility(pageScopeId: "page-cold-start", slotId: "a1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "a1",
            pageScopeId: "page-cold-start",
            identifier: "ColdSiblingA",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetA
        ))
        store.attachSlot(PlacementSlotRegistration(
            slotId: "b1",
            pageScopeId: "page-cold-start",
            identifier: "ColdSiblingB",
            location: "TopBanner",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetB
        ))

        wait(for: [bothStarted], timeout: 5.0)
        // Complete first selection, then second so the persisted store holds sess-second / jwt-second.
        httpClient.request(at: 0).complete(statusCode: 200, data: fixtureA)
        waitForCondition { targetA.isRendered }
        httpClient.request(at: 1).complete(statusCode: 200, data: fixtureB)
        waitForCondition { targetB.isRendered }

        let tapFirstPayload: [String: Any] = [
            "events": [
                [
                    "event_type": "signal_response",
                    "instance_id": "inst-first",
                    "session_id": "sess-first",
                    "data": [
                        "parent_id": "parent-a",
                        "token": "tok-a",
                        "page_instance_guid": "pig-a"
                    ]
                ]
            ]
        ]
        impl.processedEvents?.process(tapFirstPayload, executeId: "exec-a", cacheProperties: nil)
        waitForCondition { eventsClient.capturedEvent(withInstanceId: "inst-first") != nil }

        // First selection's tap must not carry second selection's Bearer token; it must stamp sess-first.
        let firstBatch = try XCTUnwrap(eventsClient.capturedEvent(withInstanceId: "inst-first"))
        XCTAssertNil(firstBatch.headers["Authorization"])
        XCTAssertEqual(firstBatch.event["session_id"] as? String, "sess-first")

        let tapSecondPayload: [String: Any] = [
            "events": [
                [
                    "event_type": "signal_response",
                    "instance_id": "inst-second",
                    "session_id": "sess-second",
                    "data": [
                        "parent_id": "parent-b",
                        "token": "tok-b",
                        "page_instance_guid": "pig-b"
                    ]
                ]
            ]
        ]
        impl.processedEvents?.process(tapSecondPayload, executeId: "exec-b", cacheProperties: nil)
        waitForCondition { eventsClient.capturedEvent(withInstanceId: "inst-second") != nil }

        // Current-session Bearer tap omits session_id from the body; only the replay path stamps it.
        let secondBatch = try XCTUnwrap(eventsClient.capturedEvent(withInstanceId: "inst-second"))
        XCTAssertEqual(secondBatch.headers["Authorization"], "Bearer jwt-second")
        XCTAssertNil(secondBatch.event["session_id"])
    }

    func testClearSessionLeavesLaunchedOverlayActiveUntilClose() throws {
        var openedURLs: [URL] = []
        let linkHandler = LinkHandler(
            openExternalURL: { url, _, completion in
                openedURLs.append(url)
                completion(true)
            },
            reportFailure: { _, _ in }
        )
        let httpClient = ControlledOffersHTTPClient()
        let eventsClient = MockTxnEventsHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient, linkHandler: linkHandler)
        impl.makeTxnEventServiceOverride = { requestedTagId in
            TxnEventService(
                environment: .Prod,
                accountId: requestedTagId,
                sdkVersion: "5.7.0",
                sessionManager: TxnSessionManager(),
                httpClient: eventsClient,
                baseBackoff: 0,
                sleep: { _ in }
            )
        }

        let base = try baseRenderFixture()
        let templatePlugins = try XCTUnwrap(base["plugins"] as? [[String: Any]])
        let template = try XCTUnwrap(templatePlugins.first)
        let overlay = try makeBottomSheetPlugin(from: template, id: "ov-clear-1")
        let fixture = try encodeFixture(base: base, plugins: [overlay])

        let store = impl.placementPageStore
        var launchedExecuteId: String?
        store.onOverlayLaunchedForTesting = { _, executeId in
            launchedExecuteId = executeId
        }

        let reqStarted = expectation(description: "Overlay request started")
        httpClient.onRequestCount(1) { reqStarted.fulfill() }

        let target = RecordingSlotTarget()
        var slotClosedIds: [String] = []
        var viewClosedIds: [String] = []
        impl.mapEvents(viewName: "OverlayClearView") { event in
            if let closed = event as? RoktEvent.PlacementClosed {
                viewClosedIds.append(closed.identifier ?? "")
            }
        }
        store.setSlotVisibility(pageScopeId: "page-ov-clear", slotId: "ov-slot", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "ov-slot",
            pageScopeId: "page-ov-clear",
            identifier: "OverlayClearView",
            location: "",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: { event in
                if let closed = event as? RoktEvent.PlacementClosed {
                    slotClosedIds.append(closed.identifier ?? "")
                }
            },
            isTriggered: true,
            target: target
        ))

        wait(for: [reqStarted], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { launchedExecuteId != nil }
        let overlayExecuteId = try XCTUnwrap(launchedExecuteId)

        let openUrlEvent = RoktUXEvent.OpenUrl(
            url: "https://example.com/offer",
            id: "cta-1",
            layoutId: "ov-clear-1",
            type: .externally,
            onClose: { _ in },
            onError: { _, _ in }
        )
        let preResetPayload: [String: Any] = [
            "events": [
                [
                    "event_type": "user_interaction",
                    "instance_id": "inst-ov-pre-reset",
                    "session_id": "render-session",
                    "data": [
                        "parent_id": "parent-ov",
                        "token": "tok-ov",
                        "page_instance_guid": "pig-ov"
                    ]
                ]
            ]
        ]
        let postResetPayload: [String: Any] = [
            "events": [
                [
                    "event_type": "user_interaction",
                    "instance_id": "inst-ov-post-reset",
                    "session_id": "render-session",
                    "data": [
                        "parent_id": "parent-ov",
                        "token": "tok-ov",
                        "page_instance_guid": "pig-ov"
                    ]
                ]
            ]
        ]
        let postClosePayload: [String: Any] = [
            "events": [
                [
                    "event_type": "user_interaction",
                    "instance_id": "inst-ov-post-close",
                    "session_id": "render-session",
                    "data": [
                        "parent_id": "parent-ov",
                        "token": "tok-ov",
                        "page_instance_guid": "pig-ov"
                    ]
                ]
            ]
        ]

        // Positive control: before clearSession(), the active overlay opens URLs and sends events.
        impl.handleStoreRoktUXEvent(overlayExecuteId, uxEvent: openUrlEvent)
        impl.handleStorePlatformEvent(overlayExecuteId, payload: preResetPayload, cacheProperties: nil)
        waitForCondition { eventsClient.capturedEvent(withInstanceId: "inst-ov-pre-reset") != nil }
        XCTAssertEqual(openedURLs.count, 1)
        XCTAssertTrue(slotClosedIds.isEmpty)
        XCTAssertTrue(viewClosedIds.isEmpty)

        // clearSession() must leave the launched overlay alone: no PlacementClosed, links and
        // platform events stay active until the overlay itself closes.
        impl.clearSession()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(slotClosedIds.isEmpty)
        XCTAssertTrue(viewClosedIds.isEmpty)

        impl.handleStoreRoktUXEvent(overlayExecuteId, uxEvent: openUrlEvent)
        impl.handleStorePlatformEvent(overlayExecuteId, payload: postResetPayload, cacheProperties: nil)
        waitForCondition { eventsClient.capturedEvent(withInstanceId: "inst-ov-post-reset") != nil }
        XCTAssertEqual(openedURLs.count, 2)

        let dismissalPayload: [String: Any] = [
            "events": [
                [
                    "event_type": "dismissal",
                    "instance_id": "inst-ov-dismissal",
                    "session_id": "render-session",
                    "data": [
                        "parent_id": "parent-ov",
                        "token": "tok-ov",
                        "page_instance_guid": "pig-ov"
                    ]
                ]
            ]
        ]

        // When the overlay closes, PlacementClosed reaches the mounted trigger slot and Rokt.events
        // once, UX events stop immediately, dismissal platform events still land during the grace
        // window, and platform events after the grace window are dropped.
        impl.handleStoreRoktUXEvent(overlayExecuteId, uxEvent: RoktUXEvent.LayoutClosed(layoutId: "ov-clear-1"))
        impl.handleStoreRoktUXEvent(overlayExecuteId, uxEvent: RoktUXEvent.LayoutClosed(layoutId: "ov-clear-1"))
        impl.handleStoreRoktUXEvent(overlayExecuteId, uxEvent: openUrlEvent)
        impl.handleStorePlatformEvent(overlayExecuteId, payload: dismissalPayload, cacheProperties: nil)
        waitForCondition { eventsClient.capturedEvent(withInstanceId: "inst-ov-dismissal") != nil }
        XCTAssertNotNil(eventsClient.capturedEvent(withInstanceId: "inst-ov-dismissal"))

        XCTAssertEqual(slotClosedIds, ["ov-clear-1"])
        XCTAssertEqual(viewClosedIds, ["ov-clear-1"])
        XCTAssertEqual(openedURLs.count, 2)

        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        impl.handleStorePlatformEvent(overlayExecuteId, payload: postClosePayload, cacheProperties: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(eventsClient.capturedEvent(withInstanceId: "inst-ov-post-close"))
    }

    func testStricterPrivacyChangeLeavesLaunchedOverlayActiveUntilClose() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let fixture = try makeBottomSheetFixture(id: "ov-privacy-1")

        let store = impl.placementPageStore
        var launchedExecuteId: String?
        store.onOverlayLaunchedForTesting = { _, executeId in
            launchedExecuteId = executeId
        }

        let reqStarted = expectation(description: "Overlay request started")
        httpClient.onRequestCount(1) { reqStarted.fulfill() }

        let target = RecordingSlotTarget()
        var slotClosedIds: [String] = []
        var viewClosedIds: [String] = []
        impl.mapEvents(viewName: "OverlayPrivacyView") { event in
            if let closed = event as? RoktEvent.PlacementClosed {
                viewClosedIds.append(closed.identifier ?? "")
            }
        }
        store.setSlotVisibility(pageScopeId: "page-ov-privacy", slotId: "ov-slot", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "ov-slot",
            pageScopeId: "page-ov-privacy",
            identifier: "OverlayPrivacyView",
            location: "",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: { event in
                if let closed = event as? RoktEvent.PlacementClosed {
                    slotClosedIds.append(closed.identifier ?? "")
                }
            },
            isTriggered: true,
            target: target
        ))

        wait(for: [reqStarted], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { launchedExecuteId != nil }
        let overlayExecuteId = try XCTUnwrap(launchedExecuteId)
        XCTAssertTrue(slotClosedIds.isEmpty)
        XCTAssertTrue(viewClosedIds.isEmpty)

        impl.setPrivacyControl(RoktPrivacyControl(noTargeting: true))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(slotClosedIds.isEmpty)
        XCTAssertTrue(viewClosedIds.isEmpty)

        impl.handleStoreRoktUXEvent(overlayExecuteId, uxEvent: RoktUXEvent.LayoutClosed(layoutId: "ov-privacy-1"))
        impl.handleStoreRoktUXEvent(overlayExecuteId, uxEvent: RoktUXEvent.LayoutClosed(layoutId: "ov-privacy-1"))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertEqual(slotClosedIds, ["ov-privacy-1"])
        XCTAssertEqual(viewClosedIds, ["ov-privacy-1"])
    }

    func testEndPageLeavesLaunchedOverlayActiveUntilClose() throws {
        var openedURLs: [URL] = []
        let linkHandler = LinkHandler(
            openExternalURL: { url, _, completion in
                openedURLs.append(url)
                completion(true)
            },
            reportFailure: { _, _ in }
        )
        let httpClient = ControlledOffersHTTPClient()
        let eventsClient = MockTxnEventsHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient, linkHandler: linkHandler)
        impl.makeTxnEventServiceOverride = { requestedTagId in
            TxnEventService(
                environment: .Prod,
                accountId: requestedTagId,
                sdkVersion: "5.7.0",
                sessionManager: TxnSessionManager(),
                httpClient: eventsClient,
                baseBackoff: 0,
                sleep: { _ in }
            )
        }

        let fixture = try makeBottomSheetFixture(id: "ov-end-page-1")
        let store = impl.placementPageStore
        var launchedExecuteId: String?
        store.onOverlayLaunchedForTesting = { _, executeId in
            launchedExecuteId = executeId
        }

        let reqStarted = expectation(description: "Overlay request started")
        httpClient.onRequestCount(1) { reqStarted.fulfill() }

        let target = RecordingSlotTarget()
        var slotClosedIds: [String] = []
        var viewClosedIds: [String] = []
        impl.mapEvents(viewName: "OverlayEndPageView") { event in
            if let closed = event as? RoktEvent.PlacementClosed {
                viewClosedIds.append(closed.identifier ?? "")
            }
        }
        store.setSlotVisibility(pageScopeId: "page-ov-end-page", slotId: "ov-slot", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "ov-slot",
            pageScopeId: "page-ov-end-page",
            identifier: "OverlayEndPageView",
            location: "",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: { event in
                if let closed = event as? RoktEvent.PlacementClosed {
                    slotClosedIds.append(closed.identifier ?? "")
                }
            },
            isTriggered: true,
            target: target
        ))

        wait(for: [reqStarted], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { launchedExecuteId != nil }
        let overlayExecuteId = try XCTUnwrap(launchedExecuteId)

        let openUrlEvent = RoktUXEvent.OpenUrl(
            url: "https://example.com/after-end-page",
            id: "cta-end-page",
            layoutId: "ov-end-page-1",
            type: .externally,
            onClose: { _ in },
            onError: { _, _ in }
        )
        let afterEndPagePayload: [String: Any] = [
            "events": [
                [
                    "event_type": "user_interaction",
                    "instance_id": "inst-ov-after-end-page",
                    "session_id": "render-session",
                    "data": [
                        "parent_id": "parent-ov",
                        "token": "tok-ov",
                        "page_instance_guid": "pig-ov"
                    ]
                ]
            ]
        ]

        // endPage must leave the launched overlay alone: no PlacementClosed, links and platform
        // events stay active.
        store.endPage(pageScopeId: "page-ov-end-page")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(slotClosedIds.isEmpty)
        XCTAssertTrue(viewClosedIds.isEmpty)

        impl.handleStoreRoktUXEvent(overlayExecuteId, uxEvent: openUrlEvent)
        impl.handleStorePlatformEvent(overlayExecuteId, payload: afterEndPagePayload, cacheProperties: nil)
        waitForCondition { eventsClient.capturedEvent(withInstanceId: "inst-ov-after-end-page") != nil }
        XCTAssertEqual(openedURLs.count, 1)

        // When the overlay closes after endPage, the unmounted slot is not called and Rokt.events
        // receives PlacementClosed once, then execute state is cleaned up.
        impl.handleStoreRoktUXEvent(overlayExecuteId, uxEvent: RoktUXEvent.LayoutClosed(layoutId: "ov-end-page-1"))
        impl.handleStoreRoktUXEvent(overlayExecuteId, uxEvent: RoktUXEvent.LayoutClosed(layoutId: "ov-end-page-1"))
        impl.handleStoreRoktUXEvent(overlayExecuteId, uxEvent: openUrlEvent)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertTrue(slotClosedIds.isEmpty)
        XCTAssertEqual(viewClosedIds, ["ov-end-page-1"])
        XCTAssertEqual(openedURLs.count, 1)
    }

    func testPlacementClosedReachesBothListenersWhenSlotClearsSession() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let fixture = try makeBottomSheetFixture(id: "ov-closed-before-clear")

        let store = impl.placementPageStore
        var launchedExecuteId: String?
        store.onOverlayLaunchedForTesting = { _, selectionId in
            launchedExecuteId = selectionId
        }

        let reqStarted = expectation(description: "Overlay request started")
        httpClient.onRequestCount(1) { reqStarted.fulfill() }

        let target = RecordingSlotTarget()
        var slotClosedIds: [String] = []
        var viewClosedIds: [String] = []
        impl.mapEvents(viewName: "OverlayAlreadyClosedView") { event in
            if let closed = event as? RoktEvent.PlacementClosed, let identifier = closed.identifier {
                viewClosedIds.append(identifier)
            }
        }
        store.setSlotVisibility(pageScopeId: "page-ov-already-closed", slotId: "ov-slot", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "ov-slot",
            pageScopeId: "page-ov-already-closed",
            identifier: "OverlayAlreadyClosedView",
            location: "",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: { event in
                if let closed = event as? RoktEvent.PlacementClosed {
                    slotClosedIds.append(closed.identifier ?? "")
                    impl.clearSession()
                }
            },
            isTriggered: true,
            target: target
        ))

        wait(for: [reqStarted], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { launchedExecuteId != nil }
        let overlayExecuteId = try XCTUnwrap(launchedExecuteId)

        impl.handleStoreRoktUXEvent(
            overlayExecuteId,
            uxEvent: RoktUXEvent.LayoutClosed(layoutId: "ov-closed-before-clear")
        )
        XCTAssertEqual(slotClosedIds, ["ov-closed-before-clear"])
        XCTAssertEqual(viewClosedIds, ["ov-closed-before-clear"])

        // Subsequent clearSession() must not emit a second PlacementClosed for it.
        impl.clearSession()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(slotClosedIds, ["ov-closed-before-clear"])
        XCTAssertEqual(viewClosedIds, ["ov-closed-before-clear"])
    }

    func testInvalidBottomSheetReportsFailureWithoutPlacementReady() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let identifier = "InvalidOverlayView"
        let overlayID = "ov-invalid-layout"
        let base = try baseRenderFixture()
        let template = try XCTUnwrap((base["plugins"] as? [[String: Any]])?.first)
        var wrapper = try makeBottomSheetPlugin(from: template, id: overlayID)
        var plugin = try XCTUnwrap(wrapper["plugin"] as? [String: Any])
        var config = try XCTUnwrap(plugin["config"] as? [String: Any])
        // A creative response needs an offer context and cannot render directly inside a sheet.
        config["outer_layout_schema"] = """
        {"layout":{"type":"BottomSheet","node":{"allowBackdropToClose":true,"children":[
            {"type":"CreativeResponse","node":{"responseKey":"positive","children":[]}}
        ]}}}
        """
        plugin["config"] = config
        wrapper["plugin"] = plugin
        let invalidFixture = try encodeFixture(base: base, plugins: [wrapper])

        let requestStarted = expectation(description: "Overlay request started")
        httpClient.onRequestCount(1) { requestStarted.fulfill() }

        let slotFailure = expectation(description: "Slot received overlay failure")
        let viewFailure = expectation(description: "View listener received overlay failure")
        func verify(_ event: RoktEvent, failureExpectation: XCTestExpectation) {
            XCTAssertFalse(event is RoktEvent.PlacementReady)
            if let failure = event as? RoktEvent.PlacementFailure {
                XCTAssertEqual(failure.identifier, overlayID)
                failureExpectation.fulfill()
            }
        }
        impl.mapEvents(viewName: identifier) { verify($0, failureExpectation: viewFailure) }

        let target = RecordingSlotTarget()
        store.setSlotVisibility(pageScopeId: "page-ov-invalid", slotId: "ov-slot", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "ov-slot",
            pageScopeId: "page-ov-invalid",
            identifier: identifier,
            location: "",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: { verify($0, failureExpectation: slotFailure) },
            isTriggered: true,
            target: target
        ))

        wait(for: [requestStarted], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: invalidFixture)
        wait(for: [slotFailure, viewFailure], timeout: 5.0)
    }

    func testClearSessionFromPlacementReadyLeavesQueuedBottomSheetVisibleUntilClose() throws {
        final class RecordingHostViewController: UIViewController {
            var presentedControllers: [UIViewController] = []

            override func present(
                _ viewControllerToPresent: UIViewController,
                animated flag: Bool,
                completion: (() -> Void)? = nil
            ) {
                presentedControllers.append(viewControllerToPresent)
                super.present(viewControllerToPresent, animated: flag, completion: completion)
            }
        }

        let foregroundWindowScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
        let window: UIWindow
        if let windowScene = foregroundWindowScene {
            window = UIWindow(windowScene: windowScene)
            window.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 812))
        }
        let host = RecordingHostViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            host.dismiss(animated: false)
            window.rootViewController = nil
            window.isHidden = true
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let fixture = try makeBottomSheetFixture(id: "ov-ready-clear-1")

        let store = impl.placementPageStore
        var launchedExecuteId: String?
        store.onOverlayLaunchedForTesting = { _, executeId in
            launchedExecuteId = executeId
        }
        let reqStarted = expectation(description: "Hosted bottom sheet request started")
        httpClient.onRequestCount(1) { reqStarted.fulfill() }

        let target = RecordingSlotTarget()
        var slotReadyIds: [String] = []
        var viewReadyIds: [String] = []
        var slotInteractiveIds: [String] = []
        var viewInteractiveIds: [String] = []
        var slotClosedIds: [String] = []
        var viewClosedIds: [String] = []

        impl.mapEvents(viewName: "OverlayReadyClearView") { event in
            if let ready = event as? RoktEvent.PlacementReady {
                viewReadyIds.append(ready.identifier ?? "")
            } else if let interactive = event as? RoktEvent.PlacementInteractive {
                viewInteractiveIds.append(interactive.identifier ?? "")
            } else if let closed = event as? RoktEvent.PlacementClosed {
                viewClosedIds.append(closed.identifier ?? "")
            }
        }

        store.registerHostController(pageScopeId: "page-ov-ready-clear", hostController: host)
        store.setSlotVisibility(pageScopeId: "page-ov-ready-clear", slotId: "ov-slot", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "ov-slot",
            pageScopeId: "page-ov-ready-clear",
            identifier: "OverlayReadyClearView",
            location: "",
            attributes: [:],
            config: nil,
            placementOptions: nil,
            onEvent: { event in
                if let ready = event as? RoktEvent.PlacementReady {
                    slotReadyIds.append(ready.identifier ?? "")
                    impl.clearSession()
                } else if let closed = event as? RoktEvent.PlacementClosed {
                    slotClosedIds.append(closed.identifier ?? "")
                } else if let interactive = event as? RoktEvent.PlacementInteractive {
                    slotInteractiveIds.append(interactive.identifier ?? "")
                }
            },
            isTriggered: true,
            target: target
        ))

        wait(for: [reqStarted], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition {
            launchedExecuteId != nil && slotReadyIds == ["ov-ready-clear-1"]
        }

        XCTAssertEqual(slotReadyIds, ["ov-ready-clear-1"])
        XCTAssertTrue(viewReadyIds.isEmpty)
        XCTAssertTrue(slotClosedIds.isEmpty)
        XCTAssertTrue(viewClosedIds.isEmpty)

        if foregroundWindowScene != nil {
            waitForCondition {
                host.presentedViewController != nil && slotInteractiveIds == ["ov-ready-clear-1"]
            }

            XCTAssertEqual(host.presentedControllers.count, 1)
            XCTAssertNotNil(host.presentedViewController)
            XCTAssertEqual(slotInteractiveIds, ["ov-ready-clear-1"])
            XCTAssertEqual(viewInteractiveIds, ["ov-ready-clear-1"])
            XCTAssertTrue(slotClosedIds.isEmpty)
            XCTAssertTrue(viewClosedIds.isEmpty)

            // Closing the visible sheet emits PlacementClosed once to the mounted trigger slot and Rokt.events.
            if #available(iOS 15.0, *),
               let roktVC = host.presentedViewController as? RoktUXSwiftUIViewController {
                roktVC.closeModal()
            } else {
                host.dismiss(animated: false)
            }
            waitForCondition {
                slotClosedIds == ["ov-ready-clear-1"] && viewClosedIds == ["ov-ready-clear-1"]
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        } else {
            // Hostless SPM xctest has no foreground UIWindowScene for RoktUXPresentationResolver.keyWindow();
            // verify the launched overlay execute remains active after clearSession() and forwards interactive
            // and close events once until cleaned up.
            let overlayExecuteId = try XCTUnwrap(launchedExecuteId)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            impl.handleStoreRoktUXEvent(
                overlayExecuteId,
                uxEvent: RoktUXEvent.LayoutInteractive(layoutId: "ov-ready-clear-1")
            )
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(slotInteractiveIds, ["ov-ready-clear-1"])
            XCTAssertEqual(viewInteractiveIds, ["ov-ready-clear-1"])
            XCTAssertTrue(slotClosedIds.isEmpty)
            XCTAssertTrue(viewClosedIds.isEmpty)

            impl.handleStoreRoktUXEvent(
                overlayExecuteId,
                uxEvent: RoktUXEvent.LayoutClosed(layoutId: "ov-ready-clear-1")
            )
            impl.handleStoreRoktUXEvent(
                overlayExecuteId,
                uxEvent: RoktUXEvent.LayoutClosed(layoutId: "ov-ready-clear-1")
            )
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        XCTAssertEqual(slotClosedIds, ["ov-ready-clear-1"])
        XCTAssertEqual(viewClosedIds, ["ov-ready-clear-1"])
    }

    func testPurchaseFinalizedSurvivesStoreCleanupUntilFinishInstantPurchase() throws {
        func makePurchasePayload(eventType: String, instanceId: String) -> [String: Any] {
            [
                "events": [
                    [
                        "event_type": eventType,
                        "instance_id": instanceId,
                        "session_id": "render-session",
                        "data": [
                            "parent_id": "parent-purchase",
                            "token": "tok-purchase",
                            "page_instance_guid": "pig-purchase"
                        ]
                    ]
                ]
            ]
        }

        // Verify both deferred (overlay close / endPage) and immediate (invalidateEntry) cleanup
        // keep the state bag and platform-event routing while instantPurchaseInitiated is true,
        // and clean up once finishInstantPurchase runs.
        for deferPlatformEventCleanup in [true, false] {
            let httpClient = ControlledOffersHTTPClient()
            let eventsClient = MockTxnEventsHTTPClient()
            let impl = makeRealImplementation(httpClient: httpClient)
            impl.makeTxnEventServiceOverride = { requestedTagId in
                TxnEventService(
                    environment: .Prod,
                    accountId: requestedTagId,
                    sdkVersion: "5.7.0",
                    sessionManager: TxnSessionManager(),
                    httpClient: eventsClient,
                    baseBackoff: 0,
                    sleep: { _ in }
                )
            }
            impl.processedEvents = PlatformEventProcessor(stateBagManager: impl.stateManager)

            let executeId = "store-purchase-\(deferPlatformEventCleanup ? "deferred" : "immediate")"
            var receivedFailureEvents: [RoktEvent.CartItemInstantPurchaseFailure] = []
            var receivedDismissals = 0
            impl.registerStoreExecuteState(executeId, attributes: [:])
            let bag = ExecuteStateBag(uxHelper: RoktUX(), onRoktEvent: { event in
                if let failure = event as? RoktEvent.CartItemInstantPurchaseFailure {
                    receivedFailureEvents.append(failure)
                } else if event is RoktEvent.InstantPurchaseDismissal {
                    receivedDismissals += 1
                }
            })
            bag.loadedPlacements = 1
            impl.stateManager.addState(id: executeId, state: bag)

            impl.handleStorePlatformEvent(
                executeId,
                payload: makePurchasePayload(
                    eventType: "cart_item_instant_purchase_initiated",
                    instanceId: "inst-init-\(executeId)"
                ),
                cacheProperties: nil
            )
            XCTAssertTrue(impl.stateManager.getState(id: executeId)?.instantPurchaseInitiated == true)

            impl.cleanupStoreExecuteState(
                for: executeId,
                deferPlatformEventCleanup: deferPlatformEventCleanup
            )

            // State bag survives cleanup while purchase is in flight, so purchaseFinalized runs.
            XCTAssertNotNil(impl.stateManager.find(where: \.instantPurchaseInitiated))
            impl.purchaseFinalized(identifier: "layout-1", catalogItemId: "cat-1", success: false)
            XCTAssertEqual(receivedFailureEvents.count, 1)

            if deferPlatformEventCleanup {
                // A close or page end still sends its buffered signals during the grace window.
                let graceInstanceId = "inst-grace-\(executeId)"
                impl.handleStorePlatformEvent(
                    executeId,
                    payload: makePurchasePayload(eventType: "dismissal", instanceId: graceInstanceId),
                    cacheProperties: nil
                )
                waitForCondition { eventsClient.capturedEvent(withInstanceId: graceInstanceId) != nil }
                XCTAssertNotNil(eventsClient.capturedEvent(withInstanceId: graceInstanceId))
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            }

            // Non-purchase interactions are rejected once cleanup enters purchase-only draining.
            let nonPurchaseInstanceId = "inst-non-purchase-\(executeId)"
            impl.handleStorePlatformEvent(
                executeId,
                payload: makePurchasePayload(
                    eventType: "user_interaction",
                    instanceId: nonPurchaseInstanceId
                ),
                cacheProperties: nil
            )
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertNil(eventsClient.capturedEvent(withInstanceId: nonPurchaseInstanceId))

            // A dismissed purchase is still routed while draining.
            let purchaseDismissalInstanceId = "inst-purchase-dismissal-\(executeId)"
            impl.handleStorePlatformEvent(
                executeId,
                payload: makePurchasePayload(eventType: "instant_purchase_dismissal", instanceId: purchaseDismissalInstanceId),
                cacheProperties: nil
            )
            waitForCondition { eventsClient.capturedEvent(withInstanceId: purchaseDismissalInstanceId) != nil }
            XCTAssertNotNil(eventsClient.capturedEvent(withInstanceId: purchaseDismissalInstanceId))
            XCTAssertEqual(receivedDismissals, 1)

            // Finalization platform event is still routed and clears the deferred cleanup state.
            let finalizedInstanceId = "inst-finalized-\(executeId)"
            impl.handleStorePlatformEvent(
                executeId,
                payload: makePurchasePayload(
                    eventType: "cart_item_instant_purchase",
                    instanceId: finalizedInstanceId
                ),
                cacheProperties: nil
            )
            waitForCondition { eventsClient.capturedEvent(withInstanceId: finalizedInstanceId) != nil }
            XCTAssertNotNil(eventsClient.capturedEvent(withInstanceId: finalizedInstanceId))
            XCTAssertNil(impl.stateManager.getState(id: executeId))
            XCTAssertNil(impl.stateManager.find(where: \.instantPurchaseInitiated))

            // After the post-finalization grace window expires, subsequent platform events drop.
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            let droppedInstanceId = "inst-dropped-\(executeId)"
            impl.handleStorePlatformEvent(
                executeId,
                payload: makePurchasePayload(
                    eventType: "user_interaction",
                    instanceId: droppedInstanceId
                ),
                cacheProperties: nil
            )
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertNil(eventsClient.capturedEvent(withInstanceId: droppedInstanceId))
        }
    }

    func testLatePurchaseEventsAfterStoreSheetClosesReachTriggerSlotAndViewListeners() throws {
        // Each outcome finishes the purchase, so each runs against its own selection.
        for succeeded in [false, true] {
            let httpClient = ControlledOffersHTTPClient()
            let impl = makeRealImplementation(httpClient: httpClient)
            let store = impl.placementPageStore
            var overlayExecuteId: String?
            store.onOverlayLaunchedForTesting = { _, executeId in overlayExecuteId = executeId }
            var viewClosed = 0
            var viewHides = 0
            var viewSuccesses = 0
            var viewFailures = 0
            var slotHides = 0
            var slotOutcomes = 0
            impl.mapEvents(viewName: "PurchaseSheetView") { event in
                if event is RoktEvent.PlacementClosed {
                    viewClosed += 1
                } else if event is RoktEvent.HideLoadingIndicator {
                    viewHides += 1
                } else if event is RoktEvent.CartItemInstantPurchase {
                    viewSuccesses += 1
                } else if event is RoktEvent.CartItemInstantPurchaseFailure {
                    viewFailures += 1
                }
            }
            let reqStarted = expectation(description: "Store sheet request started")
            httpClient.onRequestCount(1) { reqStarted.fulfill() }

            store.setSlotVisibility(pageScopeId: "page-purchase-sheet", slotId: "purchase-slot", isVisible: true)
            store.attachSlot(PlacementSlotRegistration(
                slotId: "purchase-slot",
                pageScopeId: "page-purchase-sheet",
                identifier: "PurchaseSheetView",
                location: "",
                attributes: [:],
                config: nil,
                placementOptions: nil,
                onEvent: { event in
                    if event is RoktEvent.HideLoadingIndicator {
                        slotHides += 1
                    } else if event is RoktEvent.CartItemInstantPurchase || event is RoktEvent.CartItemInstantPurchaseFailure {
                        slotOutcomes += 1
                    }
                },
                isTriggered: true,
                target: RecordingSlotTarget()
            ))
            wait(for: [reqStarted], timeout: 5.0)
            httpClient.request(at: 0).complete(statusCode: 200, data: try makeBottomSheetFixture(id: "sheet-purchase-1"))
            waitForCondition { overlayExecuteId != nil }
            let executeId = try XCTUnwrap(overlayExecuteId)

            // The user starts a purchase in the sheet and closes it before the purchase finishes.
            impl.stateManager.initiateInstantPurchase(id: executeId)
            impl.handleStoreRoktUXEvent(executeId, uxEvent: RoktUXEvent.LayoutClosed(layoutId: "sheet-purchase-1"))
            waitForCondition { viewClosed == 1 }
            // A forward-payment response hides the loading indicator it showed, even after the sheet closed.
            let hidesBeforeResponse = viewHides
            let slotHidesBeforeResponse = slotHides
            impl.stateManager.getState(id: executeId)?.onRoktEvent?(RoktEvent.HideLoadingIndicator())
            waitForCondition { viewHides == hidesBeforeResponse + 1 }
            XCTAssertEqual(viewHides, hidesBeforeResponse + 1)
            XCTAssertEqual(slotHides, slotHidesBeforeResponse + 1)
            if succeeded {
                impl.handleDevicePayPaymentCompletion(
                    executeId: executeId,
                    event: RoktUXEvent.CartItemDevicePay(
                        layoutId: "sheet-purchase-1",
                        name: "Test item",
                        cartItemId: "cart-1",
                        catalogItemId: "catalog-1",
                        currency: "USD",
                        description: "desc",
                        linkedProductId: nil,
                        providerData: "{}",
                        quantity: 1,
                        totalPrice: 9.99,
                        unitPrice: 9.99,
                        paymentProvider: .stripe,
                        transactionData: nil
                    ),
                    result: .succeeded(transactionId: "transaction-1")
                )
            } else {
                impl.purchaseFinalized(identifier: "sheet-purchase-1", catalogItemId: "catalog-1", success: false)
            }
            waitForCondition { viewSuccesses + viewFailures == 1 }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            XCTAssertEqual(viewClosed, 1)
            XCTAssertEqual(viewSuccesses, succeeded ? 1 : 0)
            XCTAssertEqual(viewFailures, succeeded ? 0 : 1)
            XCTAssertEqual(slotOutcomes, 1)
        }
    }

    func testOptOutSetterInvalidationIsTerminalEvenAfterOptingBackInAndNewScreenHonoursActiveOptOut() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let base = try baseRenderFixture()
        let templatePlugins = try XCTUnwrap(base["plugins"] as? [[String: Any]])
        let template = try XCTUnwrap(templatePlugins.first)
        let embeddedTop = try makeEmbeddedPlugin(from: template, id: "p-optout-emb-top", selector: "TopBanner")
        let embeddedBottom = try makeEmbeddedPlugin(from: template, id: "p-optout-emb-bottom", selector: "BottomCard")
        let overlay = try makeBottomSheetPlugin(from: template, id: "p-optout-ov")
        let mixedFixture = try encodeFixture(base: base, plugins: [embeddedTop, embeddedBottom, overlay])

        var launchedOverlays: [PlacementPageKey] = []
        store.onOverlayLaunchedForTesting = { key, _ in
            launchedOverlays.append(key)
        }

        var postInvalidationShowLoadingCount = 0
        var trackPostInvalidationEvents = false
        impl.mapEvents(viewName: "OptOutTerminalView") { event in
            if trackPostInvalidationEvents, event is RoktEvent.ShowLoadingIndicator {
                postInvalidationShowLoadingCount += 1
            }
        }

        let key = PlacementPageKey(pageScopeId: "page-optout-term", identifier: "OptOutTerminalView")
        let target = RecordingSlotTarget()
        let siblingTarget = RecordingSlotTarget()
        let req1Started = expectation(description: "Initial request started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }

        // Keep host covered so the overlay stays pending while both embedded slices render.
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s1",
            pageScopeId: "page-optout-term",
            identifier: "OptOutTerminalView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: target
        ))
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s2-mounted",
            pageScopeId: "page-optout-term",
            identifier: "OptOutTerminalView",
            location: "BottomCard",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: siblingTarget
        ))
        wait(for: [req1Started], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: mixedFixture)
        waitForCondition { target.isRendered && siblingTarget.isRendered && store.hasPendingOverlay(for: key) }
        XCTAssertTrue(target.isRendered)
        XCTAssertTrue(siblingTarget.isRendered)
        XCTAssertTrue(store.hasPendingOverlay(for: key))

        trackPostInvalidationEvents = true
        impl.setPrivacyControl(RoktPrivacyControl(noTargeting: true))
        XCTAssertFalse(target.isRendered)
        XCTAssertFalse(siblingTarget.isRendered)
        XCTAssertFalse(store.hasPendingOverlay(for: key))

        // Making the host visible after invalidation must not launch the discarded pending overlay.
        store.setSlotVisibility(pageScopeId: "page-optout-term", slotId: "s1", isVisible: true)
        XCTAssertTrue(launchedOverlays.isEmpty)

        // Opting back in must not revive the invalidated screen across re-trigger, sibling trigger, or re-attach.
        impl.setPrivacyControl(RoktPrivacyControl(noTargeting: false))
        store.triggerSlot(
            pageScopeId: "page-optout-term",
            identifier: "OptOutTerminalView",
            slotId: "s1",
            isTriggered: false,
            attributes: ["email": "shopper@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-optout-term",
            identifier: "OptOutTerminalView",
            slotId: "s1",
            isTriggered: true,
            attributes: ["email": "shopper@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-optout-term",
            identifier: "OptOutTerminalView",
            slotId: "s2-mounted",
            isTriggered: false,
            attributes: ["email": "shopper@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-optout-term",
            identifier: "OptOutTerminalView",
            slotId: "s2-mounted",
            isTriggered: true,
            attributes: ["email": "shopper@example.com"]
        )
        store.detachSlot(pageScopeId: "page-optout-term", identifier: "OptOutTerminalView", slotId: "s1")
        let reattached = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s1-back",
            pageScopeId: "page-optout-term",
            identifier: "OptOutTerminalView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: reattached
        ))
        XCTAssertEqual(postInvalidationShowLoadingCount, 0)
        XCTAssertEqual(httpClient.requestCount, 1)
        XCTAssertFalse(siblingTarget.isRendered)
        XCTAssertFalse(reattached.isRendered)
        XCTAssertTrue(launchedOverlays.isEmpty)

        // A new screen instance selects again and honours an active opt-out.
        trackPostInvalidationEvents = false
        impl.setPrivacyControl(RoktPrivacyControl(noTargeting: true))
        let freshTarget = RecordingSlotTarget()
        let req2Started = expectation(description: "New screen instance opted-out request started")
        httpClient.onRequestCount(2) { req2Started.fulfill() }
        store.setSlotVisibility(pageScopeId: "page-optout-fresh", slotId: "s-fresh", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "s-fresh",
            pageScopeId: "page-optout-fresh",
            identifier: "OptOutTerminalView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: freshTarget
        ))
        wait(for: [req2Started], timeout: 5.0)
        XCTAssertEqual(httpClient.requestCount, 2)
        let privacyControlParam = httpClient.request(at: 1).parameters?["privacy_control"] as? [String: Any]
        XCTAssertEqual(privacyControlParam?["no_targeting"] as? Bool, true)
    }

    func testStricterPerCallPrivacyAttributeInvalidationIsTerminalAndCollapsesScrolledOffPlacements() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let fixture = try makeEmbeddedFixture(selectors: [
            (id: "p-top", selector: "TopBanner"),
            (id: "p-bottom", selector: "BottomCard")
        ])

        var viewEvents: [RoktEvent] = []
        impl.mapEvents(viewName: "PerCallPrivacyView") { event in
            viewEvents.append(event)
        }
        var gpcEvents: [RoktEvent] = []
        impl.mapEvents(viewName: "GpcPrivacyView") { event in
            gpcEvents.append(event)
        }

        let topTarget = RecordingSlotTarget()
        let bottomTarget = RecordingSlotTarget()
        let req1Started = expectation(description: "Initial multi-slot request started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-percall-nt", slotId: "top", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "top",
            pageScopeId: "page-percall-nt",
            identifier: "PerCallPrivacyView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: topTarget
        ))
        store.attachSlot(PlacementSlotRegistration(
            slotId: "bottom",
            pageScopeId: "page-percall-nt",
            identifier: "PerCallPrivacyView",
            location: "BottomCard",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: bottomTarget
        ))
        wait(for: [req1Started], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { topTarget.isRendered && bottomTarget.isRendered }
        XCTAssertTrue(topTarget.isRendered)
        XCTAssertTrue(bottomTarget.isRendered)

        // Scroll BottomCard off-screen before invalidation.
        store.detachSlot(pageScopeId: "page-percall-nt", identifier: "PerCallPrivacyView", slotId: "bottom")
        viewEvents.removeAll()

        // Stricter per-call noTargeting from a late slot terminally invalidates the screen.
        let stricterTarget = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "late-nt",
            pageScopeId: "page-percall-nt",
            identifier: "PerCallPrivacyView",
            location: "Footer",
            attributes: ["noTargeting": "true"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: stricterTarget
        ))

        XCTAssertFalse(topTarget.isRendered)
        XCTAssertFalse(stricterTarget.isRendered)

        // Both mounted and scrolled-off placements must emit EmbeddedSizeChanged(0) before PlacementClosed once.
        for (selector, pluginId) in [("TopBanner", "p-top"), ("BottomCard", "p-bottom")] {
            let sizeZeroIndices = viewEvents.indices.filter {
                guard let size = viewEvents[$0] as? RoktEvent.EmbeddedSizeChanged else { return false }
                return size.identifier == selector && size.updatedHeight == 0
            }
            let closedIndices = viewEvents.indices.filter {
                (viewEvents[$0] as? RoktEvent.PlacementClosed)?.identifier == pluginId
            }
            XCTAssertEqual(sizeZeroIndices.count, 1, "Expected one EmbeddedSizeChanged(0) for \(selector)")
            XCTAssertEqual(closedIndices.count, 1, "Expected one PlacementClosed for \(pluginId)")
            if let sizeIdx = sizeZeroIndices.first, let closedIdx = closedIndices.first {
                XCTAssertLessThan(sizeIdx, closedIdx)
            }
        }

        // Re-trigger (false -> true) and scroll-back re-attach must start no request.
        store.triggerSlot(
            pageScopeId: "page-percall-nt",
            identifier: "PerCallPrivacyView",
            slotId: "top",
            isTriggered: false,
            attributes: ["email": "shopper@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-percall-nt",
            identifier: "PerCallPrivacyView",
            slotId: "top",
            isTriggered: true,
            attributes: ["email": "shopper@example.com"]
        )
        let scrolledBackBottom = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "bottom-back",
            pageScopeId: "page-percall-nt",
            identifier: "PerCallPrivacyView",
            location: "BottomCard",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: scrolledBackBottom
        ))
        XCTAssertFalse(viewEvents.contains { $0 is RoktEvent.ShowLoadingIndicator })
        XCTAssertEqual(httpClient.requestCount, 1)
        XCTAssertFalse(scrolledBackBottom.isRendered)

        // Stricter per-call GPC via updateSlotAttributes is also terminal for that screen.
        let gpcTarget = RecordingSlotTarget()
        let req2Started = expectation(description: "GPC page initial request started")
        httpClient.onRequestCount(2) { req2Started.fulfill() }
        store.setSlotVisibility(pageScopeId: "page-percall-gpc", slotId: "g1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "g1",
            pageScopeId: "page-percall-gpc",
            identifier: "GpcPrivacyView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: gpcTarget
        ))
        wait(for: [req2Started], timeout: 5.0)
        httpClient.request(at: 1).complete(statusCode: 200, data: fixture)
        waitForCondition { gpcTarget.isRendered }
        XCTAssertTrue(gpcTarget.isRendered)
        gpcEvents.removeAll()

        store.updateSlotAttributes(
            pageScopeId: "page-percall-gpc",
            identifier: "GpcPrivacyView",
            slotId: "g1",
            attributes: ["gpcEnabled": "true"]
        )
        XCTAssertFalse(gpcTarget.isRendered)

        store.triggerSlot(
            pageScopeId: "page-percall-gpc",
            identifier: "GpcPrivacyView",
            slotId: "g1",
            isTriggered: false,
            attributes: ["email": "shopper@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-percall-gpc",
            identifier: "GpcPrivacyView",
            slotId: "g1",
            isTriggered: true,
            attributes: ["email": "shopper@example.com"]
        )
        XCTAssertFalse(gpcEvents.contains { $0 is RoktEvent.ShowLoadingIndicator })
        XCTAssertEqual(httpClient.requestCount, 2)
        XCTAssertFalse(gpcTarget.isRendered)
    }

    func testStricterPerCallPrivacyIsScopedPerIdentifier() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(httpClient: httpClient)
        let store = impl.placementPageStore
        let fixtureA = try makeEmbeddedFixture(selectors: [(id: "p-cross-a", selector: "TopBanner")])
        let fixtureB = try makeEmbeddedFixture(selectors: [(id: "p-cross-b", selector: "TopBanner")])

        var eventsA: [RoktEvent] = []
        impl.mapEvents(viewName: "IdentifierAView") { event in
            eventsA.append(event)
        }
        var eventsB: [RoktEvent] = []
        impl.mapEvents(viewName: "IdentifierBView") { event in
            eventsB.append(event)
        }

        let targetA = RecordingSlotTarget()
        let req1Started = expectation(description: "Identifier A request started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-cross-id-privacy", slotId: "a1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "a1",
            pageScopeId: "page-cross-id-privacy",
            identifier: "IdentifierAView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetA
        ))
        wait(for: [req1Started], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixtureA)
        waitForCondition { targetA.isRendered }
        XCTAssertTrue(targetA.isRendered)
        eventsA.removeAll()
        eventsB.removeAll()

        let targetB = RecordingSlotTarget()
        let req2Started = expectation(description: "Identifier B request started")
        httpClient.onRequestCount(2) { req2Started.fulfill() }
        store.attachSlot(PlacementSlotRegistration(
            slotId: "b1",
            pageScopeId: "page-cross-id-privacy",
            identifier: "IdentifierBView",
            location: "TopBanner",
            attributes: ["noTargeting": "true"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetB
        ))
        wait(for: [req2Started], timeout: 5.0)
        httpClient.request(at: 1).complete(statusCode: 200, data: fixtureB)
        waitForCondition { targetB.isRendered }

        XCTAssertTrue(targetA.isRendered)
        XCTAssertTrue(targetB.isRendered)
        XCTAssertFalse(eventsA.contains { $0 is RoktEvent.PlacementClosed })
        eventsA.removeAll()
        eventsB.removeAll()

        let stricterTargetA = RecordingSlotTarget()
        store.attachSlot(PlacementSlotRegistration(
            slotId: "a2",
            pageScopeId: "page-cross-id-privacy",
            identifier: "IdentifierAView",
            location: "Footer",
            attributes: ["noTargeting": "true"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: stricterTargetA
        ))

        XCTAssertFalse(targetA.isRendered)
        XCTAssertFalse(stricterTargetA.isRendered)
        XCTAssertTrue(targetB.isRendered)
        XCTAssertFalse(eventsB.contains { $0 is RoktEvent.PlacementClosed })
        let sizeZeroIdx = eventsA.firstIndex {
            guard let size = $0 as? RoktEvent.EmbeddedSizeChanged else { return false }
            return size.identifier == "TopBanner" && size.updatedHeight == 0
        }
        let closedIdx = eventsA.firstIndex { ($0 as? RoktEvent.PlacementClosed)?.identifier == "p-cross-a" }
        XCTAssertNotNil(sizeZeroIdx)
        XCTAssertNotNil(closedIdx)
        if let sizeZeroIdx, let closedIdx {
            XCTAssertLessThan(sizeZeroIdx, closedIdx)
        }

        store.triggerSlot(
            pageScopeId: "page-cross-id-privacy",
            identifier: "IdentifierAView",
            slotId: "a1",
            isTriggered: false,
            attributes: ["email": "shopper@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-cross-id-privacy",
            identifier: "IdentifierAView",
            slotId: "a1",
            isTriggered: true,
            attributes: ["email": "shopper@example.com"]
        )

        XCTAssertFalse(eventsA.contains { $0 is RoktEvent.ShowLoadingIndicator })
        XCTAssertEqual(httpClient.requestCount, 2)
    }

    func testSameAccountReinitPreservesFailedEntryAndIdleSiblingEligibility() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(tagId: "tag-reinit-failed", httpClient: httpClient)
        let store = impl.placementPageStore
        let fixtureA = try makeEmbeddedFixture(selectors: [(id: "p-reinit-a", selector: "TopBanner")])
        let fixtureB = try makeEmbeddedFixture(selectors: [(id: "p-reinit-b", selector: "TopBanner")])

        let targetA = RecordingSlotTarget()
        let targetB = RecordingSlotTarget()
        let req1Started = expectation(description: "Initial failed request started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-reinit-failed", slotId: "a1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "a1",
            pageScopeId: "page-reinit-failed",
            identifier: "FailedView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetA
        ))
        store.attachSlot(PlacementSlotRegistration(
            slotId: "b1",
            pageScopeId: "page-reinit-failed",
            identifier: "IdleSiblingView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: false,
            target: targetB
        ))
        wait(for: [req1Started], timeout: 5.0)

        var failedEvents: [RoktEvent] = []
        impl.mapEvents(viewName: "FailedView") { failedEvents.append($0) }
        httpClient.request(at: 0).complete(statusCode: 500, data: Data())
        waitForCondition { failedEvents.contains { $0 is RoktEvent.PlacementFailure } }

        impl.initWith(roktTagId: "tag-reinit-failed", mParticleKitDetails: nil)

        let req2Started = expectation(description: "Idle sibling request started after re-init")
        httpClient.onRequestCount(2) { req2Started.fulfill() }
        store.triggerSlot(
            pageScopeId: "page-reinit-failed",
            identifier: "IdleSiblingView",
            slotId: "b1",
            isTriggered: true,
            attributes: ["email": "shopper@example.com"]
        )
        wait(for: [req2Started], timeout: 5.0)
        httpClient.request(at: 1).complete(statusCode: 200, data: fixtureB)
        waitForCondition { targetB.isRendered }
        XCTAssertTrue(targetB.isRendered)

        let req3Started = expectation(description: "Transiently failed entry retried after re-init")
        httpClient.onRequestCount(3) { req3Started.fulfill() }
        store.triggerSlot(
            pageScopeId: "page-reinit-failed",
            identifier: "FailedView",
            slotId: "a1",
            isTriggered: false,
            attributes: ["email": "shopper@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-reinit-failed",
            identifier: "FailedView",
            slotId: "a1",
            isTriggered: true,
            attributes: ["email": "shopper@example.com"]
        )
        wait(for: [req3Started], timeout: 5.0)
        httpClient.request(at: 2).complete(statusCode: 200, data: fixtureA)
        waitForCondition { targetA.isRendered }
        XCTAssertTrue(targetA.isRendered)
    }

    func testSameAccountReinitClosesRenderedAndLoadingEntriesWithoutBlockingIdleSiblings() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(tagId: "tag-reinit-rendered", httpClient: httpClient)
        let store = impl.placementPageStore
        let fixtureA = try makeEmbeddedFixture(selectors: [(id: "p-reinit-ready", selector: "TopBanner")])
        let fixtureB = try makeEmbeddedFixture(selectors: [(id: "p-reinit-loading", selector: "TopBanner")])
        let fixtureC = try makeEmbeddedFixture(selectors: [(id: "p-reinit-idle", selector: "TopBanner")])

        var eventsA: [RoktEvent] = []
        impl.mapEvents(viewName: "ReinitRenderedView") { eventsA.append($0) }
        var eventsB: [RoktEvent] = []
        impl.mapEvents(viewName: "ReinitLoadingView") { eventsB.append($0) }

        let targetA = RecordingSlotTarget()
        let targetB = RecordingSlotTarget()
        let targetC = RecordingSlotTarget()
        let req1Started = expectation(description: "Rendered entry request started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-reinit-active", slotId: "a1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "a1",
            pageScopeId: "page-reinit-active",
            identifier: "ReinitRenderedView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetA
        ))
        wait(for: [req1Started], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixtureA)
        waitForCondition { targetA.isRendered }
        XCTAssertTrue(targetA.isRendered)

        let req2Started = expectation(description: "Loading entry request started")
        httpClient.onRequestCount(2) { req2Started.fulfill() }
        store.attachSlot(PlacementSlotRegistration(
            slotId: "b1",
            pageScopeId: "page-reinit-active",
            identifier: "ReinitLoadingView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetB
        ))
        wait(for: [req2Started], timeout: 5.0)

        store.attachSlot(PlacementSlotRegistration(
            slotId: "c1",
            pageScopeId: "page-reinit-active",
            identifier: "ReinitIdleView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: false,
            target: targetC
        ))

        eventsA.removeAll()
        eventsB.removeAll()

        impl.initWith(roktTagId: "tag-reinit-rendered", mParticleKitDetails: nil)

        XCTAssertFalse(targetA.isRendered)
        XCTAssertTrue(store.hasActiveEntry(
            for: PlacementPageKey(pageScopeId: "page-reinit-active", identifier: "ReinitRenderedView")
        ))
        XCTAssertTrue(store.hasActiveEntry(
            for: PlacementPageKey(pageScopeId: "page-reinit-active", identifier: "ReinitLoadingView")
        ))
        let sizeZeroIdx = eventsA.firstIndex {
            guard let size = $0 as? RoktEvent.EmbeddedSizeChanged else { return false }
            return size.identifier == "TopBanner" && size.updatedHeight == 0
        }
        let closedIdx = eventsA.firstIndex { ($0 as? RoktEvent.PlacementClosed)?.identifier == "p-reinit-ready" }
        XCTAssertNotNil(sizeZeroIdx)
        XCTAssertNotNil(closedIdx)
        if let sizeZeroIdx, let closedIdx {
            XCTAssertLessThan(sizeZeroIdx, closedIdx)
        }
        XCTAssertTrue(eventsB.contains { $0 is RoktEvent.HideLoadingIndicator })

        let req3Started = expectation(description: "Idle sibling request started after active re-init")
        httpClient.onRequestCount(3) { req3Started.fulfill() }
        store.triggerSlot(
            pageScopeId: "page-reinit-active",
            identifier: "ReinitIdleView",
            slotId: "c1",
            isTriggered: true,
            attributes: ["email": "shopper@example.com"]
        )
        wait(for: [req3Started], timeout: 5.0)
        httpClient.request(at: 2).complete(statusCode: 200, data: fixtureC)
        waitForCondition { targetC.isRendered }
        XCTAssertTrue(targetC.isRendered)

        let req4Started = expectation(description: "Closed rendered entry request started on re-trigger")
        httpClient.onRequestCount(4) { req4Started.fulfill() }
        store.triggerSlot(
            pageScopeId: "page-reinit-active",
            identifier: "ReinitRenderedView",
            slotId: "a1",
            isTriggered: false,
            attributes: ["email": "shopper@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-reinit-active",
            identifier: "ReinitRenderedView",
            slotId: "a1",
            isTriggered: true,
            attributes: ["email": "shopper@example.com"]
        )
        wait(for: [req4Started], timeout: 5.0)
        XCTAssertEqual(httpClient.requestCount, 4)
        guard httpClient.requestCount == 4 else { return }
        httpClient.request(at: 3).complete(statusCode: 200, data: fixtureA)
        waitForCondition { targetA.isRendered }
        XCTAssertTrue(targetA.isRendered)

        let req5Started = expectation(description: "Closed loading entry request started on re-trigger")
        httpClient.onRequestCount(5) { req5Started.fulfill() }
        store.triggerSlot(
            pageScopeId: "page-reinit-active",
            identifier: "ReinitLoadingView",
            slotId: "b1",
            isTriggered: false,
            attributes: ["email": "shopper@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-reinit-active",
            identifier: "ReinitLoadingView",
            slotId: "b1",
            isTriggered: true,
            attributes: ["email": "shopper@example.com"]
        )
        wait(for: [req5Started], timeout: 5.0)
        XCTAssertEqual(httpClient.requestCount, 5)
        guard httpClient.requestCount == 5 else { return }
        httpClient.request(at: 4).complete(statusCode: 200, data: fixtureB)
        waitForCondition { targetB.isRendered }
        XCTAssertTrue(targetB.isRendered)
    }

    func testSameAccountReinitBeforeQueuedOffMainPrivacyInvalidationStaysTerminal() throws {
        let httpClient = ControlledOffersHTTPClient()
        let impl = makeRealImplementation(tagId: "tag-reinit-privacy-race", httpClient: httpClient)
        let store = impl.placementPageStore
        let fixture = try makeEmbeddedFixture(selectors: [(id: "p-reinit-priv-race", selector: "TopBanner")])

        var postInvalidationShowLoadingCount = 0
        var trackPostInvalidationEvents = false
        for viewName in ["ReinitPrivacyRaceView", "ReinitPrivacyRaceSiblingView"] {
            impl.mapEvents(viewName: viewName) { event in
                if trackPostInvalidationEvents, event is RoktEvent.ShowLoadingIndicator {
                    postInvalidationShowLoadingCount += 1
                }
            }
        }

        let targetA = RecordingSlotTarget()
        let targetB = RecordingSlotTarget()
        let req1Started = expectation(description: "Initial rendered request started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }

        store.setSlotVisibility(pageScopeId: "page-reinit-privacy-race", slotId: "a1", isVisible: true)
        store.attachSlot(PlacementSlotRegistration(
            slotId: "a1",
            pageScopeId: "page-reinit-privacy-race",
            identifier: "ReinitPrivacyRaceView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: true,
            target: targetA
        ))
        store.attachSlot(PlacementSlotRegistration(
            slotId: "b1",
            pageScopeId: "page-reinit-privacy-race",
            identifier: "ReinitPrivacyRaceSiblingView",
            location: "TopBanner",
            attributes: ["email": "shopper@example.com"],
            config: nil,
            placementOptions: nil,
            onEvent: nil,
            isTriggered: false,
            target: targetB
        ))
        wait(for: [req1Started], timeout: 5.0)
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        waitForCondition { targetA.isRendered }
        XCTAssertTrue(targetA.isRendered)

        trackPostInvalidationEvents = true

        // Apply opt-out off-main so its store invalidation is queued asynchronously on main,
        // then run same-account initWith synchronously on main before that queued task executes.
        let offMainDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            impl.setPrivacyControl(RoktPrivacyControl(noTargeting: true))
            offMainDone.signal()
        }
        XCTAssertEqual(offMainDone.wait(timeout: .now() + 5.0), .success)

        impl.initWith(roktTagId: "tag-reinit-privacy-race", mParticleKitDetails: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertFalse(targetA.isRendered)

        store.triggerSlot(
            pageScopeId: "page-reinit-privacy-race",
            identifier: "ReinitPrivacyRaceView",
            slotId: "a1",
            isTriggered: false,
            attributes: ["email": "shopper@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-reinit-privacy-race",
            identifier: "ReinitPrivacyRaceView",
            slotId: "a1",
            isTriggered: true,
            attributes: ["email": "shopper@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-reinit-privacy-race",
            identifier: "ReinitPrivacyRaceSiblingView",
            slotId: "b1",
            isTriggered: true,
            attributes: ["email": "shopper@example.com"]
        )

        impl.setPrivacyControl(RoktPrivacyControl(noTargeting: false))
        store.triggerSlot(
            pageScopeId: "page-reinit-privacy-race",
            identifier: "ReinitPrivacyRaceView",
            slotId: "a1",
            isTriggered: false,
            attributes: ["email": "shopper@example.com"]
        )
        store.triggerSlot(
            pageScopeId: "page-reinit-privacy-race",
            identifier: "ReinitPrivacyRaceView",
            slotId: "a1",
            isTriggered: true,
            attributes: ["email": "shopper@example.com"]
        )

        XCTAssertEqual(postInvalidationShowLoadingCount, 0)
        XCTAssertEqual(httpClient.requestCount, 1)
        XCTAssertFalse(targetA.isRendered)
        XCTAssertFalse(targetB.isRendered)
    }
}
