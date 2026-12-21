import Combine
import Foundation
import RoktContracts
import SwiftUI
import UIKit
import XCTest
@testable import Rokt_Widget
@testable internal import RoktUXHelper

final class TestRoktLayoutDeferredPreparation: XCTestCase {

    private struct RecordedExecution {
        let viewName: String?
        let attributes: [String: String]
        let layout: LayoutLoader?
        let hasConfig: Bool
        let timestamp: Int64?
        let hasEventHandler: Bool
        let eventHandler: ((RoktEvent) -> Void)?
        let replaceInFlightLayout: Bool
        let hasIdleRetry: Bool
    }

    private final class RecordingRoktImplementation: RoktInternalImplementation {
        var executions: [RecordedExecution] = []
        var shouldAcceptExecute = true
        var pendingIdleRetries: [() -> Void] = []
        var onExecute: (() -> Void)?

        @discardableResult
        override func swiftUiExecute(
            viewName: String? = nil,
            attributes: [String: String],
            layout: LayoutLoader? = nil,
            config: RoktConfig? = nil,
            placementOptions: RoktPlacementOptions? = nil,
            onRoktEvent: ((RoktEvent) -> Void)? = nil,
            replaceInFlightLayout: Bool = true,
            onIdleRetry: (() -> Void)? = nil,
            expectedSessionGeneration: UInt64? = nil
        ) -> Bool {
            executions.append(
                RecordedExecution(
                    viewName: viewName,
                    attributes: attributes,
                    layout: layout,
                    hasConfig: config != nil,
                    timestamp: placementOptions?.jointSdkSelectPlacements,
                    hasEventHandler: onRoktEvent != nil,
                    eventHandler: onRoktEvent,
                    replaceInFlightLayout: replaceInFlightLayout,
                    hasIdleRetry: onIdleRetry != nil
                )
            )
            if !shouldAcceptExecute, let onIdleRetry {
                pendingIdleRetries.append(onIdleRetry)
            }
            onExecute?()
            return shouldAcceptExecute
        }

        func drainIdleRetries() {
            let retries = pendingIdleRetries
            pendingIdleRetries.removeAll()
            retries.forEach { $0() }
        }
    }

    private struct PendingOffersRequest {
        let url: URL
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

        func requestIfPresent(at index: Int) -> PendingOffersRequest? {
            lock.withLock {
                guard pendingRequests.indices.contains(index) else { return nil }
                return pendingRequests[index]
            }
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
            let request = PendingOffersRequest(
                url: url,
                completionQueue: completionQueue,
                completionHandler: completionHandler
            )
            let readyWaiters: [() -> Void] = lock.withLock {
                pendingRequests.append(request)
                let count = pendingRequests.count
                let ready = waiters.filter { $0.count <= count }.map(\.handler)
                waiters.removeAll { $0.count <= count }
                return ready
            }
            readyWaiters.forEach { $0() }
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

    private final class SpyLayoutLoader: LayoutLoader {
        var loadCount = 0
        var onLoad: (() -> Void)?

        func load<Content: View>(
            onSizeChanged: @escaping ((CGFloat) -> Void),
            @ViewBuilder injectedView: @escaping () -> Content
        ) {
            loadCount += 1
            onLoad?()
        }

        func updateEmbeddedSize(_ size: CGFloat) {}

        func closeEmbedded() {}
    }

    private final class HostController: ObservableObject {
        @Published var isMounted = true
        @Published var sdkTriggered: Bool
        var bindingWrites: [Bool] = []

        init(sdkTriggered: Bool) {
            self.sdkTriggered = sdkTriggered
        }
    }

    private struct MountedHostView: View {
        @ObservedObject var controller: HostController
        let identifier: String
        let location: String
        let config: RoktConfig?
        let placementOptions: RoktPlacementOptions?
        let onEvent: ((RoktEvent) -> Void)?
        let onDisappear: (() -> Void)?
        let prepareAttributes: (@escaping ([String: String]?) -> Void) -> Void

        var body: some View {
            let binding = Binding<Bool>(
                get: { controller.sdkTriggered },
                set: { newValue in
                    controller.bindingWrites.append(newValue)
                    controller.sdkTriggered = newValue
                }
            )
            Group {
                if controller.isMounted {
                    RoktLayout(
                        sdkTriggered: binding,
                        identifier: identifier,
                        location: location,
                        deferredAttributes: RoktLayoutDeferredAttributes(prepareAttributes),
                        config: config,
                        placementOptions: placementOptions,
                        onEvent: onEvent
                    )
                    .onDisappear {
                        onDisappear?()
                    }
                } else {
                    EmptyView()
                }
            }
        }
    }

    private var originalImplementation: RoktInternalImplementation!
    private var recordingImplementation: RecordingRoktImplementation!
    private var activeWindow: UIWindow?

    override func setUp() {
        super.setUp()
        originalImplementation = Rokt.shared.roktImplementation
        recordingImplementation = RecordingRoktImplementation()
        Rokt.shared.roktImplementation = recordingImplementation
    }

    override func tearDown() {
        activeWindow?.isHidden = true
        activeWindow?.rootViewController = nil
        activeWindow = nil
        Rokt.shared.roktImplementation = originalImplementation
        recordingImplementation = nil
        originalImplementation = nil
        super.tearDown()
    }

    private func mountHost(
        controller: HostController,
        identifier: String = "OrderComplete",
        location: String = "Location1",
        config: RoktConfig? = nil,
        placementOptions: RoktPlacementOptions? = nil,
        onEvent: ((RoktEvent) -> Void)? = nil,
        onDisappear: (() -> Void)? = nil,
        prepareAttributes: @escaping (@escaping ([String: String]?) -> Void) -> Void
    ) {
        let rootView = MountedHostView(
            controller: controller,
            identifier: identifier,
            location: location,
            config: config,
            placementOptions: placementOptions,
            onEvent: onEvent,
            onDisappear: onDisappear,
            prepareAttributes: prepareAttributes
        )
        let host = UIHostingController(rootView: rootView)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        activeWindow = window
    }

    private func drainMainRunLoop() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    private func waitForMainQueueBarrier(description: String = "Main queue barrier") {
        let barrier = expectation(description: description)
        DispatchQueue.main.async {
            barrier.fulfill()
        }
        wait(for: [barrier], timeout: 5.0)
    }

    private func makeRealImplementation(
        tagId: String = "tag-1",
        httpClient: ControlledOffersHTTPClient
    ) -> RoktInternalImplementation {
        let impl = RoktInternalImplementation()
        impl.diagnosticsSender = { _, _, _ in }
        impl.makeTxnInitServiceOverride = { requestedTagId, _ in
            let initBody = Data(
                """
                {
                  "session_id": "sess-\(requestedTagId)",
                  "session_token": { "token": "jwt", "expires_at": 32503680000000 },
                  "feature_flags": { "rokt-tracking-status": true, "mobile-sdk-use-sdk-cache": false },
                  "fonts": []
                }
                """.utf8
            )
            return TxnInitService(
                environment: .Prod,
                accountId: requestedTagId,
                sdkVersion: "5.2.2",
                layoutSchemaVersion: "1.0",
                httpClient: StubInitHTTPClient(data: initBody)
            )
        }
        impl.makeOffersServiceOverride = { requestedTagId in
            OffersService(
                environment: .Prod,
                accountId: requestedTagId,
                sdkVersion: "5.2.2",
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
        waitUntil({ impl.isInitialized }, timeout: 10.0)
        return impl
    }

    private func renderFixture() throws -> Data {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "offers_render_shoppable", withExtension: "json"),
            "offers_render_shoppable.json missing from the test bundle"
        )
        return try Data(contentsOf: url)
    }

    private func bottomSheetRenderFixture() throws -> Data {
        let embeddedFixture = try XCTUnwrap(
            String(data: renderFixture(), encoding: .utf8),
            "offers_render_shoppable.json is not valid UTF-8"
        )
        let target = #"\"layout\":{\"type\":\"Column\",\"node\":{\"styles\":{\"elements\":{"#
        let replacement = [
            #"\"layout\":{\"type\":\"BottomSheet\",\"node\":{"#,
            #"\"allowBackdropToClose\":true,\"styles\":{\"elements\":{"#,
            #"\"wrapper\":[{\"default\":{\"background\":{\"backgroundColor\":{"#,
            ##"\"light\":\"#aa000000\",\"dark\":\"#aaffffff\"}}}}],"##
        ].joined()
        XCTAssertTrue(embeddedFixture.contains(target))
        return Data(embeddedFixture.replacingOccurrences(of: target, with: replacement).utf8)
    }

    func test_deferredPreparation_initiallyEnabled_executesOnceWithoutMutatingBinding() {
        let controller = HostController(sdkTriggered: true)
        let preparationStarted = expectation(description: "Preparation started")
        let executed = expectation(description: "Placement executed")
        let duplicateDispatched = expectation(description: "Duplicate completion dispatched to main")
        recordingImplementation.onExecute = { executed.fulfill() }

        var prepareCallCount = 0
        var capturedCompletion: (([String: String]?) -> Void)?
        let config = RoktConfig.Builder().colorMode(.light).build()
        let options = RoktPlacementOptions(timestamp: 1_700_000_000_000)

        mountHost(
            controller: controller,
            identifier: "CheckoutView",
            location: "EmbeddedSlot",
            config: config,
            placementOptions: options,
            onEvent: { _ in },
            prepareAttributes: { completion in
                prepareCallCount += 1
                capturedCompletion = completion
                preparationStarted.fulfill()
            }
        )

        wait(for: [preparationStarted], timeout: 5.0)
        XCTAssertEqual(prepareCallCount, 1)
        XCTAssertTrue(recordingImplementation.executions.isEmpty)

        DispatchQueue.global(qos: .userInitiated).async {
            capturedCompletion?(["filtered": "yes"])
            // Duplicate completion from the same preparation must be ignored.
            capturedCompletion?(["filtered": "duplicate"])
            DispatchQueue.main.async {
                duplicateDispatched.fulfill()
            }
        }

        wait(for: [executed, duplicateDispatched], timeout: 5.0)

        XCTAssertEqual(recordingImplementation.executions.count, 1)
        XCTAssertEqual(recordingImplementation.executions.first?.viewName, "CheckoutView")
        XCTAssertEqual(recordingImplementation.executions.first?.attributes, ["filtered": "yes"])
        XCTAssertEqual(recordingImplementation.executions.first?.hasConfig, true)
        XCTAssertEqual(recordingImplementation.executions.first?.timestamp, 1_700_000_000_000)
        XCTAssertEqual(recordingImplementation.executions.first?.hasEventHandler, true)
        XCTAssertTrue(controller.bindingWrites.isEmpty)
        XCTAssertTrue(controller.sdkTriggered)
    }

    func test_deferredPreparation_initiallyDisabled_executesNothing() {
        let controller = HostController(sdkTriggered: false)
        let preparationStarted = expectation(description: "Preparation started")
        var capturedCompletion: (([String: String]?) -> Void)?

        mountHost(controller: controller) { completion in
            capturedCompletion = completion
            preparationStarted.fulfill()
        }

        wait(for: [preparationStarted], timeout: 5.0)
        capturedCompletion?(["filtered": "yes"])
        drainMainRunLoop()

        XCTAssertTrue(recordingImplementation.executions.isEmpty)
        XCTAssertTrue(controller.bindingWrites.isEmpty)
    }

    func test_deferredPreparation_enableAfterReady_executesOnceWithPreparedAttributes() {
        let controller = HostController(sdkTriggered: false)
        let preparationStarted = expectation(description: "Preparation started")
        let executed = expectation(description: "Placement executed after enable")
        recordingImplementation.onExecute = { executed.fulfill() }

        var prepareCallCount = 0
        var capturedCompletion: (([String: String]?) -> Void)?

        mountHost(controller: controller) { completion in
            prepareCallCount += 1
            capturedCompletion = completion
            preparationStarted.fulfill()
        }

        wait(for: [preparationStarted], timeout: 5.0)
        capturedCompletion?(["prepared": "ready"])
        drainMainRunLoop()
        XCTAssertTrue(recordingImplementation.executions.isEmpty)

        controller.sdkTriggered = true
        wait(for: [executed], timeout: 5.0)
        drainMainRunLoop()

        XCTAssertEqual(prepareCallCount, 1)
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        XCTAssertEqual(recordingImplementation.executions.first?.attributes, ["prepared": "ready"])
        XCTAssertTrue(controller.bindingWrites.isEmpty)
    }

    func test_deferredPreparation_staleCompletionAfterUnmount_isIgnored() {
        let controller = HostController(sdkTriggered: true)
        let preparationStarted = expectation(description: "Preparation started")
        let unmounted = expectation(description: "RoktLayout disappeared")
        var didDisappear = false
        var capturedCompletion: (([String: String]?) -> Void)?

        mountHost(
            controller: controller,
            onDisappear: {
                guard !didDisappear else { return }
                didDisappear = true
                // Dispatch after the current SwiftUI teardown transaction so RoktLayout's
                // inner onDisappear handler has also run before the test invokes completion.
                DispatchQueue.main.async {
                    unmounted.fulfill()
                }
            },
            prepareAttributes: { completion in
                capturedCompletion = completion
                preparationStarted.fulfill()
            }
        )

        wait(for: [preparationStarted], timeout: 5.0)
        XCTAssertTrue(recordingImplementation.executions.isEmpty)

        controller.isMounted = false
        wait(for: [unmounted], timeout: 5.0)

        capturedCompletion?(["stale": "ignored"])
        waitForMainQueueBarrier(description: "Stale completion settled")

        XCTAssertTrue(recordingImplementation.executions.isEmpty)
    }

    func test_deferredPreparation_remountOnSameViewModel_ignoresStaleGenerationAndUsesFreshPreparer() {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var isTriggered = true
        var firstCompletion: (([String: String]?) -> Void)?
        var secondCompletion: (([String: String]?) -> Void)?

        viewModel.handleAppear(
            isTriggered: { isTriggered },
            prepareAttributes: { firstCompletion = $0 }
        )
        viewModel.handleDisappear()

        viewModel.handleAppear(
            isTriggered: { isTriggered },
            prepareAttributes: { secondCompletion = $0 }
        )
        firstCompletion?(["order": "stale-A"])
        XCTAssertTrue(recordingImplementation.executions.isEmpty)

        secondCompletion?(["order": "fresh-B"])
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        XCTAssertEqual(recordingImplementation.executions.first?.attributes, ["order": "fresh-B"])

        // Disappearing and reappearing again must clear completed attributes and rendered state.
        let orderBLoader = recordingImplementation.executions.first?.layout
        var collapsedHeights: [CGFloat] = []
        orderBLoader?.load(onSizeChanged: { collapsedHeights.append($0) }, injectedView: { Text("Order B") })
        if case .empty = viewModel.state {
            XCTFail("Expected rendered state before disappear")
        }
        viewModel.handleDisappear()
        XCTAssertEqual(collapsedHeights, [0])
        if case .ready = viewModel.state {
            XCTFail("Expected empty state after disappear")
        }

        // A stale load from the prior mount's loader must be rejected while remounted or preparing.
        var staleHeights: [CGFloat] = []
        orderBLoader?.load(onSizeChanged: { staleHeights.append($0) }, injectedView: { Text("Stale B") })
        XCTAssertEqual(staleHeights, [0])
        if case .ready = viewModel.state {
            XCTFail("Stale loader must not restore rendered state")
        }

        var thirdCompletion: (([String: String]?) -> Void)?
        viewModel.handleAppear(
            isTriggered: { isTriggered },
            prepareAttributes: { thirdCompletion = $0 }
        )
        XCTAssertNotNil(thirdCompletion)
        XCTAssertEqual(recordingImplementation.executions.count, 1)

        // Disabling the live trigger before completion prevents execution even before onChange runs.
        isTriggered = false
        thirdCompletion?(["order": "disabled-C"])
        XCTAssertEqual(recordingImplementation.executions.count, 1)

        // Even while mounted with fresh prepared attributes, a stale loader from an earlier generation is rejected.
        var staleMountedHeights: [CGFloat] = []
        orderBLoader?.load(onSizeChanged: { staleMountedHeights.append($0) }, injectedView: { Text("Stale Mounted B") })
        XCTAssertEqual(staleMountedHeights, [0])
        if case .ready = viewModel.state {
            XCTFail("Stale generation loader must not render into a remounted view")
        }

        // Rejected execute does not latch executedForCurrentTrigger, so a later trigger can execute.
        viewModel.handleDisappear()
        var fourthCompletion: (([String: String]?) -> Void)?
        viewModel.handleAppear(
            isTriggered: { isTriggered },
            prepareAttributes: { fourthCompletion = $0 }
        )
        XCTAssertNotNil(fourthCompletion)
        isTriggered = true
        recordingImplementation.shouldAcceptExecute = false
        fourthCompletion?(["order": "retry-D"])
        XCTAssertEqual(recordingImplementation.executions.count, 2)

        recordingImplementation.shouldAcceptExecute = true
        viewModel.handleTriggerChange(true, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        XCTAssertEqual(recordingImplementation.executions.count, 3)
        XCTAssertEqual(recordingImplementation.executions.last?.attributes, ["order": "retry-D"])

        // Once accepted, a duplicate onChange(true) does not re-execute.
        viewModel.handleTriggerChange(true, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        XCTAssertEqual(recordingImplementation.executions.count, 3)
    }

    func test_deferredPreparation_failedPreparation_resetsAndRetriesOnLaterTrigger() {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var isTriggered = true
        var prepareCalls = 0
        var completions: [([String: String]?) -> Void] = []

        let preparer: (@escaping ([String: String]?) -> Void) -> Void = { completion in
            prepareCalls += 1
            completions.append(completion)
        }

        viewModel.handleAppear(isTriggered: { isTriggered }, prepareAttributes: preparer)
        XCTAssertEqual(prepareCalls, 1)

        completions[0](nil)
        XCTAssertTrue(recordingImplementation.executions.isEmpty)

        isTriggered = true
        viewModel.handleTriggerChange(true, isTriggeredProvider: { isTriggered }, prepareAttributes: preparer)
        XCTAssertEqual(prepareCalls, 2)

        completions[1](["recovered": "yes"])
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        XCTAssertEqual(recordingImplementation.executions.first?.attributes, ["recovered": "yes"])
    }

    func test_deferredPreparation_inlineCompletionWhenInitiallyEnabled_executesOnce() {
        let controller = HostController(sdkTriggered: true)
        let executed = expectation(description: "Inline placement executed")
        recordingImplementation.onExecute = { executed.fulfill() }

        mountHost(controller: controller) { completion in
            completion(["inline": "true"])
        }

        wait(for: [executed], timeout: 5.0)
        drainMainRunLoop()

        XCTAssertEqual(recordingImplementation.executions.count, 1)
        XCTAssertEqual(recordingImplementation.executions.first?.attributes, ["inline": "true"])
        XCTAssertTrue(controller.bindingWrites.isEmpty)
    }

    func test_deferredPreparation_toggleWhileDisplayed_keepsDisplayedLoaderAliveForCloseUntilReplaced() {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var isTriggered = true
        viewModel.handleAppear(isTriggered: { isTriggered }, prepareAttributes: { $0(["order": "1"]) })
        XCTAssertEqual(recordingImplementation.executions.count, 1)

        var collapsedHeights: [CGFloat] = []
        weak var weakFirstLoader: AnyObject?
        do {
            let firstLoader = recordingImplementation.executions[0].layout
            weakFirstLoader = firstLoader as AnyObject?
            firstLoader?.load(onSizeChanged: { collapsedHeights.append($0) }, injectedView: { Text("First") })
            // Drop external strong reference (mirrors RoktUX holding layoutLoader weakly after showNow).
            recordingImplementation.executions.removeAll()
        }

        // Toggling sdkTriggered off and on starts a new execute while the first placement is still shown.
        isTriggered = false
        viewModel.handleTriggerChange(false, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        isTriggered = true
        viewModel.handleTriggerChange(true, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        XCTAssertEqual(recordingImplementation.executions.count, 1)

        // The displayed loader must still be retained so close works if the second request fails or returns no offers.
        XCTAssertNotNil(weakFirstLoader)
        (weakFirstLoader as? LayoutLoader)?.closeEmbedded()
        XCTAssertEqual(collapsedHeights, [0])
        if case .ready = viewModel.state {
            XCTFail("Expected displayed layout to close while a second execute is in flight")
        }

        // When the second request loads and a third replaces it, a stale close from the second is ignored.
        var secondCollapsedHeights: [CGFloat] = []
        let secondLoader = recordingImplementation.executions[0].layout
        secondLoader?.load(onSizeChanged: { secondCollapsedHeights.append($0) }, injectedView: { Text("Second") })
        if case .empty = viewModel.state {
            XCTFail("Expected second load to render")
        }

        isTriggered = false
        viewModel.handleTriggerChange(false, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        isTriggered = true
        viewModel.handleTriggerChange(true, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        XCTAssertEqual(recordingImplementation.executions.count, 2)

        var thirdCollapsedHeights: [CGFloat] = []
        let thirdLoader = recordingImplementation.executions[1].layout
        thirdLoader?.load(onSizeChanged: { thirdCollapsedHeights.append($0) }, injectedView: { Text("Third") })
        secondLoader?.closeEmbedded()
        XCTAssertTrue(secondCollapsedHeights.isEmpty)
        XCTAssertTrue(thirdCollapsedHeights.isEmpty)
        thirdLoader?.closeEmbedded()
        XCTAssertEqual(thirdCollapsedHeights, [0])
    }

    func test_deferredPreparation_unmountAndRemountDuringInFlightExecute_retriesWhenIdle() {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        let isTriggered = true
        viewModel.handleAppear(isTriggered: { isTriggered }, prepareAttributes: { $0(["order": "in-flight"]) })
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        let firstLoader = recordingImplementation.executions[0].layout

        // Unmount and remount while the first request is still executing.
        recordingImplementation.shouldAcceptExecute = false
        viewModel.handleDisappear()
        viewModel.handleAppear(isTriggered: { isTriggered }, prepareAttributes: { $0(["order": "remounted"]) })
        XCTAssertEqual(recordingImplementation.executions.count, 2)
        XCTAssertEqual(recordingImplementation.executions.last?.replaceInFlightLayout, false)
        XCTAssertEqual(recordingImplementation.executions.last?.hasIdleRetry, true)

        // First request completes with a stale response that is dropped, then the SDK becomes idle.
        var staleHeights: [CGFloat] = []
        firstLoader?.load(onSizeChanged: { staleHeights.append($0) }, injectedView: { Text("Stale") })
        XCTAssertEqual(staleHeights, [0])

        recordingImplementation.shouldAcceptExecute = true
        recordingImplementation.drainIdleRetries()
        XCTAssertEqual(recordingImplementation.executions.count, 3)
        XCTAssertEqual(recordingImplementation.executions.last?.attributes, ["order": "remounted"])

        let retryLoader = recordingImplementation.executions.last?.layout
        retryLoader?.load(onSizeChanged: { _ in }, injectedView: { Text("Remounted") })
        if case .empty = viewModel.state {
            XCTFail("Expected retried execute to render after SDK becomes idle")
        }

        // Negative case: if the view unmounts before the idle retry fires, it must not execute.
        recordingImplementation.shouldAcceptExecute = false
        viewModel.handleDisappear()
        viewModel.handleAppear(isTriggered: { isTriggered }, prepareAttributes: { $0(["order": "aborted"]) })
        XCTAssertEqual(recordingImplementation.executions.count, 4)
        viewModel.handleDisappear()
        recordingImplementation.shouldAcceptExecute = true
        recordingImplementation.drainIdleRetries()
        XCTAssertEqual(recordingImplementation.executions.count, 4)
    }

    func test_deferredPreparation_toggleOffAndOnDuringInFlightExecute_doesNotRetryAfterLoad() {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var isTriggered = true
        viewModel.handleAppear(isTriggered: { isTriggered }, prepareAttributes: { $0(["order": "in-flight"]) })
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        let firstLoader = recordingImplementation.executions[0].layout

        // Host toggles sdkTriggered off and back on while the first execute is still in flight.
        recordingImplementation.shouldAcceptExecute = false
        isTriggered = false
        viewModel.handleTriggerChange(false, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        isTriggered = true
        viewModel.handleTriggerChange(true, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        XCTAssertEqual(recordingImplementation.executions.count, 2)
        XCTAssertEqual(recordingImplementation.pendingIdleRetries.count, 1)

        // First response arrives and renders for the active trigger; draining idle retries must not re-execute.
        firstLoader?.load(onSizeChanged: { _ in }, injectedView: { Text("First") })
        if case .empty = viewModel.state {
            XCTFail("Expected in-flight response to render for active trigger")
        }
        recordingImplementation.shouldAcceptExecute = true
        recordingImplementation.drainIdleRetries()
        XCTAssertEqual(recordingImplementation.executions.count, 2)

        // If the in-flight request completes while sdkTriggered is false, a subsequent true still executes.
        isTriggered = false
        viewModel.handleTriggerChange(false, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        isTriggered = true
        viewModel.handleTriggerChange(true, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        XCTAssertEqual(recordingImplementation.executions.count, 3)
        let thirdLoader = recordingImplementation.executions[2].layout

        isTriggered = false
        viewModel.handleTriggerChange(false, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        thirdLoader?.load(onSizeChanged: { _ in }, injectedView: { Text("WhileDisabled") })
        isTriggered = true
        viewModel.handleTriggerChange(true, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        XCTAssertEqual(recordingImplementation.executions.count, 4)

        // If the in-flight request fails without loading, the queued idle retry still runs once idle.
        recordingImplementation.shouldAcceptExecute = false
        isTriggered = false
        viewModel.handleTriggerChange(false, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        isTriggered = true
        viewModel.handleTriggerChange(true, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        XCTAssertEqual(recordingImplementation.executions.count, 5)
        XCTAssertEqual(recordingImplementation.pendingIdleRetries.count, 1)

        recordingImplementation.shouldAcceptExecute = true
        recordingImplementation.drainIdleRetries()
        XCTAssertEqual(recordingImplementation.executions.count, 6)
    }

    func test_deferredPreparation_deliveredTrueWithLiveFalse_doesNotExecute() {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var liveTriggered = false
        viewModel.handleAppear(isTriggered: { liveTriggered }, prepareAttributes: { $0(["order": "prepared"]) })
        XCTAssertTrue(recordingImplementation.executions.isEmpty)

        // Delivered value is true, but another observer already flipped the live binding back to false.
        viewModel.handleTriggerChange(true, isTriggeredProvider: { liveTriggered }, prepareAttributes: { _ in })
        XCTAssertTrue(recordingImplementation.executions.isEmpty)

        // Once the live binding is actually true, a subsequent trigger change executes once.
        liveTriggered = true
        viewModel.handleTriggerChange(true, isTriggeredProvider: { liveTriggered }, prepareAttributes: { _ in })
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        XCTAssertEqual(recordingImplementation.executions.first?.attributes, ["order": "prepared"])
    }

    func test_realImplementation_remountDuringInFlightOffers_retriesAfterSuccessAndRenders() throws {
        let httpClient = ControlledOffersHTTPClient()
        let realImpl = makeRealImplementation(httpClient: httpClient)
        Rokt.shared.roktImplementation = realImpl
        let fixture = try renderFixture()

        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "#rokt",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        defer { viewModel.handleDisappear() }

        let firstRequestStarted = expectation(description: "First offers request started")
        httpClient.onRequestCount(1) { firstRequestStarted.fulfill() }
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: { $0(["order": "first"]) })
        wait(for: [firstRequestStarted], timeout: 5.0)

        // Unmount and remount while the first offers request is still in flight.
        viewModel.handleDisappear()
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: { $0(["order": "remounted"]) })
        XCTAssertEqual(httpClient.requestCount, 1)

        // Completing the first request makes the SDK idle and drains the queued retry.
        let retryRequestStarted = expectation(description: "Queued retry request started")
        httpClient.onRequestCount(2) { retryRequestStarted.fulfill() }
        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        wait(for: [retryRequestStarted], timeout: 5.0)

        if case .ready = viewModel.state {
            XCTFail("Stale response from prior mount must not render into remounted view")
        }

        // Completing the retried request renders into the remounted view model.
        httpClient.request(at: 1).complete(statusCode: 200, data: fixture)
        waitUntil({
            if case .ready = viewModel.state { return true }
            return false
        }, timeout: 5.0)
    }

    func test_realImplementation_failedCompletion_drainsQueuedRetriesOneAtATime() {
        let httpClient = ControlledOffersHTTPClient()
        let realImpl = makeRealImplementation(httpClient: httpClient)
        let loader1 = SpyLayoutLoader()
        let loader2 = SpyLayoutLoader()
        let loader3 = SpyLayoutLoader()

        let firstRequestStarted = expectation(description: "First offers request started")
        httpClient.onRequestCount(1) { firstRequestStarted.fulfill() }
        let acceptedFirst = realImpl.swiftUiExecute(
            viewName: "CheckoutView",
            attributes: ["attempt": "1"],
            layout: loader1,
            replaceInFlightLayout: false
        )
        XCTAssertTrue(acceptedFirst)
        wait(for: [firstRequestStarted], timeout: 5.0)

        var retry1Fired = 0
        var retry2Fired = 0
        let acceptedSecond = realImpl.swiftUiExecute(
            viewName: "CheckoutView",
            attributes: ["attempt": "2"],
            layout: loader2,
            replaceInFlightLayout: false,
            onIdleRetry: {
                retry1Fired += 1
                _ = realImpl.swiftUiExecute(
                    viewName: "CheckoutView",
                    attributes: ["attempt": "2-retry"],
                    layout: loader2,
                    replaceInFlightLayout: false
                )
            }
        )
        let thirdRequestFailed = expectation(description: "Third offers request failed")
        let acceptedThird = realImpl.swiftUiExecute(
            viewName: "CheckoutView",
            attributes: ["attempt": "3"],
            layout: loader3,
            replaceInFlightLayout: false,
            onIdleRetry: {
                retry2Fired += 1
                _ = realImpl.swiftUiExecute(
                    viewName: "CheckoutView",
                    attributes: ["attempt": "3-retry"],
                    layout: loader3,
                    onRoktEvent: { event in
                        if event is RoktEvent.PlacementFailure {
                            thirdRequestFailed.fulfill()
                        }
                    },
                    replaceInFlightLayout: false
                )
            }
        )
        XCTAssertFalse(acceptedSecond)
        XCTAssertFalse(acceptedThird)

        // Failing request 1 drains only the first queued observer, which re-enters executing state.
        let secondRequestStarted = expectation(description: "Second offers request started")
        httpClient.onRequestCount(2) { secondRequestStarted.fulfill() }
        httpClient.request(at: 0).complete(statusCode: 500, data: nil)
        wait(for: [secondRequestStarted], timeout: 5.0)
        waitForMainQueueBarrier(description: "First idle drain settled")

        XCTAssertEqual(retry1Fired, 1)
        XCTAssertEqual(retry2Fired, 0)
        XCTAssertEqual(httpClient.requestCount, 2)

        // Failing request 2 drains the second queued observer.
        let thirdRequestStarted = expectation(description: "Third offers request started")
        httpClient.onRequestCount(3) { thirdRequestStarted.fulfill() }
        httpClient.request(at: 1).complete(statusCode: 500, data: nil)
        wait(for: [thirdRequestStarted], timeout: 5.0)

        XCTAssertEqual(retry2Fired, 1)
        XCTAssertEqual(httpClient.requestCount, 3)

        httpClient.request(at: 2).complete(statusCode: 500, data: nil)
        wait(for: [thirdRequestFailed], timeout: 5.0)
    }

    func test_realImplementation_accountReset_dropsQueuedIdleRetries() {
        let httpClient = ControlledOffersHTTPClient()
        let realImpl = makeRealImplementation(tagId: "tag-1", httpClient: httpClient)
        let loader1 = SpyLayoutLoader()
        let loader2 = SpyLayoutLoader()

        let firstRequestStarted = expectation(description: "First offers request started")
        let firstRequestFailed = expectation(description: "First offers request failed")
        httpClient.onRequestCount(1) { firstRequestStarted.fulfill() }
        let acceptedFirst = realImpl.swiftUiExecute(
            viewName: "CheckoutView",
            attributes: ["attempt": "1"],
            layout: loader1,
            onRoktEvent: { event in
                if event is RoktEvent.PlacementFailure {
                    firstRequestFailed.fulfill()
                }
            },
            replaceInFlightLayout: false
        )
        XCTAssertTrue(acceptedFirst)
        wait(for: [firstRequestStarted], timeout: 5.0)

        var retryFired = false
        let acceptedSecond = realImpl.swiftUiExecute(
            viewName: "CheckoutView",
            attributes: ["attempt": "2"],
            layout: loader2,
            replaceInFlightLayout: false,
            onIdleRetry: { retryFired = true }
        )
        XCTAssertFalse(acceptedSecond)

        // Switching accounts clears queued idle observers from the previous tag id.
        realImpl.initWith(roktTagId: "tag-2", mParticleKitDetails: nil)
        waitUntil({ realImpl.isInitialized }, timeout: 10.0)

        httpClient.request(at: 0).complete(statusCode: 500, data: nil)
        wait(for: [firstRequestFailed], timeout: 5.0)
        waitForMainQueueBarrier(description: "Idle drain after account reset settled")

        XCTAssertFalse(retryFired)
        XCTAssertEqual(httpClient.requestCount, 1)
    }

    func test_realImplementation_sameAccountClearSession_dropsQueuedIdleRetries() {
        let httpClient = ControlledOffersHTTPClient()
        let realImpl = makeRealImplementation(tagId: "tag-1", httpClient: httpClient)
        let loader1 = SpyLayoutLoader()
        let loader2 = SpyLayoutLoader()

        let firstRequestStarted = expectation(description: "First offers request started")
        let firstRequestFailed = expectation(description: "First offers request failed")
        httpClient.onRequestCount(1) { firstRequestStarted.fulfill() }
        let acceptedFirst = realImpl.swiftUiExecute(
            viewName: "CheckoutView",
            attributes: ["attempt": "1"],
            layout: loader1,
            onRoktEvent: { event in
                if event is RoktEvent.PlacementFailure {
                    firstRequestFailed.fulfill()
                }
            },
            replaceInFlightLayout: false
        )
        XCTAssertTrue(acceptedFirst)
        wait(for: [firstRequestStarted], timeout: 5.0)

        var retryFired = false
        let acceptedSecond = realImpl.swiftUiExecute(
            viewName: "CheckoutView",
            attributes: ["attempt": "2"],
            layout: loader2,
            replaceInFlightLayout: false,
            onIdleRetry: { retryFired = true }
        )
        XCTAssertFalse(acceptedSecond)

        // Clearing the session on the same account invalidates queued retries from the previous session.
        realImpl.clearSession()

        httpClient.request(at: 0).complete(statusCode: 500, data: nil)
        wait(for: [firstRequestFailed], timeout: 5.0)
        waitForMainQueueBarrier(description: "Idle drain after clearSession settled")

        XCTAssertFalse(retryFired)
        XCTAssertEqual(httpClient.requestCount, 1)

        // Direct swiftUiExecute with a stale sessionGeneration is rejected without starting a request.
        let staleAccepted = realImpl.swiftUiExecute(
            viewName: "CheckoutView",
            attributes: ["attempt": "stale"],
            layout: loader2,
            replaceInFlightLayout: false,
            expectedSessionGeneration: realImpl.sessionGeneration - 1
        )
        XCTAssertFalse(staleAccepted)
        XCTAssertEqual(httpClient.requestCount, 1)
    }

    func test_deferredPreparation_sameAccountInit_doesNotInvalidateInFlightPreparation() {
        let httpClient = ControlledOffersHTTPClient()
        let realImpl = makeRealImplementation(tagId: "tag-1", httpClient: httpClient)
        Rokt.shared.roktImplementation = realImpl
        let requestFinished = expectation(description: "Offers request finished")
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: { event in
                if event is RoktEvent.PlacementFailure {
                    requestFinished.fulfill()
                }
            }
        )
        var completion: (([String: String]?) -> Void)?
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: { completion = $0 })
        XCTAssertNotNil(completion)

        // Same-account init does not reset the session, so an in-flight preparation still executes.
        realImpl.initWith(roktTagId: "tag-1", mParticleKitDetails: nil)
        waitUntil({ realImpl.isInitialized }, timeout: 10.0)

        let requestStarted = expectation(description: "Offers request started after same-account init")
        httpClient.onRequestCount(1) { requestStarted.fulfill() }
        completion?(["session": "same-account"])
        wait(for: [requestStarted], timeout: 5.0)
        XCTAssertEqual(httpClient.requestCount, 1)

        httpClient.request(at: 0).complete(statusCode: 500, data: nil)
        wait(for: [requestFinished], timeout: 5.0)
    }

    func test_deferredPreparation_clearSession_invalidatesInFlightPreparationAndAllowsNextSession() {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var completions: [([String: String]?) -> Void] = []
        let preparer: Rokt_Widget.RoktLayoutViewModel.AttributePreparer = { completion in
            completions.append(completion)
        }

        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: preparer)
        XCTAssertEqual(completions.count, 1)

        recordingImplementation.clearSession()

        // Completion from the previous session must be ignored and must not wedge preparation.
        completions[0](["session": "previous"])
        XCTAssertTrue(recordingImplementation.executions.isEmpty)

        // A trigger in the new session prepares fresh attributes and executes them.
        viewModel.handleTriggerChange(true, isTriggeredProvider: { true }, prepareAttributes: preparer)
        XCTAssertEqual(completions.count, 2)
        completions[1](["session": "next"])
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        XCTAssertEqual(recordingImplementation.executions.first?.attributes, ["session": "next"])
    }

    func test_deferredPreparation_clearSession_invalidatesPreparedAttributesQueuedRetryAndInFlightLoad() {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var completions: [([String: String]?) -> Void] = []
        let preparer: Rokt_Widget.RoktLayoutViewModel.AttributePreparer = { completion in
            completions.append(completion)
        }

        // Prepare attributes while busy so an idle retry is queued for the previous session.
        recordingImplementation.shouldAcceptExecute = false
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: preparer)
        XCTAssertEqual(completions.count, 1)
        completions[0](["session": "previous"])
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        XCTAssertEqual(recordingImplementation.pendingIdleRetries.count, 1)

        // Clear the session before the queued retry drains.
        recordingImplementation.clearSession()
        recordingImplementation.shouldAcceptExecute = true
        recordingImplementation.drainIdleRetries()
        XCTAssertEqual(recordingImplementation.executions.count, 1)

        // Triggering again after clearSession must re-prepare instead of reusing stale attributes,
        // because the busy execute attempt before clearSession was never accepted.
        viewModel.handleTriggerChange(true, isTriggeredProvider: { true }, prepareAttributes: preparer)
        XCTAssertEqual(completions.count, 2)
        completions[1](["session": "next"])
        XCTAssertEqual(recordingImplementation.executions.count, 2)
        XCTAssertEqual(recordingImplementation.executions.last?.attributes, ["session": "next"])

        // A load callback from an in-flight request started before clearSession is rejected.
        let loaderBeforeReset = recordingImplementation.executions.last?.layout
        XCTAssertNotNil(loaderBeforeReset)
        recordingImplementation.clearSession()
        var reportedSize: CGFloat?
        loaderBeforeReset?.load(onSizeChanged: { reportedSize = $0 }, injectedView: { Text("Stale") })
        XCTAssertEqual(reportedSize, 0)
        if case .ready = viewModel.state {
            XCTFail("Expected state to remain empty when load arrives after clearSession")
        }
    }

    func test_realImplementation_protectedLoaderReplacement_betweenDeferredAndLegacy() throws {
        let httpClient = ControlledOffersHTTPClient()
        let realImpl = makeRealImplementation(httpClient: httpClient)
        let fixture = try renderFixture()

        // 1. Deferred in-flight loader is protected from replacement by a busy legacy call.
        let deferredLoader = SpyLayoutLoader()
        let legacyOverlappingLoader = SpyLayoutLoader()
        let deferredLoaded = expectation(description: "Protected deferred loader received load")
        deferredLoader.onLoad = { deferredLoaded.fulfill() }

        let req1Started = expectation(description: "Request 1 started")
        httpClient.onRequestCount(1) { req1Started.fulfill() }
        XCTAssertTrue(
            realImpl.swiftUiExecute(
                viewName: "CheckoutView",
                attributes: ["case": "deferred-protected"],
                layout: deferredLoader,
                replaceInFlightLayout: false
            )
        )
        wait(for: [req1Started], timeout: 5.0)

        XCTAssertFalse(
            realImpl.swiftUiExecute(
                viewName: "CheckoutView",
                attributes: ["case": "legacy-overlap"],
                layout: legacyOverlappingLoader,
                replaceInFlightLayout: true
            )
        )

        httpClient.request(at: 0).complete(statusCode: 200, data: fixture)
        wait(for: [deferredLoaded], timeout: 5.0)
        waitForMainQueueBarrier(description: "Case 1 settled")
        XCTAssertEqual(deferredLoader.loadCount, 1)
        XCTAssertEqual(legacyOverlappingLoader.loadCount, 0)

        // 2. Legacy in-flight loader still allows last-caller-wins replacement by another legacy call.
        let legacyLoader1 = SpyLayoutLoader()
        let legacyLoader2 = SpyLayoutLoader()
        let legacy2Loaded = expectation(description: "Replacement legacy loader received load")
        legacyLoader2.onLoad = { legacy2Loaded.fulfill() }

        let req2Started = expectation(description: "Request 2 started")
        httpClient.onRequestCount(2) { req2Started.fulfill() }
        XCTAssertTrue(
            realImpl.swiftUiExecute(
                viewName: "CheckoutView",
                attributes: ["case": "legacy-initial"],
                layout: legacyLoader1,
                replaceInFlightLayout: true
            )
        )
        wait(for: [req2Started], timeout: 5.0)

        XCTAssertFalse(
            realImpl.swiftUiExecute(
                viewName: "CheckoutView",
                attributes: ["case": "legacy-replacement"],
                layout: legacyLoader2,
                replaceInFlightLayout: true
            )
        )

        httpClient.request(at: 1).complete(statusCode: 200, data: fixture)
        wait(for: [legacy2Loaded], timeout: 5.0)
        waitForMainQueueBarrier(description: "Case 2 settled")
        XCTAssertEqual(legacyLoader1.loadCount, 0)
        XCTAssertEqual(legacyLoader2.loadCount, 1)

        // 3. Deferred call during a legacy in-flight execute does not overwrite it and retries when idle.
        let legacyLoader3 = SpyLayoutLoader()
        let deferredRetryLoader = SpyLayoutLoader()
        let legacy3Loaded = expectation(description: "Legacy loader kept its in-flight load")
        let deferredRetryLoaded = expectation(description: "Deferred retry loaded after legacy completed")
        legacyLoader3.onLoad = { legacy3Loaded.fulfill() }
        deferredRetryLoader.onLoad = { deferredRetryLoaded.fulfill() }

        let req3Started = expectation(description: "Request 3 started")
        httpClient.onRequestCount(3) { req3Started.fulfill() }
        XCTAssertTrue(
            realImpl.swiftUiExecute(
                viewName: "CheckoutView",
                attributes: ["case": "legacy-before-deferred"],
                layout: legacyLoader3,
                replaceInFlightLayout: true
            )
        )
        wait(for: [req3Started], timeout: 5.0)

        XCTAssertFalse(
            realImpl.swiftUiExecute(
                viewName: "CheckoutView",
                attributes: ["case": "deferred-queued"],
                layout: deferredRetryLoader,
                replaceInFlightLayout: false,
                onIdleRetry: {
                    _ = realImpl.swiftUiExecute(
                        viewName: "CheckoutView",
                        attributes: ["case": "deferred-retried"],
                        layout: deferredRetryLoader,
                        replaceInFlightLayout: false
                    )
                }
            )
        )

        let req4Started = expectation(description: "Deferred retry request 4 started")
        httpClient.onRequestCount(4) { req4Started.fulfill() }
        httpClient.request(at: 2).complete(statusCode: 200, data: fixture)
        wait(for: [legacy3Loaded, req4Started], timeout: 5.0)
        XCTAssertEqual(legacyLoader3.loadCount, 1)
        XCTAssertEqual(deferredRetryLoader.loadCount, 0)

        httpClient.request(at: 3).complete(statusCode: 200, data: fixture)
        wait(for: [deferredRetryLoaded], timeout: 5.0)
        XCTAssertEqual(deferredRetryLoader.loadCount, 1)
    }

    func test_legacyRoktLayout_preservesInFlightLayoutReplacementContract() {
        let legacyViewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            attributes: ["legacy": "true"],
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        legacyViewModel.handleAppear(isTriggered: { true }, prepareAttributes: nil)
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        XCTAssertEqual(recordingImplementation.executions.first?.replaceInFlightLayout, true)
        XCTAssertEqual(recordingImplementation.executions.first?.hasIdleRetry, false)

        // Legacy mode executes on every delivered true even if another observer already reset the binding.
        legacyViewModel.handleTriggerChange(true, isTriggeredProvider: { false }, prepareAttributes: nil)
        XCTAssertEqual(recordingImplementation.executions.count, 2)
    }

    func test_realImplementation_bottomSheetToggleOffAndOnDuringInFlightOffers_doesNotSendSecondRequest() throws {
        let httpClient = ControlledOffersHTTPClient()
        let realImpl = makeRealImplementation(httpClient: httpClient)
        let stateBagSpy = RecordingStateBagManager()
        realImpl.stateManager = stateBagSpy
        Rokt.shared.roktImplementation = realImpl
        let bottomSheetFixture = try bottomSheetRenderFixture()

        var receivedEvents: [RoktEvent] = []
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "#rokt",
            config: nil,
            placementOptions: nil,
            onRoktEvent: { receivedEvents.append($0) }
        )
        defer { viewModel.handleDisappear() }

        let firstRequestStarted = expectation(description: "First bottom-sheet offers request started")
        httpClient.onRequestCount(1) { firstRequestStarted.fulfill() }
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: { $0(["order": "bottom-sheet"]) })
        wait(for: [firstRequestStarted], timeout: 5.0)

        // Toggle off and back on while the bottom-sheet request is in flight.
        viewModel.handleTriggerChange(false, isTriggeredProvider: { false }, prepareAttributes: { _ in })
        viewModel.handleTriggerChange(true, isTriggeredProvider: { true }, prepareAttributes: { _ in })
        XCTAssertEqual(httpClient.requestCount, 1)
        XCTAssertFalse(receivedEvents.contains { $0 is RoktEvent.PlacementFailure })

        // Completing with a valid bottom-sheet response starts presentation without calling ScopedLayoutLoader.load,
        // and must mark the current trigger served so the queued idle retry does not send a second offers request.
        let presentationStarted = expectation(description: "Bottom-sheet presentation started")
        stateBagSpy.onStateCount(1) { presentationStarted.fulfill() }
        httpClient.request(at: 0).complete(statusCode: 200, data: bottomSheetFixture)
        wait(for: [presentationStarted], timeout: 5.0)
        waitForMainQueueBarrier(description: "Bottom-sheet presentation observer settled")
        waitForMainQueueBarrier(description: "Idle observer drain settled")

        XCTAssertEqual(stateBagSpy.addedStateIds.count, 1)
        XCTAssertEqual(httpClient.requestCount, 1)
        if case .ready = viewModel.state {
            XCTFail("Bottom-sheet response should present directly rather than loading into embedded state")
        }
    }

    func test_realImplementation_toggleOffAndOnDuringFailedInFlightOffers_stillRetriesWhenIdle() {
        let httpClient = ControlledOffersHTTPClient()
        let realImpl = makeRealImplementation(httpClient: httpClient)
        Rokt.shared.roktImplementation = realImpl

        var receivedEvents: [RoktEvent] = []
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "#rokt",
            config: nil,
            placementOptions: nil,
            onRoktEvent: { receivedEvents.append($0) }
        )
        defer { viewModel.handleDisappear() }

        let firstRequestStarted = expectation(description: "First offers request started")
        httpClient.onRequestCount(1) { firstRequestStarted.fulfill() }
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: { $0(["order": "retry-on-fail"]) })
        wait(for: [firstRequestStarted], timeout: 5.0)

        viewModel.handleTriggerChange(false, isTriggeredProvider: { false }, prepareAttributes: { _ in })
        viewModel.handleTriggerChange(true, isTriggeredProvider: { true }, prepareAttributes: { _ in })
        XCTAssertEqual(httpClient.requestCount, 1)
        XCTAssertFalse(receivedEvents.contains { $0 is RoktEvent.PlacementFailure })

        let retryRequestStarted = expectation(description: "Queued retry request started after failure")
        httpClient.onRequestCount(2) { retryRequestStarted.fulfill() }
        httpClient.request(at: 0).complete(statusCode: 500, data: nil)
        wait(for: [retryRequestStarted], timeout: 5.0)
        XCTAssertEqual(httpClient.requestCount, 2)

        httpClient.request(at: 1).complete(statusCode: 500, data: nil)
    }

    func test_realImplementation_busyDeferredExecuteWithIdleRetry_doesNotEmitPlacementFailure() {
        let httpClient = ControlledOffersHTTPClient()
        let realImpl = makeRealImplementation(httpClient: httpClient)
        let loader1 = SpyLayoutLoader()
        let loader2 = SpyLayoutLoader()
        let legacyLoader = SpyLayoutLoader()

        let firstRequestStarted = expectation(description: "First offers request started")
        httpClient.onRequestCount(1) { firstRequestStarted.fulfill() }
        XCTAssertTrue(
            realImpl.swiftUiExecute(
                viewName: "CheckoutView",
                attributes: ["attempt": "1"],
                layout: loader1,
                replaceInFlightLayout: false
            )
        )
        wait(for: [firstRequestStarted], timeout: 5.0)

        var deferredEvents: [RoktEvent] = []
        let acceptedDeferred = realImpl.swiftUiExecute(
            viewName: "CheckoutView",
            attributes: ["attempt": "deferred-busy"],
            layout: loader2,
            onRoktEvent: { deferredEvents.append($0) },
            replaceInFlightLayout: false,
            onIdleRetry: {}
        )
        XCTAssertFalse(acceptedDeferred)
        XCTAssertTrue(deferredEvents.isEmpty)

        var legacyEvents: [RoktEvent] = []
        let acceptedLegacy = realImpl.swiftUiExecute(
            viewName: "CheckoutView",
            attributes: ["attempt": "legacy-busy"],
            layout: legacyLoader,
            onRoktEvent: { legacyEvents.append($0) },
            replaceInFlightLayout: true
        )
        XCTAssertFalse(acceptedLegacy)
        XCTAssertTrue(legacyEvents.contains { $0 is RoktEvent.PlacementFailure })

        httpClient.request(at: 0).complete(statusCode: 500, data: nil)
    }

    func test_realImplementation_bottomSheetCompletesWhileDisabledThenReEnabled_executesNewTrigger() throws {
        let httpClient = ControlledOffersHTTPClient()
        let realImpl = makeRealImplementation(httpClient: httpClient)
        let stateBagSpy = RecordingStateBagManager()
        realImpl.stateManager = stateBagSpy
        Rokt.shared.roktImplementation = realImpl
        let bottomSheetFixture = try bottomSheetRenderFixture()

        var liveTriggered = true
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "#rokt",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        defer { viewModel.handleDisappear() }

        let firstRequestStarted = expectation(description: "First offers request started")
        httpClient.onRequestCount(1) { firstRequestStarted.fulfill() }
        viewModel.handleAppear(isTriggered: { liveTriggered }, prepareAttributes: { $0(["order": "1"]) })
        wait(for: [firstRequestStarted], timeout: 5.0)

        // Disable while in flight, then flip the live binding true before the async observer runs
        // and before SwiftUI delivers handleTriggerChange(true).
        liveTriggered = false
        viewModel.handleTriggerChange(false, isTriggeredProvider: { liveTriggered }, prepareAttributes: { _ in })
        let firstPresentationStarted = expectation(description: "First bottom-sheet presentation started")
        stateBagSpy.onStateCount(1) { firstPresentationStarted.fulfill() }
        httpClient.request(at: 0).complete(statusCode: 200, data: bottomSheetFixture)
        liveTriggered = true
        wait(for: [firstPresentationStarted], timeout: 5.0)
        waitForMainQueueBarrier(description: "Stale presentation observer settled")
        XCTAssertEqual(stateBagSpy.addedStateIds.count, 1)

        // When SwiftUI delivers the fresh rising edge, it must not be skipped.
        let secondRequestStarted = expectation(description: "Fresh trigger request started")
        httpClient.onRequestCount(2) { secondRequestStarted.fulfill() }
        viewModel.handleTriggerChange(true, isTriggeredProvider: { liveTriggered }, prepareAttributes: { _ in })
        wait(for: [secondRequestStarted], timeout: 5.0)
        XCTAssertEqual(httpClient.requestCount, 2)
        guard let secondRequest = httpClient.requestIfPresent(at: 1) else {
            return
        }

        secondRequest.complete(statusCode: 500, data: nil)
    }

    func test_realImplementation_bottomSheetRemountDuringInFlightOffers_rejectsOldOverlayAndRetriesCurrentMount() throws {
        let httpClient = ControlledOffersHTTPClient()
        let realImpl = makeRealImplementation(httpClient: httpClient)
        let stateBagSpy = RecordingStateBagManager()
        realImpl.stateManager = stateBagSpy
        Rokt.shared.roktImplementation = realImpl
        let bottomSheetFixture = try bottomSheetRenderFixture()

        var receivedEvents: [RoktEvent] = []
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "#rokt",
            config: nil,
            placementOptions: nil,
            onRoktEvent: { receivedEvents.append($0) }
        )
        defer { viewModel.handleDisappear() }

        let firstRequestStarted = expectation(description: "First bottom-sheet offers request started")
        httpClient.onRequestCount(1) { firstRequestStarted.fulfill() }
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: { $0(["mount": "1"]) })
        wait(for: [firstRequestStarted], timeout: 5.0)

        // Simulate a tab switch (unmount + remount) while the first overlay request is in flight.
        viewModel.handleDisappear()
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: { $0(["mount": "2"]) })
        XCTAssertEqual(httpClient.requestCount, 1)
        XCTAssertFalse(receivedEvents.contains { $0 is RoktEvent.PlacementFailure })

        // Completing the stale request must reject its overlay before presentation and drain the queued retry.
        let retryRequestStarted = expectation(description: "Remounted bottom-sheet retry request started")
        httpClient.onRequestCount(2) { retryRequestStarted.fulfill() }
        httpClient.request(at: 0).complete(statusCode: 200, data: bottomSheetFixture)
        wait(for: [retryRequestStarted], timeout: 5.0)
        waitForMainQueueBarrier(description: "Stale bottom-sheet rejection settled")

        XCTAssertEqual(stateBagSpy.addedStateIds.count, 0)
        XCTAssertEqual(httpClient.requestCount, 2)

        // Completing the current mount's retried request presents a single overlay.
        guard let retryRequest = httpClient.requestIfPresent(at: 1) else {
            return
        }
        let presentationStarted = expectation(description: "Current mount bottom-sheet presentation started")
        stateBagSpy.onStateCount(1) { presentationStarted.fulfill() }
        retryRequest.complete(statusCode: 200, data: bottomSheetFixture)
        wait(for: [presentationStarted], timeout: 5.0)
        waitForMainQueueBarrier(description: "Current mount bottom-sheet presentation settled")
        waitForMainQueueBarrier(description: "Post-presentation idle drain settled")

        XCTAssertEqual(stateBagSpy.addedStateIds.count, 1)
        XCTAssertFalse(receivedEvents.contains { $0 is RoktEvent.PlacementFailure })
        XCTAssertEqual(httpClient.requestCount, 2)
    }

    func test_realImplementation_bottomSheetClearSessionDuringInFlightOffers_rejectsOldOverlay() throws {
        let httpClient = ControlledOffersHTTPClient()
        let realImpl = makeRealImplementation(httpClient: httpClient)
        let stateBagSpy = RecordingStateBagManager()
        realImpl.stateManager = stateBagSpy
        Rokt.shared.roktImplementation = realImpl
        let bottomSheetFixture = try bottomSheetRenderFixture()

        let responseConcluded = expectation(description: "Stale response concluded after clearSession")
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "#rokt",
            config: nil,
            placementOptions: nil,
            onRoktEvent: { event in
                if event is RoktEvent.HideLoadingIndicator {
                    responseConcluded.fulfill()
                }
            }
        )
        defer { viewModel.handleDisappear() }

        let firstRequestStarted = expectation(description: "First bottom-sheet offers request started")
        httpClient.onRequestCount(1) { firstRequestStarted.fulfill() }
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: { $0(["session": "old"]) })
        wait(for: [firstRequestStarted], timeout: 5.0)

        realImpl.clearSession()
        httpClient.request(at: 0).complete(statusCode: 200, data: bottomSheetFixture)
        wait(for: [responseConcluded], timeout: 5.0)
        waitForMainQueueBarrier(description: "Session-reset bottom-sheet rejection settled")

        XCTAssertEqual(stateBagSpy.addedStateIds.count, 0)
        XCTAssertEqual(httpClient.requestCount, 1)
    }

    func test_realImplementation_setSessionWithSameSessionId_preservesInFlightDeferredOverlay() throws {
        let httpClient = ControlledOffersHTTPClient()
        let realImpl = makeRealImplementation(httpClient: httpClient)
        defer { realImpl.clearSession() }
        let stateBagSpy = RecordingStateBagManager()
        realImpl.stateManager = stateBagSpy
        Rokt.shared.roktImplementation = realImpl
        let bottomSheetFixture = try bottomSheetRenderFixture()

        realImpl.setSession(RoktSession(sessionId: "sess-same", sessionToken: "jwt-1"))
        let generationBeforeRefresh = realImpl.sessionGeneration

        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "#rokt",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        defer { viewModel.handleDisappear() }

        let firstRequestStarted = expectation(description: "First bottom-sheet offers request started")
        httpClient.onRequestCount(1) { firstRequestStarted.fulfill() }
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: { $0(["session": "same"]) })
        wait(for: [firstRequestStarted], timeout: 5.0)

        realImpl.setSession(RoktSession(sessionId: "sess-same", sessionToken: "jwt-2"))
        XCTAssertEqual(realImpl.sessionGeneration, generationBeforeRefresh)

        let presentationStarted = expectation(description: "Same-session bottom-sheet presentation started")
        stateBagSpy.onStateCount(1) { presentationStarted.fulfill() }
        httpClient.request(at: 0).complete(statusCode: 200, data: bottomSheetFixture)
        wait(for: [presentationStarted], timeout: 5.0)
        waitForMainQueueBarrier(description: "Same-session bottom-sheet presentation settled")
        waitForMainQueueBarrier(description: "Post-presentation idle drain settled")

        XCTAssertEqual(stateBagSpy.addedStateIds.count, 1)
        XCTAssertEqual(httpClient.requestCount, 1)
    }

    func test_realImplementation_setSessionWithDifferentSessionId_rejectsInFlightDeferredOverlay() throws {
        let httpClient = ControlledOffersHTTPClient()
        let realImpl = makeRealImplementation(httpClient: httpClient)
        defer { realImpl.clearSession() }
        let stateBagSpy = RecordingStateBagManager()
        realImpl.stateManager = stateBagSpy
        Rokt.shared.roktImplementation = realImpl
        let bottomSheetFixture = try bottomSheetRenderFixture()

        realImpl.setSession(RoktSession(sessionId: "sess-old", sessionToken: "jwt-1"))
        let generationBeforeSwitch = realImpl.sessionGeneration

        let responseConcluded = expectation(description: "Stale response concluded after session change")
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "#rokt",
            config: nil,
            placementOptions: nil,
            onRoktEvent: { event in
                if event is RoktEvent.HideLoadingIndicator {
                    responseConcluded.fulfill()
                }
            }
        )
        defer { viewModel.handleDisappear() }

        let firstRequestStarted = expectation(description: "First bottom-sheet offers request started")
        httpClient.onRequestCount(1) { firstRequestStarted.fulfill() }
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: { $0(["session": "old"]) })
        wait(for: [firstRequestStarted], timeout: 5.0)

        realImpl.setSession(RoktSession(sessionId: "sess-new", sessionToken: "jwt-2"))
        XCTAssertNotEqual(realImpl.sessionGeneration, generationBeforeSwitch)

        httpClient.request(at: 0).complete(statusCode: 200, data: bottomSheetFixture)
        wait(for: [responseConcluded], timeout: 5.0)
        waitForMainQueueBarrier(description: "Changed-session bottom-sheet rejection settled")

        XCTAssertEqual(stateBagSpy.addedStateIds.count, 0)
        XCTAssertEqual(realImpl.getSessionId(), "sess-new")
        XCTAssertEqual(httpClient.requestCount, 1)
    }

    func test_deferredPreparation_invalidationTokenChange_closesDisplayedLayoutAndPreparesFresh() throws {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var isTriggered = true
        var prepareCalls = 0
        viewModel.handleAppear(isTriggered: { isTriggered }, prepareAttributes: { completion in
            prepareCalls += 1
            completion(["attempt": "1"])
        }, invalidationToken: "v1")
        XCTAssertEqual(prepareCalls, 1)
        let firstExecution = try XCTUnwrap(recordingImplementation.executions.first)
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        XCTAssertEqual(firstExecution.attributes, ["attempt": "1"])

        var collapsedHeights: [CGFloat] = []
        let firstLoader = firstExecution.layout
        firstLoader?.load(onSizeChanged: { collapsedHeights.append($0) }, injectedView: { Text("First") })

        // Re-showing without a token change reuses cached attributes and keeps the displayed layout.
        isTriggered = false
        viewModel.handleTriggerChange(
            false,
            isTriggeredProvider: { isTriggered },
            prepareAttributes: { _ in XCTFail("Unchanged token should not re-prepare") },
            invalidationToken: "v1"
        )
        XCTAssertTrue(collapsedHeights.isEmpty)
        if case .empty = viewModel.state {
            XCTFail("Expected displayed layout to stay mounted when token is unchanged")
        }

        isTriggered = true
        viewModel.handleTriggerChange(
            true,
            isTriggeredProvider: { isTriggered },
            prepareAttributes: { _ in XCTFail("Unchanged token should reuse cached attributes") },
            invalidationToken: "v1"
        )
        XCTAssertEqual(prepareCalls, 1)
        XCTAssertEqual(recordingImplementation.executions.count, 2)

        // Changing the invalidation token while displayed closes the placement immediately and re-prepares.
        var pendingCompletion: (([String: String]?) -> Void)?
        viewModel.handleInvalidationTokenChange(
            "v2",
            isTriggeredProvider: { isTriggered },
            prepareAttributes: { completion in
                prepareCalls += 1
                pendingCompletion = completion
            }
        )
        XCTAssertEqual(collapsedHeights, [0])
        if case .ready = viewModel.state {
            XCTFail("Expected displayed layout to close immediately when invalidationToken changes")
        }
        XCTAssertEqual(prepareCalls, 2)
        try XCTUnwrap(pendingCompletion)(["attempt": "2", "noTargeting": "true"])
        XCTAssertEqual(recordingImplementation.executions.count, 3)
        let thirdExecution = try XCTUnwrap(recordingImplementation.executions.last)
        XCTAssertEqual(thirdExecution.attributes, ["attempt": "2", "noTargeting": "true"])

        // Stale loader controls from the closed placement are ignored.
        firstLoader?.closeEmbedded()
        XCTAssertEqual(collapsedHeights, [0])
    }

    func test_deferredPreparation_sessionSwitchWhileHiddenClosesDisplayedLayout() throws {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var isTriggered = true
        viewModel.handleAppear(isTriggered: { isTriggered }, prepareAttributes: { $0(["attempt": "1"]) })
        let firstLoader = try XCTUnwrap(recordingImplementation.executions.first?.layout)
        var collapsedHeights: [CGFloat] = []
        firstLoader.load(onSizeChanged: { collapsedHeights.append($0) }, injectedView: { Text("First") })

        isTriggered = false
        viewModel.handleTriggerChange(false, isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        XCTAssertTrue(collapsedHeights.isEmpty)

        recordingImplementation.clearSession()
        isTriggered = true
        viewModel.handleTriggerChange(true, isTriggeredProvider: { isTriggered }, prepareAttributes: { $0(nil) })
        XCTAssertEqual(collapsedHeights, [0])
        if case .ready = viewModel.state {
            XCTFail("Expected stale displayed layout to close after a session switch while hidden")
        }
    }

    func test_deferredPreparation_invalidationTokenChangeWhileHiddenClosesDisplayedLayoutAndWaitsForRisingEdge() throws {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var isTriggered = true
        var prepareCalls = 0
        viewModel.handleAppear(
            isTriggered: { isTriggered },
            prepareAttributes: { completion in
                prepareCalls += 1
                completion(["attempt": "1"])
            },
            invalidationToken: "v1"
        )
        let firstLoader = try XCTUnwrap(recordingImplementation.executions.first?.layout)
        var collapsedHeights: [CGFloat] = []
        firstLoader.load(onSizeChanged: { collapsedHeights.append($0) }, injectedView: { Text("First") })

        isTriggered = false
        viewModel.handleTriggerChange(
            false,
            isTriggeredProvider: { isTriggered },
            prepareAttributes: { _ in
                XCTFail("Falling edge should not prepare")
            },
            invalidationToken: "v1"
        )
        XCTAssertTrue(collapsedHeights.isEmpty)

        viewModel.handleInvalidationTokenChange(
            "v2",
            isTriggeredProvider: { isTriggered },
            prepareAttributes: { _ in
                XCTFail("Token change while untriggered should not prepare")
            }
        )
        XCTAssertEqual(collapsedHeights, [0])
        if case .ready = viewModel.state {
            XCTFail("Expected displayed embedded layout to close on token change while hidden")
        }
        XCTAssertEqual(prepareCalls, 1)
        XCTAssertEqual(recordingImplementation.executions.count, 1)

        isTriggered = true
        viewModel.handleTriggerChange(
            true,
            isTriggeredProvider: { isTriggered },
            prepareAttributes: { completion in
                prepareCalls += 1
                completion(["attempt": "2"])
            },
            invalidationToken: "v2"
        )
        XCTAssertEqual(prepareCalls, 2)
        XCTAssertEqual(recordingImplementation.executions.count, 2)
        XCTAssertEqual(recordingImplementation.executions.last?.attributes, ["attempt": "2"])

        let secondLoader = try XCTUnwrap(recordingImplementation.executions.last?.layout)
        var secondCollapsedHeights: [CGFloat] = []
        secondLoader.load(onSizeChanged: { secondCollapsedHeights.append($0) }, injectedView: { Text("Second") })

        isTriggered = false
        viewModel.handleTriggerChange(
            false,
            isTriggeredProvider: { isTriggered },
            prepareAttributes: { _ in
                XCTFail("Falling edge with token change should not prepare")
            },
            invalidationToken: "v3"
        )
        XCTAssertEqual(secondCollapsedHeights, [0])
        if case .ready = viewModel.state {
            XCTFail("Expected displayed embedded layout to close on falling edge with token change")
        }
        XCTAssertEqual(prepareCalls, 2)

        isTriggered = true
        viewModel.handleTriggerChange(
            true,
            isTriggeredProvider: { isTriggered },
            prepareAttributes: { completion in
                prepareCalls += 1
                completion(["attempt": "3"])
            },
            invalidationToken: "v3"
        )
        XCTAssertEqual(prepareCalls, 3)
        XCTAssertEqual(recordingImplementation.executions.count, 3)
        XCTAssertEqual(recordingImplementation.executions.last?.attributes, ["attempt": "3"])
    }

    func test_deferredPreparation_invalidationTokenChange_cancelsInFlightPreparationAndQueuedRetry() {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var isTriggered = true
        var firstCompletion: (([String: String]?) -> Void)?
        viewModel.handleAppear(isTriggered: { isTriggered }, prepareAttributes: { completion in
            firstCompletion = completion
        }, invalidationToken: "v1")
        XCTAssertNotNil(firstCompletion)

        isTriggered = false
        viewModel.handleInvalidationTokenChange("v2", isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        // Flip live trigger true before delivering the old completion to prove generation invalidation,
        // not the live trigger check, drops the stale completion.
        isTriggered = true
        firstCompletion?(["attempt": "stale"])
        XCTAssertTrue(recordingImplementation.executions.isEmpty)

        recordingImplementation.shouldAcceptExecute = false
        viewModel.handleTriggerChange(
            true,
            isTriggeredProvider: { isTriggered },
            prepareAttributes: { completion in
                completion(["attempt": "busy"])
            },
            invalidationToken: "v2"
        )
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        XCTAssertEqual(recordingImplementation.pendingIdleRetries.count, 1)

        isTriggered = false
        viewModel.handleInvalidationTokenChange("v3", isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in })
        isTriggered = true
        recordingImplementation.shouldAcceptExecute = true
        recordingImplementation.drainIdleRetries()
        XCTAssertEqual(recordingImplementation.executions.count, 1)
    }

    func test_deferredPreparation_invalidationTokenChange_cancelsInFlightPreparationAndRepreparesInPlace() throws {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var isTriggered = true
        var completions: [([String: String]?) -> Void] = []
        viewModel.handleAppear(isTriggered: { isTriggered }, prepareAttributes: { completion in
            completions.append(completion)
        }, invalidationToken: "v1")
        XCTAssertEqual(completions.count, 1)

        viewModel.handleInvalidationTokenChange(
            "v2",
            isTriggeredProvider: { isTriggered },
            prepareAttributes: { completion in
                completions.append(completion)
            }
        )
        XCTAssertEqual(completions.count, 2)

        let staleCompletion = try XCTUnwrap(completions.first)
        staleCompletion(["email": "user@example.invalid"])
        XCTAssertTrue(recordingImplementation.executions.isEmpty)

        let freshCompletion = try XCTUnwrap(completions.last)
        freshCompletion(["email": "user@example.invalid", "noTargeting": "true"])
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        let firstExecution = try XCTUnwrap(recordingImplementation.executions.first)
        XCTAssertEqual(
            firstExecution.attributes,
            ["email": "user@example.invalid", "noTargeting": "true"]
        )

        // Simultaneous trigger rising edge and new token prepares once and ignores the duplicate token callback.
        isTriggered = false
        viewModel.handleTriggerChange(
            false,
            isTriggeredProvider: { isTriggered },
            prepareAttributes: { _ in },
            invalidationToken: "v2"
        )
        isTriggered = true
        var risingEdgePrepareCalls = 0
        viewModel.handleTriggerChange(
            true,
            isTriggeredProvider: { isTriggered },
            prepareAttributes: { completion in
                risingEdgePrepareCalls += 1
                completion(["attempt": "3"])
            },
            invalidationToken: "v3"
        )
        viewModel.handleInvalidationTokenChange("v3", isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in
            XCTFail("Token already consumed by rising edge should not start a duplicate preparation")
        })
        XCTAssertEqual(risingEdgePrepareCalls, 1)
        XCTAssertEqual(recordingImplementation.executions.count, 2)
    }

    func test_deferredPreparation_tokenOnlyCaller_simultaneousTriggerAndTokenChangeReprepares() throws {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var isTriggered = false
        viewModel.handleAppear(
            isTriggered: { isTriggered },
            prepareAttributes: { $0(["email": "user@example.invalid"]) },
            invalidationToken: "v1"
        )
        XCTAssertTrue(recordingImplementation.executions.isEmpty)

        isTriggered = true
        viewModel.handleTriggerChange(
            true,
            isTriggeredProvider: { isTriggered },
            prepareAttributes: { $0(["email": "user@example.invalid", "noTargeting": "true"]) },
            invalidationToken: "v2"
        )
        viewModel.handleInvalidationTokenChange("v2", isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in
            XCTFail("Duplicate token callback after simultaneous trigger should not re-prepare")
        })
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        let execution = try XCTUnwrap(recordingImplementation.executions.first)
        XCTAssertEqual(
            execution.attributes,
            ["email": "user@example.invalid", "noTargeting": "true"]
        )
    }

    func test_retainedLayout_replacedEventCallbackReceivesLaterExecutionEvents() throws {
        var deliveredTo: [String] = []
        let viewModel = RoktLayoutViewModel(
            identifier: "OrderComplete",
            location: "Location1",
            attributes: ["email": "user@example.invalid"],
            config: nil,
            placementOptions: nil,
            onRoktEvent: { _ in deliveredTo.append("A") }
        )
        var isTriggered = true
        viewModel.handleAppear(isTriggered: { isTriggered }, prepareAttributes: nil)
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        try XCTUnwrap(recordingImplementation.executions.last?.eventHandler)(RoktEvent.PlacementReady(identifier: nil))
        XCTAssertEqual(deliveredTo, ["A"])

        viewModel.updateEventHandler { _ in deliveredTo.append("B") }
        isTriggered = false
        viewModel.handleTriggerChange(false, isTriggeredProvider: { isTriggered }, prepareAttributes: nil)
        isTriggered = true
        viewModel.handleTriggerChange(true, isTriggeredProvider: { isTriggered }, prepareAttributes: nil)
        XCTAssertEqual(recordingImplementation.executions.count, 2)
        try XCTUnwrap(recordingImplementation.executions.last?.eventHandler)(RoktEvent.PlacementReady(identifier: nil))
        XCTAssertEqual(deliveredTo, ["A", "B"])

        viewModel.updateEventHandler(nil)
        isTriggered = false
        viewModel.handleTriggerChange(false, isTriggeredProvider: { isTriggered }, prepareAttributes: nil)
        isTriggered = true
        viewModel.handleTriggerChange(true, isTriggeredProvider: { isTriggered }, prepareAttributes: nil)
        XCTAssertEqual(recordingImplementation.executions.count, 3)
        XCTAssertFalse(try XCTUnwrap(recordingImplementation.executions.last).hasEventHandler)
        XCTAssertEqual(deliveredTo, ["A", "B"])
    }

    func test_deferredPreparation_executionReportsToCallbackCapturedWhenPreparationStarted() throws {
        var deliveredTo: [String] = []
        let viewModel = RoktLayoutViewModel(
            identifier: "OrderComplete",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: { _ in deliveredTo.append("A") }
        )
        var isTriggered = true
        var pendingCompletion: (([String: String]?) -> Void)?
        viewModel.handleAppear(isTriggered: { isTriggered }, prepareAttributes: { completion in
            pendingCompletion = completion
        }, invalidationToken: "v1")

        // A parent re-render supplies callback B while A's preparation is still pending.
        viewModel.updateEventHandler { _ in deliveredTo.append("B") }
        try XCTUnwrap(pendingCompletion)(["attempt": "1"])
        try XCTUnwrap(recordingImplementation.executions.last?.eventHandler)(RoktEvent.PlacementReady(identifier: nil))
        XCTAssertEqual(deliveredTo, ["A"])

        // A token invalidation prepares with B, so its execution reports to B.
        viewModel.handleInvalidationTokenChange(
            "v2",
            isTriggeredProvider: { isTriggered },
            prepareAttributes: { $0(["attempt": "2"]) }
        )
        XCTAssertEqual(recordingImplementation.executions.count, 2)
        try XCTUnwrap(recordingImplementation.executions.last?.eventHandler)(RoktEvent.PlacementReady(identifier: nil))
        XCTAssertEqual(deliveredTo, ["A", "B"])
    }

    func test_deferredPreparation_mountScopedBusyRetryUsesSameCallbackAsItsAttempt() throws {
        for replacement in ["B", nil] as [String?] {
            recordingImplementation.executions.removeAll()
            recordingImplementation.pendingIdleRetries.removeAll()
            recordingImplementation.shouldAcceptExecute = true
            var deliveredTo: [String] = []
            let viewModel = RoktLayoutViewModel(
                identifier: "OrderComplete",
                location: "Location1",
                config: nil,
                placementOptions: nil,
                onRoktEvent: { _ in deliveredTo.append("A") }
            )
            var isTriggered = false
            // Mount-scoped: prepares on appear while untriggered, capturing callback A.
            viewModel.handleAppear(isTriggered: { isTriggered }, prepareAttributes: { $0(["attempt": "cached"]) })
            XCTAssertTrue(recordingImplementation.executions.isEmpty)

            let newHandler: ((RoktEvent) -> Void)? = replacement.map { name in { _ in deliveredTo.append(name) } }
            viewModel.updateEventHandler(newHandler)

            // The cached attempt lands while the SDK is busy, then retries once idle.
            recordingImplementation.shouldAcceptExecute = false
            isTriggered = true
            viewModel.handleTriggerChange(true, isTriggeredProvider: { isTriggered }, prepareAttributes: nil)
            XCTAssertEqual(recordingImplementation.executions.count, 1)
            recordingImplementation.shouldAcceptExecute = true
            recordingImplementation.drainIdleRetries()
            XCTAssertEqual(recordingImplementation.executions.count, 2)

            for execution in recordingImplementation.executions {
                XCTAssertEqual(execution.hasEventHandler, replacement != nil)
                execution.eventHandler?(RoktEvent.PlacementReady(identifier: nil))
            }
            XCTAssertEqual(deliveredTo, replacement.map { [$0, $0] } ?? [])
        }
    }

    func test_deferredPreparation_mountScopedTokenChangeWhileUntriggeredWaitsForRisingEdge() throws {
        let viewModel = RoktLayoutViewModel(
            identifier: "OrderComplete",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var isTriggered = false
        var prepareCalls = 0
        viewModel.handleAppear(isTriggered: { isTriggered }, prepareAttributes: { completion in
            prepareCalls += 1
            completion(["attempt": "mount"])
        }, invalidationToken: "v1")
        XCTAssertEqual(prepareCalls, 1)

        viewModel.handleInvalidationTokenChange("v2", isTriggeredProvider: { isTriggered }, prepareAttributes: { _ in
            XCTFail("Token change while untriggered should not prepare")
        })
        XCTAssertTrue(recordingImplementation.executions.isEmpty)

        isTriggered = true
        viewModel.handleTriggerChange(true, isTriggeredProvider: { isTriggered }, prepareAttributes: { completion in
            prepareCalls += 1
            completion(["attempt": "after-token"])
        }, invalidationToken: "v2")
        XCTAssertEqual(prepareCalls, 2)
        XCTAssertEqual(recordingImplementation.executions.last?.attributes, ["attempt": "after-token"])
    }

    func test_deferredPreparation_tokenFirstSimultaneousChangePreparesOnce() throws {
        let viewModel = RoktLayoutViewModel(
            identifier: "OrderComplete",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var isTriggered = false
        viewModel.handleAppear(
            isTriggered: { isTriggered },
            prepareAttributes: { $0(["attempt": "mount"]) },
            invalidationToken: "v1"
        )

        var prepareCalls = 0
        var pendingCompletion: (([String: String]?) -> Void)?
        let preparer: (@escaping ([String: String]?) -> Void) -> Void = { completion in
            prepareCalls += 1
            pendingCompletion = completion
        }
        isTriggered = true
        viewModel.handleInvalidationTokenChange("v2", isTriggeredProvider: { isTriggered }, prepareAttributes: preparer)
        viewModel.handleTriggerChange(
            true,
            isTriggeredProvider: { isTriggered },
            prepareAttributes: preparer,
            invalidationToken: "v2"
        )
        XCTAssertEqual(prepareCalls, 1)
        XCTAssertTrue(recordingImplementation.executions.isEmpty)

        try XCTUnwrap(pendingCompletion)(["attempt": "token-first"])
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        XCTAssertEqual(recordingImplementation.executions.first?.attributes, ["attempt": "token-first"])
    }

    func test_deferredPreparation_constantBindingReShowWithTokenChangeExecutesFreshAttributes() throws {
        final class ConstantTriggerController: ObservableObject {
            @Published var sdkTriggered = true
            @Published var attempt = 1
            @Published var token = 0
        }

        struct ConstantMountedHostView: View {
            @ObservedObject var controller: ConstantTriggerController
            let onTriggerRendered: (Bool) -> Void
            let onPrepare: (Int, @escaping ([String: String]?) -> Void) -> Void

            var body: some View {
                let currentAttempt = controller.attempt
                RoktLayout(
                    sdkTriggered: .constant(controller.sdkTriggered),
                    identifier: "OrderComplete",
                    location: "Location1",
                    deferredAttributes: RoktLayoutDeferredAttributes(
                        invalidationToken: controller.token
                    ) { completion in
                        onPrepare(currentAttempt, completion)
                    }
                )
                .onChange(of: controller.sdkTriggered) { onTriggerRendered($0) }
            }
        }

        var executionExpectation = expectation(description: "First execution")
        recordingImplementation.onExecute = { executionExpectation.fulfill() }
        var triggerRendered: XCTestExpectation?
        let controller = ConstantTriggerController()
        let rootView = ConstantMountedHostView(
            controller: controller,
            onTriggerRendered: { isTriggered in
                if !isTriggered { triggerRendered?.fulfill() }
            },
            onPrepare: { attempt, completion in
                completion(["attempt": "\(attempt)"])
            }
        )
        let host = UIHostingController(rootView: rootView)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        activeWindow = window

        wait(for: [executionExpectation], timeout: 5.0)
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        let firstExecution = try XCTUnwrap(recordingImplementation.executions.first)
        XCTAssertEqual(firstExecution.attributes, ["attempt": "1"])

        let falseRendered = expectation(description: "Falling edge rendered")
        triggerRendered = falseRendered
        controller.sdkTriggered = false
        wait(for: [falseRendered], timeout: 5.0)
        triggerRendered = nil

        executionExpectation = expectation(description: "Second execution")
        controller.attempt = 2
        controller.token = 1
        controller.sdkTriggered = true
        wait(for: [executionExpectation], timeout: 5.0)

        XCTAssertEqual(recordingImplementation.executions.count, 2)
        let secondExecution = try XCTUnwrap(recordingImplementation.executions.last)
        XCTAssertEqual(secondExecution.attributes, ["attempt": "2"])
    }

    func test_deferredPreparation_invalidationTokenChange_doesNotReviveAfterClearSession() throws {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var prepareCalls = 0
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: { completion in
            prepareCalls += 1
            completion(["attempt": "\(prepareCalls)"])
        }, invalidationToken: "v1")
        XCTAssertEqual(prepareCalls, 1)
        XCTAssertEqual(recordingImplementation.executions.count, 1)

        var collapsedHeights: [CGFloat] = []
        let firstLoader = try XCTUnwrap(recordingImplementation.executions.first?.layout)
        firstLoader.load(onSizeChanged: { collapsedHeights.append($0) }, injectedView: { Text("First") })
        if case .empty = viewModel.state {
            XCTFail("Expected initial layout to render before clearSession")
        }
        XCTAssertTrue(collapsedHeights.isEmpty)

        recordingImplementation.clearSession()

        viewModel.handleInvalidationTokenChange(
            "v2",
            isTriggeredProvider: { true },
            prepareAttributes: { completion in
                prepareCalls += 1
                completion(["attempt": "revived"])
            }
        )
        viewModel.handleInvalidationTokenChange(
            "v3",
            isTriggeredProvider: { true },
            prepareAttributes: { completion in
                prepareCalls += 1
                completion(["attempt": "revived-again"])
            }
        )

        XCTAssertEqual(collapsedHeights, [0])
        if case .ready = viewModel.state {
            XCTFail("Expected displayed layout to stay closed when token changes after clearSession")
        }
        XCTAssertEqual(prepareCalls, 1)
        XCTAssertEqual(recordingImplementation.executions.count, 1)
    }

    func test_deferredPreparation_invalidationTokenChange_doesNotReviveAfterPrivacyOptOut() throws {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var prepareCalls = 0
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: { completion in
            prepareCalls += 1
            completion(["attempt": "\(prepareCalls)"])
        }, invalidationToken: "v1")
        XCTAssertEqual(prepareCalls, 1)
        XCTAssertEqual(recordingImplementation.executions.count, 1)

        var collapsedHeights: [CGFloat] = []
        let firstLoader = try XCTUnwrap(recordingImplementation.executions.first?.layout)
        firstLoader.load(onSizeChanged: { collapsedHeights.append($0) }, injectedView: { Text("First") })
        if case .empty = viewModel.state {
            XCTFail("Expected initial layout to render before privacy opt-out")
        }
        XCTAssertTrue(collapsedHeights.isEmpty)

        recordingImplementation.setPrivacyControl(RoktPrivacyControl(noTargeting: true))

        viewModel.handleInvalidationTokenChange(
            "v2",
            isTriggeredProvider: { true },
            prepareAttributes: { completion in
                prepareCalls += 1
                completion(["attempt": "revived-optout"])
            }
        )
        // Opting back in and changing the token again must still not revive the invalidated screen.
        recordingImplementation.setPrivacyControl(RoktPrivacyControl(noTargeting: false))
        viewModel.handleInvalidationTokenChange(
            "v3",
            isTriggeredProvider: { true },
            prepareAttributes: { completion in
                prepareCalls += 1
                completion(["attempt": "revived-optin"])
            }
        )

        XCTAssertEqual(collapsedHeights, [0])
        if case .ready = viewModel.state {
            XCTFail("Expected displayed layout to stay closed when token changes after privacy opt-out")
        }
        XCTAssertEqual(prepareCalls, 1)
        XCTAssertEqual(recordingImplementation.executions.count, 1)
    }

    func test_deferredPreparation_offScreenClearSession_staysTerminalOnReturn() throws {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var prepareCalls = 0
        let preparer: Rokt_Widget.RoktLayoutViewModel.AttributePreparer = { completion in
            prepareCalls += 1
            completion(["attempt": "\(prepareCalls)"])
        }

        // Show, select, and render on screen.
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: preparer, invalidationToken: "v1")
        XCTAssertEqual(prepareCalls, 1)
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        let firstLoader = try XCTUnwrap(recordingImplementation.executions.first?.layout)
        firstLoader.load(onSizeChanged: { _ in }, injectedView: { Text("Initial") })
        if case .empty = viewModel.state {
            XCTFail("Expected initial layout to render before navigating away")
        }

        // Navigate away, reset session while off-screen, then return to the same screen instance.
        viewModel.handleDisappear()
        recordingImplementation.clearSession()
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: preparer, invalidationToken: "v1")

        XCTAssertEqual(prepareCalls, 1)
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        if case .ready = viewModel.state {
            XCTFail("Expected screen instance to stay empty after off-screen clearSession")
        }

        // A new screen instance selects again in the new session.
        let nextScreenViewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        nextScreenViewModel.handleAppear(isTriggered: { true }, prepareAttributes: preparer, invalidationToken: "v1")
        XCTAssertEqual(prepareCalls, 2)
        XCTAssertEqual(recordingImplementation.executions.count, 2)
    }

    func test_deferredPreparation_offScreenPrivacyOptOut_staysTerminalOnReturnEvenAfterOptingBackIn() throws {
        let viewModel = RoktLayoutViewModel(
            identifier: "CheckoutView",
            location: "Location1",
            config: nil,
            placementOptions: nil,
            onRoktEvent: nil
        )
        var prepareCalls = 0
        let preparer: Rokt_Widget.RoktLayoutViewModel.AttributePreparer = { completion in
            prepareCalls += 1
            completion(["attempt": "\(prepareCalls)"])
        }

        // Show, select, and render on screen.
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: preparer, invalidationToken: "v1")
        XCTAssertEqual(prepareCalls, 1)
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        let firstLoader = try XCTUnwrap(recordingImplementation.executions.first?.layout)
        firstLoader.load(onSizeChanged: { _ in }, injectedView: { Text("Initial") })
        if case .empty = viewModel.state {
            XCTFail("Expected initial layout to render before navigating away")
        }

        // Navigate away, opt out and opt back in while off-screen, then return to the same screen instance.
        viewModel.handleDisappear()
        recordingImplementation.setPrivacyControl(RoktPrivacyControl(noTargeting: true))
        recordingImplementation.setPrivacyControl(RoktPrivacyControl(noTargeting: false))
        viewModel.handleAppear(isTriggered: { true }, prepareAttributes: preparer, invalidationToken: "v1")

        XCTAssertEqual(prepareCalls, 1)
        XCTAssertEqual(recordingImplementation.executions.count, 1)
        if case .ready = viewModel.state {
            XCTFail("Expected screen instance to stay empty after off-screen privacy opt-out")
        }
    }
}

private final class RecordingStateBagManager: StateBagManaging {
    private let lock = NSLock()
    private let wrapped = StateBagManager()
    private var recordedStateIds: [String] = []
    private var waiters: [(count: Int, handler: () -> Void)] = []

    var addedStateIds: [String] {
        lock.withLock { recordedStateIds }
    }

    func onStateCount(_ count: Int, perform handler: @escaping () -> Void) {
        let shouldFireNow: Bool = lock.withLock {
            if recordedStateIds.count >= count {
                return true
            }
            waiters.append((count: count, handler: handler))
            return false
        }
        if shouldFireNow {
            handler()
        }
    }

    func addState(id: String, state: any Bag) {
        wrapped.addState(id: id, state: state)
        let readyWaiters: [() -> Void] = lock.withLock {
            recordedStateIds.append(id)
            let count = recordedStateIds.count
            let ready = waiters.filter { $0.count <= count }.map(\.handler)
            waiters.removeAll { $0.count <= count }
            return ready
        }
        readyWaiters.forEach { $0() }
    }

    func removeState(id: String) {
        wrapped.removeState(id: id)
    }

    func getState(id: String) -> (any Bag)? {
        wrapped.getState(id: id)
    }

    func increasePlacements(id: String) {
        wrapped.increasePlacements(id: id)
    }

    func decreasePlacements(id: String) {
        wrapped.decreasePlacements(id: id)
    }

    func initiateInstantPurchase(id: String) {
        wrapped.initiateInstantPurchase(id: id)
    }

    func finishInstantPurchase(id: String) {
        wrapped.finishInstantPurchase(id: id)
    }

    func find(where predicate: (any Bag) -> Bool) -> (any Bag)? {
        wrapped.find(where: predicate)
    }
}
