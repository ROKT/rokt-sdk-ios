import UIKit
import XCTest
@testable import Rokt_Widget
@testable internal import RoktUXHelper

/// Drives `RoktInternalImplementation.execute(...)` through the v2 offers path so the
/// call-site wiring is exercised end to end: the offers service factory, the success
/// hand-off to the renderer, the failure handler, and the Mock-environment offline
/// transport. The offers stack itself is unit-tested in `TestOffersService`;
/// this covers the glue that joins it to `execute`.
final class TestOffersExecuteWiring: XCTestCase {

    /// Captures the experience string handed to the renderer so the success path is
    /// observable without depending on the on-screen render completing.
    private final class CapturingImplementation: RoktInternalImplementation {
        var capturedPage: String?
        var capturedPayload: LayoutPageExecutePayload?
        /// Off for tests that only inspect the payload: a rendered placement keeps emitting events
        /// through the shared SDK instance after the test ends, into whichever test runs next.
        var rendersPlacements = true
        override func processLayoutPageExecutePayload(
            _ page: String,
            selectionId: String,
            viewName: String? = nil,
            attributes: [String: String],
            cacheGeneration: String? = nil,
            config: RoktConfig? = nil,
            privacyControl: RoktPrivacyControl? = nil
        ) -> LayoutPageExecutePayload? {
            capturedPage = page
            let payload = super.processLayoutPageExecutePayload(
                page, selectionId: selectionId, viewName: viewName, attributes: attributes,
                cacheGeneration: cacheGeneration, config: config, privacyControl: privacyControl
            )
            capturedPayload = payload
            return rendersPlacements ? payload : nil
        }
    }

    /// One queued transport outcome: a body + status, or a transport-level error.
    private final class StubHTTPClient: HTTPClientAdapter {
        private let data: Data?
        private let status: Int
        private let error: Error?
        private let onRequest: ((RoktHTTPParameters?) -> Void)?
        init(data: Data?, status: Int, error: Error? = nil, onRequest: ((RoktHTTPParameters?) -> Void)? = nil) {
            self.data = data
            self.status = status
            self.error = error
            self.onRequest = onRequest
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
            onRequest?(parameters)
            let url = URL(string: urlAddress) ?? URL(string: Environment.Prod.gatewayBaseURL)!
            let result = RoktHTTPRequestResult(
                httpURLResponse: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil),
                responseData: data,
                responseError: error,
                jsonSerialisedResponseData: .success(NSNull())
            )
            completionQueue.async { completionHandler?(result) }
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

    private var impl: CapturingImplementation!
    private var window: UIWindow!
    private var originalEnvironment: Environment!

    override func setUp() {
        super.setUp()
        RoktSDKDateHandler.customDate = nil
        originalEnvironment = config.environment
        Self.prepareExperienceCacheTestFiles()
        Self.deleteExperienceCacheTestFiles()
        impl = CapturingImplementation()
        // A real window/root so the success render hand-off has somewhere to attach.
        window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
    }

    override func tearDown() {
        RoktSDKDateHandler.customDate = nil
        Self.deleteExperienceCacheTestFiles()
        config.environment = originalEnvironment
        window?.isHidden = true
        window = nil
        impl = nil
        super.tearDown()
    }

    /// Brings the SDK to `isInitialized` with a stubbed init response.
    private func initialize(cacheEnabled: Bool = false) {
        impl.makeTxnInitServiceOverride = { tagId, _ in
            let stub = StubHTTPClient(data: Data(
                """
                {
                  "session_id": "sess-1",
                  "session_token": { "token": "jwt", "expires_at": 32503680000000 },
                  "feature_flags": { "rokt-tracking-status": true, "mobile-sdk-use-sdk-cache": \(cacheEnabled) },
                  "fonts": []
                }
                """.utf8
            ), status: 200)
            return TxnInitService(
                environment: .Prod,
                accountId: tagId,
                sdkVersion: "5.2.2",
                layoutSchemaVersion: "1.0",
                httpClient: stub
            )
        }
        impl.initWith(roktTagId: "tag-1", mParticleKitDetails: nil)
        waitUntil({ self.impl.isInitialized }, timeout: 10)
    }

    private func offersOverride(
        data: Data?,
        status: Int,
        error: Error? = nil,
        attributeEnrichment: AttributeEnrichment = .shared,
        onRequest: ((RoktHTTPParameters?) -> Void)? = nil
    ) -> (String) -> OffersService {
        { tagId in
            OffersService(
                environment: .Prod,
                accountId: tagId,
                sdkVersion: "5.2.2",
                layoutSchemaVersion: "2.8",
                sessionManager: TxnSessionManager(),
                httpClient: StubHTTPClient(data: data, status: status, error: error, onRequest: onRequest),
                attributeEnrichment: attributeEnrichment,
                maxRetries: 0,
                sleep: { _ in }
            )
        }
    }

    private func renderFixture() throws -> Data {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "offers_render", withExtension: "json"),
            "offers_render.json missing from the test bundle"
        )
        return try Data(contentsOf: url)
    }

    func test_execute_v2Offers_success_handsRenderablePageToRenderer() throws {
        initialize()
        impl.makeOffersServiceOverride = offersOverride(data: try renderFixture(), status: 200)

        // `pageinit` is a 13-digit epoch-ms in the past, so the timing parity block records it.
        impl.execute(viewName: "checkout", attributes: ["email": "a@b.com", "pageinit": "1700000000000"], config: nil)

        waitUntil({ self.impl.capturedPage != nil }, timeout: 10)
        let page = try XCTUnwrap(impl.capturedPage)
        XCTAssertTrue(page.contains("render-session"), "renderer should receive the adapted offers experience")
    }

    func test_execute_v2Offers_failure_emitsPlacementFailure() {
        initialize()
        impl.makeOffersServiceOverride = offersOverride(data: nil, status: 500)

        let failed = expectation(description: "placement failure surfaced")
        impl.execute(viewName: "checkout", attributes: [:], config: nil) { event in
            if event is RoktEvent.PlacementFailure { failed.fulfill() }
        }

        wait(for: [failed], timeout: 5)
    }

    func test_execute_v2Offers_mockEnvironment_usesOfflineOffersTransport() {
        config.environment = .Mock
        initialize()
        // No offers override: defaultOffersService builds the Mock offline transport.

        impl.execute(viewName: "checkout", attributes: [:], config: nil)

        // The offline transport still decodes + adapts, so the success hand-off runs.
        waitUntil({ self.impl.capturedPage != nil }, timeout: 10)
        XCTAssertNotNil(impl.capturedPage)
    }

    func test_execute_v2Offers_cacheEnabled_writesThenReusesCachedExperience() throws {
        initialize(cacheEnabled: true)
        impl.makeOffersServiceOverride = offersOverride(data: try renderFixture(), status: 200)

        let viewName = "checkout"
        let attributes = ["email": "cache@rokt.com"]
        let cacheDuration = TimeInterval(300)
        let cacheConfig = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: cacheDuration))
            .build()

        // First execute fetches offers and writes the experience to the cache.
        impl.execute(viewName: viewName, attributes: attributes, config: cacheConfig)
        waitUntil({ self.impl.capturedPage != nil }, timeout: 10)
        XCTAssertNotNil(impl.capturedPage)

        // Wait for the asynchronous cache write to flush before reusing it. A busy host can delay it, so
        // the wait is generous. It is not a timing assertion.
        waitUntil({
            ExperienceCacheManager.getCachedExperienceResponse(
                viewName: viewName, attributes: attributes, cacheDuration: cacheDuration
            ) != nil
        }, timeout: 60)
        XCTAssertNotNil(ExperienceCacheManager.getCachedExperienceResponse(
            viewName: viewName, attributes: attributes, cacheDuration: cacheDuration
        ))

        // Second execute serves the cached experience instead of fetching again.
        impl.capturedPage = nil
        impl.execute(viewName: viewName, attributes: attributes, config: cacheConfig)
        waitUntil({ self.impl.capturedPage != nil }, timeout: 10)
        XCTAssertTrue(try XCTUnwrap(impl.capturedPage).contains("render-session"))
    }

    /// A response fetched after the cached one expired is a new experience: the dismissal the
    /// customer gave the expired one must not stop the fresh one from rendering.
    func test_execute_cacheExpired_freshResponseStartsWithCleanPluginState() throws {
        let fixture = try executeAndDismissCachedPlacement()

        RoktSDKDateHandler.customDate = RoktSDKDateHandler.currentDate().addingTimeInterval(fixture.cacheDuration + 1)
        impl.capturedPayload = nil
        impl.execute(viewName: fixture.viewName, attributes: fixture.attributes, config: fixture.config)
        waitUntil({ self.impl.capturedPayload != nil }, timeout: 10)

        XCTAssertEqual(fixture.offersRequests(), 2, "an expired cache must go back to the network")
        XCTAssertNotEqual(impl.capturedPayload?.cacheProperties?.generation, fixture.generation)
        XCTAssertEqual(impl.capturedPayload?.cacheProperties?.pluginViewStates,
                       [RoktPluginViewState(pluginId: Self.renderPluginId)])
    }

    /// Within the TTL the cached experience is the same one the customer dismissed, so it stays dismissed.
    func test_execute_withinTTL_cacheHitRestoresDismissedState() throws {
        let fixture = try executeAndDismissCachedPlacement()

        impl.capturedPayload = nil
        impl.execute(viewName: fixture.viewName, attributes: fixture.attributes, config: fixture.config)
        waitUntil({ self.impl.capturedPayload != nil }, timeout: 10)

        XCTAssertEqual(fixture.offersRequests(), 1, "a valid cache must not go back to the network")
        XCTAssertEqual(impl.capturedPayload?.cacheProperties?.generation, fixture.generation)
        XCTAssertEqual(impl.capturedPayload?.cacheProperties?.pluginViewStates, [Self.dismissedState])
    }

    // MARK: Per-call purchase attributes and cache config

    /// Records the attributes of every offers request body, with no enrichment added, so a test
    /// can compare them to the attributes the call passed.
    private func recordOffersRequests() throws -> () -> [[String: String]] {
        var bodies: [[String: String]] = []
        impl.makeOffersServiceOverride = offersOverride(
            data: try renderFixture(),
            status: 200,
            attributeEnrichment: AttributeEnrichment(enrichers: []),
            onRequest: { parameters in
                bodies.append(parameters?["attributes"] as? [String: String] ?? [:])
            }
        )
        return { bodies }
    }

    private func executeAndWait(viewName: String,
                                attributes: [String: String],
                                config: RoktConfig?) {
        impl.capturedPayload = nil
        impl.execute(viewName: viewName, attributes: attributes, config: config)
        waitUntil({ self.impl.capturedPayload != nil }, timeout: 10)
    }

    private func waitForCachedResponse(viewName: String, cacheKey: [String: String], cacheDuration: TimeInterval) {
        waitUntil({
            ExperienceCacheManager.getCachedExperienceResponse(
                viewName: viewName, attributes: cacheKey, cacheDuration: cacheDuration
            ) != nil
        }, timeout: 60)
    }

    /// With a fixed cache key, a later call with a different payment type must still reach the
    /// network and send its own payment type, not be served the response cached for the earlier call.
    func test_execute_fixedCacheAttributes_newPaymentType_sendsNewValue() throws {
        initialize(cacheEnabled: true)
        impl.rendersPlacements = false
        let bodies = try recordOffersRequests()
        let viewName = "checkout"
        let cacheKey = ["region": "US"]
        let cacheDuration = TimeInterval(300)
        let config = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: cacheDuration, cacheAttributes: cacheKey))
            .build()

        executeAndWait(viewName: viewName, attributes: ["email": "a@b.com", "paymentType": "card"], config: config)
        waitForCachedResponse(viewName: viewName,
                              cacheKey: ["region": "US", "paymentType": "card"],
                              cacheDuration: cacheDuration)

        executeAndWait(viewName: viewName, attributes: ["email": "a@b.com", "paymentType": "wallet"], config: config)

        XCTAssertEqual(bodies().count, 2, "a call carrying a payment type must not be served from the cache")
        XCTAssertEqual(bodies().last?["paymentType"], "wallet")
    }

    /// The control for the test above: without a purchase attribute the same call is still a cache hit.
    func test_execute_fixedCacheAttributes_noPurchaseAttribute_stillReadsCache() throws {
        initialize(cacheEnabled: true)
        impl.rendersPlacements = false
        let bodies = try recordOffersRequests()
        let viewName = "checkout"
        let cacheKey = ["region": "US"]
        let cacheDuration = TimeInterval(300)
        let config = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: cacheDuration, cacheAttributes: cacheKey))
            .build()

        executeAndWait(viewName: viewName, attributes: ["email": "a@b.com"], config: config)
        waitForCachedResponse(viewName: viewName, cacheKey: cacheKey, cacheDuration: cacheDuration)

        executeAndWait(viewName: viewName, attributes: ["email": "c@d.com"], config: config)

        XCTAssertEqual(bodies().count, 1)
        XCTAssertNotNil(impl.capturedPayload?.cacheProperties)
    }

    /// With a fixed key, a repeat of the same purchase (or a later call still carrying the same purchase
    /// attributes) is served from the cache: its key holds the same purchase values.
    func test_execute_fixedCacheAttributes_samePurchaseAttributes_readsCache() throws {
        initialize(cacheEnabled: true)
        impl.rendersPlacements = false
        let bodies = try recordOffersRequests()
        let viewName = "checkout"
        let cacheDuration = TimeInterval(300)
        let config = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: cacheDuration, cacheAttributes: ["region": "US"]))
            .build()
        let purchase = ["email": "a@b.com", "paymentType": "card", "orderId": "1"]

        executeAndWait(viewName: viewName, attributes: purchase, config: config)
        waitForCachedResponse(viewName: viewName,
                              cacheKey: ["region": "US", "paymentType": "card", "orderId": "1"],
                              cacheDuration: cacheDuration)

        executeAndWait(viewName: viewName, attributes: purchase, config: config)

        XCTAssertEqual(bodies().count, 1)
        XCTAssertNotNil(impl.capturedPayload?.cacheProperties)
    }

    /// With a fixed key, the response fetched for a purchase is cached under that purchase, so a later
    /// call without purchase attributes is never served it. The cache holds one response at a time, so
    /// the purchase response replaced the first one and the third call goes back to the network.
    func test_execute_fixedCacheAttributes_purchaseResponseIsNotServedToLaterCall() throws {
        initialize(cacheEnabled: true)
        impl.rendersPlacements = false
        let bodies = try recordOffersRequests()
        let viewName = "checkout"
        let cacheKey = ["region": "US"]
        let cacheDuration = TimeInterval(300)
        let config = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: cacheDuration, cacheAttributes: cacheKey))
            .build()

        executeAndWait(viewName: viewName, attributes: ["email": "a@b.com"], config: config)
        waitForCachedResponse(viewName: viewName, cacheKey: cacheKey, cacheDuration: cacheDuration)

        executeAndWait(viewName: viewName, attributes: ["email": "a@b.com", "paymentType": "card"], config: config)
        let purchaseGeneration = try XCTUnwrap(impl.capturedPayload?.cacheProperties?.generation)
        waitForCachedResponse(viewName: viewName,
                              cacheKey: ["region": "US", "paymentType": "card"],
                              cacheDuration: cacheDuration)

        executeAndWait(viewName: viewName, attributes: ["email": "a@b.com"], config: config)

        XCTAssertEqual(bodies().count, 3, "a call without purchase attributes must not hit the purchase's entry")
        XCTAssertNil(bodies().last?["paymentType"])
        XCTAssertNotEqual(impl.capturedPayload?.cacheProperties?.generation, purchaseGeneration)
    }

    /// A purchase value written into the fixed key must not make a call that does not send it share a
    /// key with a call that does, in either order.
    func test_execute_configuredPurchaseValue_callWithoutItThenWithIt_sendsIt() throws {
        initialize(cacheEnabled: true)
        impl.rendersPlacements = false
        let bodies = try recordOffersRequests()
        let viewName = "checkout"
        let cacheDuration = TimeInterval(300)
        let config = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: cacheDuration,
                                                cacheAttributes: ["region": "US", "paymentType": "card"]))
            .build()

        executeAndWait(viewName: viewName, attributes: ["email": "a@b.com"], config: config)
        waitForCachedResponse(viewName: viewName, cacheKey: ["region": "US"], cacheDuration: cacheDuration)

        executeAndWait(viewName: viewName, attributes: ["email": "a@b.com", "paymentType": "card"], config: config)

        XCTAssertEqual(bodies().count, 2)
        XCTAssertEqual(bodies().last?["paymentType"], "card")
    }

    func test_execute_configuredPurchaseValue_callWithItThenWithout_isNotServedThePurchase() throws {
        initialize(cacheEnabled: true)
        impl.rendersPlacements = false
        let bodies = try recordOffersRequests()
        let viewName = "checkout"
        let cacheDuration = TimeInterval(300)
        let config = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: cacheDuration,
                                                cacheAttributes: ["region": "US", "paymentType": "card"]))
            .build()

        executeAndWait(viewName: viewName, attributes: ["email": "a@b.com", "paymentType": "card"], config: config)
        let purchaseGeneration = try XCTUnwrap(impl.capturedPayload?.cacheProperties?.generation)
        waitForCachedResponse(viewName: viewName,
                              cacheKey: ["region": "US", "paymentType": "card"],
                              cacheDuration: cacheDuration)

        executeAndWait(viewName: viewName, attributes: ["email": "a@b.com"], config: config)

        XCTAssertEqual(bodies().count, 2)
        XCTAssertNotEqual(impl.capturedPayload?.cacheProperties?.generation, purchaseGeneration)
    }

    /// Routes this test's placement events through `impl` and records the events requests.
    private func captureEvents() -> MockTxnEventsHTTPClient {
        let eventsClient = MockTxnEventsHTTPClient()
        impl.makeTxnEventServiceOverride = { tagId in
            TxnEventService(environment: .Prod,
                            accountId: tagId,
                            sdkVersion: "5.2.2",
                            sessionManager: TxnSessionManager(),
                            httpClient: eventsClient,
                            baseBackoff: 0,
                            sleep: { _ in })
        }
        let originalImplementation = Rokt.shared.roktImplementation
        Rokt.shared.roktImplementation = impl
        addTeardownBlock { Rokt.shared.roktImplementation = originalImplementation }
        return eventsClient
    }

    private func storedSentEventHashes(_ cached: LayoutPageCacheProperties) -> Set<String> {
        ExperienceCacheManager.getCachedExperiencesViewState(
            viewName: cached.viewName, attributes: cached.experienceCacheAttributes, generation: cached.generation
        )?.sentEventHashes ?? []
    }

    /// A cached placement still on screen keeps its sent-event hashes after a later uncached execute:
    /// what it stored survives, and an event it already sent is not sent again.
    func test_execute_uncachedExecuteAfterCachedPlacement_keepsItsSentEventHashes() throws {
        initialize(cacheEnabled: true)
        impl.rendersPlacements = false
        _ = try recordOffersRequests()
        let eventsClient = captureEvents()
        let processor = PlatformEventProcessor()
        let config = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: 300))
            .build()
        let first = eventsPayload([.mock(eventType: .SignalImpression, parentGuid: "first")])

        executeAndWait(viewName: "checkout", attributes: ["email": "a@b.com"], config: config)
        let cached = try XCTUnwrap(impl.capturedPayload?.cacheProperties)
        processor.process(first, executeId: "cached", cacheProperties: cached)
        waitUntil({ self.storedSentEventHashes(cached).count == 1 }, timeout: 10)

        executeAndWait(viewName: "other", attributes: ["email": "c@d.com"], config: nil)
        XCTAssertNil(impl.capturedPayload?.cacheProperties)

        processor.process(eventsPayload([.mock(eventType: .SignalImpression, parentGuid: "second")]),
                          executeId: "cached", cacheProperties: cached)
        waitUntil({ self.storedSentEventHashes(cached).count == 2 }, timeout: 10)
        XCTAssertEqual(storedSentEventHashes(cached).count, 2, "the earlier hash must survive the uncached execute")

        waitUntil({ eventsClient.callCount == 2 }, timeout: 10)
        processor.process(first, executeId: "cached", cacheProperties: cached)
        let settled = expectation(description: "settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { settled.fulfill() }
        wait(for: [settled], timeout: 3)
        XCTAssertEqual(eventsClient.callCount, 2, "an event the cached placement already sent must not go out again")
    }

    /// Two placements rendered from one cached response share one set, so an event from the older one
    /// never persists a snapshot missing the newer one's events.
    func test_execute_twoRendersOfOneCachedResponse_persistEveryEvent() throws {
        initialize(cacheEnabled: true)
        impl.rendersPlacements = false
        let bodies = try recordOffersRequests()
        _ = captureEvents()
        let processor = PlatformEventProcessor()
        let attributes = ["email": "a@b.com"]
        let cacheDuration = TimeInterval(300)
        let config = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: cacheDuration))
            .build()

        executeAndWait(viewName: "checkout", attributes: attributes, config: config)
        let olderRender = try XCTUnwrap(impl.capturedPayload?.cacheProperties)
        waitForCachedResponse(viewName: "checkout", cacheKey: attributes, cacheDuration: cacheDuration)
        executeAndWait(viewName: "checkout", attributes: attributes, config: config)
        let newerRender = try XCTUnwrap(impl.capturedPayload?.cacheProperties)
        XCTAssertEqual(bodies().count, 1)
        XCTAssertEqual(newerRender.generation, olderRender.generation)

        processor.process(eventsPayload([.mock(eventType: .SignalImpression, parentGuid: "newer")]),
                          executeId: "newer", cacheProperties: newerRender)
        waitUntil({ self.storedSentEventHashes(newerRender).count == 1 }, timeout: 10)
        processor.process(eventsPayload([.mock(eventType: .SignalImpression, parentGuid: "older")]),
                          executeId: "older", cacheProperties: olderRender)
        waitUntil({ self.storedSentEventHashes(olderRender).count == 2 }, timeout: 10)

        XCTAssertEqual(storedSentEventHashes(olderRender).count, 2)
    }

    private func eventsPayload(_ events: [RoktEventRequest]) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(RoktSessionEventsBody(events: events)),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return [:]
        }
        return dict
    }

    /// When the cache key is the call's own attributes, a hit already means the same payment type and
    /// order reference, so a repeat of the same confirmation call is still served from the cache.
    func test_execute_defaultCacheKey_samePurchaseAttributes_stillReadsCache() throws {
        initialize(cacheEnabled: true)
        impl.rendersPlacements = false
        let bodies = try recordOffersRequests()
        let viewName = "checkout"
        let attributes = ["email": "a@b.com", "paymentType": "card", "confirmationref": "1"]
        let cacheDuration = TimeInterval(300)
        let config = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: cacheDuration))
            .build()

        executeAndWait(viewName: viewName, attributes: attributes, config: config)
        waitForCachedResponse(viewName: viewName, cacheKey: attributes, cacheDuration: cacheDuration)

        executeAndWait(viewName: viewName, attributes: attributes, config: config)

        XCTAssertEqual(bodies().count, 1)
        XCTAssertNotNil(impl.capturedPayload?.cacheProperties)
    }

    /// An empty cacheAttributes map counts as unset: the key falls back to the call's attributes,
    /// so calls with different attributes do not share one cached response.
    func test_execute_emptyCacheAttributes_keysOnCallAttributes() throws {
        initialize(cacheEnabled: true)
        impl.rendersPlacements = false
        let bodies = try recordOffersRequests()
        let viewName = "checkout"
        let firstAttributes = ["email": "a@b.com"]
        let cacheDuration = TimeInterval(300)
        let config = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: cacheDuration, cacheAttributes: [:]))
            .build()

        executeAndWait(viewName: viewName, attributes: firstAttributes, config: config)
        waitForCachedResponse(viewName: viewName, cacheKey: firstAttributes, cacheDuration: cacheDuration)

        executeAndWait(viewName: viewName, attributes: ["email": "c@d.com"], config: config)

        XCTAssertEqual(bodies().count, 2, "different call attributes must not hit one shared cache entry")
        XCTAssertEqual(bodies().last?["email"], "c@d.com")
    }

    /// A call without a config must not inherit the cache config of the call before it.
    func test_execute_nilConfigAfterCachedCall_doesNotReadCache() throws {
        initialize(cacheEnabled: true)
        impl.rendersPlacements = false
        let bodies = try recordOffersRequests()
        let viewName = "checkout"
        let attributes = ["email": "a@b.com"]
        let cacheDuration = TimeInterval(300)
        let config = RoktConfig.Builder()
            .colorMode(.dark)
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: cacheDuration))
            .build()

        executeAndWait(viewName: viewName, attributes: attributes, config: config)
        waitForCachedResponse(viewName: viewName, cacheKey: attributes, cacheDuration: cacheDuration)

        executeAndWait(viewName: viewName, attributes: attributes, config: nil)

        XCTAssertEqual(bodies().count, 2, "a call with no config must not be served from the cache")
        XCTAssertNil(impl.capturedPayload?.cacheProperties)
        XCTAssertFalse(impl.roktConfig.cacheConfig.isCacheEnabled())
        XCTAssertEqual(impl.roktConfig.colorMode, .dark, "the color mode still carries over")
    }

    /// On a cache miss the request carries the call's own attributes, not the cache key.
    func test_execute_cacheMiss_requestBodyEqualsCallAttributes() throws {
        initialize(cacheEnabled: true)
        impl.rendersPlacements = false
        let bodies = try recordOffersRequests()
        let attributes = ["email": "a@b.com", "firstname": "Sam", "paymenttype": "card"]
        let config = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: 300, cacheAttributes: ["region": "US"]))
            .build()

        executeAndWait(viewName: "checkout", attributes: attributes, config: config)

        XCTAssertEqual(bodies(), [attributes])
    }

    private static let renderPluginId = "render-plugin"
    private static let dismissedState = RoktPluginViewState(pluginId: renderPluginId,
                                                            offerIndex: 3,
                                                            isPluginDismissed: true)

    private struct CachedPlacementFixture {
        let viewName: String
        let attributes: [String: String]
        let cacheDuration: TimeInterval
        let config: RoktConfig
        let generation: String
        let offersRequests: () -> Int
    }

    /// Fetches and caches an experience, then records the customer dismissing its placement.
    private func executeAndDismissCachedPlacement() throws -> CachedPlacementFixture {
        initialize(cacheEnabled: true)
        impl.rendersPlacements = false
        let data = try renderFixture()
        var offersRequests = 0
        let makeOffersService = offersOverride(data: data, status: 200)
        impl.makeOffersServiceOverride = { tagId in
            offersRequests += 1
            return makeOffersService(tagId)
        }

        let viewName = "checkout"
        let attributes = ["email": "cache@rokt.com"]
        let cacheDuration = TimeInterval(30)
        let config = RoktConfig.Builder()
            .cacheConfig(RoktConfig.CacheConfig(cacheDuration: cacheDuration))
            .build()

        impl.execute(viewName: viewName, attributes: attributes, config: config)
        waitUntil({ self.impl.capturedPayload != nil }, timeout: 10)
        let cacheProperties = try XCTUnwrap(impl.capturedPayload?.cacheProperties)
        let cacheAttributes = cacheProperties.experienceCacheAttributes

        // The response and view state writes are asynchronous, and a busy host can delay them; wait for
        // both to reach disk.
        waitUntil({
            ExperienceCacheManager.getCachedExperienceResponse(
                viewName: viewName, attributes: cacheAttributes, cacheDuration: cacheDuration
            ) != nil
        }, timeout: 60)
        cacheProperties.onPluginViewStateChange?(Self.dismissedState)
        let stateFileName = ExperienceCacheUtils.getPluginViewStateFileName(
            pluginId: Self.renderPluginId, viewName: viewName, attributes: cacheAttributes,
            generation: cacheProperties.generation
        )
        let stateFileUrl = try XCTUnwrap(ExperienceCacheManager.getFileUrl(name: stateFileName))
        waitUntil({
            guard let data = try? Data(contentsOf: stateFileUrl) else { return false }
            return ExperienceCacheUtils.getValidPluginViewState(pluginId: Self.renderPluginId, data: data)
                == Self.dismissedState
        }, timeout: 10)

        return CachedPlacementFixture(viewName: viewName,
                                      attributes: attributes,
                                      cacheDuration: cacheDuration,
                                      config: config,
                                      generation: cacheProperties.generation,
                                      offersRequests: { offersRequests })
    }

    private enum DelayedInitOutcome {
        case success(data: Data)
        case status(Int)
    }

    private struct PendingInitCompletion {
        let queue: DispatchQueue
        let handler: (RoktHTTPRequestResult) -> Void
        let url: URL
    }

    private final class DelayedInitHTTPClient: HTTPClientAdapter {
        private var pendingCompletions: [PendingInitCompletion] = []
        private let lock = NSLock()

        var requestCount: Int {
            lock.withLock { pendingCompletions.count }
        }

        func completeNext(with outcome: DelayedInitOutcome) {
            let next: PendingInitCompletion? = lock.withLock {
                guard !pendingCompletions.isEmpty else { return nil }
                return pendingCompletions.removeFirst()
            }
            guard let completion = next else { return }
            let result: RoktHTTPRequestResult
            switch outcome {
            case .success(let data):
                result = RoktHTTPRequestResult(
                    httpURLResponse: HTTPURLResponse(url: completion.url, statusCode: 200, httpVersion: nil, headerFields: nil),
                    responseData: data,
                    responseError: nil,
                    jsonSerialisedResponseData: .success(NSNull())
                )
            case .status(let code):
                result = RoktHTTPRequestResult(
                    httpURLResponse: HTTPURLResponse(url: completion.url, statusCode: code, httpVersion: nil, headerFields: nil),
                    responseData: nil,
                    responseError: nil,
                    jsonSerialisedResponseData: .success(NSNull())
                )
            }
            completion.queue.async { completion.handler(result) }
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
            let url = URL(string: urlAddress) ?? URL(string: Environment.Prod.gatewayBaseURL)!
            if let completionHandler {
                lock.withLock {
                    pendingCompletions.append(
                        PendingInitCompletion(queue: completionQueue, handler: completionHandler, url: url)
                    )
                }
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

    private static let initSuccessBody = Data(
        """
        {
          "session_id": "sess-1",
          "session_token": { "token": "jwt", "expires_at": 32503680000000 },
          "feature_flags": { "rokt-tracking-status": true },
          "fonts": []
        }
        """.utf8
    )

    private func renderableFixture() throws -> Data {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "offers_render_shoppable", withExtension: "json"),
            "offers_render_shoppable.json missing from the test bundle"
        )
        return try Data(contentsOf: url)
    }

    private func makeEmbeddedPlacement() -> [String: RoktEmbeddedView] {
        let embeddedView = RoktEmbeddedView()
        window.rootViewController?.view.addSubview(embeddedView)
        return ["#rokt": embeddedView]
    }

    private func waitForMainQueueSettled() {
        let settled = expectation(description: "main queue settled")
        DispatchQueue.main.async { settled.fulfill() }
        wait(for: [settled], timeout: 5)
    }

    func test_execute_beforeInitCompletes_waitsAndSendsOneOffersRequestOnSuccess() throws {
        let initClient = DelayedInitHTTPClient()
        impl.rendersPlacements = true
        impl.makeTxnInitServiceOverride = { tagId, _ in
            TxnInitService(
                environment: .Prod,
                accountId: tagId,
                sdkVersion: "5.2.2",
                layoutSchemaVersion: "1.0",
                httpClient: initClient
            )
        }
        var offersRequestCount = 0
        let makeOffers = offersOverride(data: try renderableFixture(), status: 200, onRequest: { _ in
            offersRequestCount += 1
        })
        impl.makeOffersServiceOverride = makeOffers

        var failures = 0
        impl.initWith(roktTagId: "tag-cold-start", mParticleKitDetails: nil)
        waitUntil({ initClient.requestCount == 1 }, timeout: 5)

        impl.execute(
            viewName: "checkout",
            attributes: ["email": "a@b.com"],
            placements: makeEmbeddedPlacement(),
            config: nil
        ) { event in
            if event is RoktEvent.PlacementFailure { failures += 1 }
        }
        XCTAssertEqual(offersRequestCount, 0)
        XCTAssertEqual(failures, 0)

        initClient.completeNext(with: .success(data: Self.initSuccessBody))
        waitUntil({ self.impl.capturedPage != nil }, timeout: 10)
        waitForMainQueueSettled()
        XCTAssertEqual(offersRequestCount, 1)
        XCTAssertEqual(failures, 0)
    }

    func test_execute_beforeInitCompletes_emitsOnePlacementFailureOnFirstInitFailure() {
        let initClient = DelayedInitHTTPClient()
        impl.initRetryScheduler = { _, _ in }
        impl.makeTxnInitServiceOverride = { tagId, _ in
            TxnInitService(
                environment: .Prod,
                accountId: tagId,
                sdkVersion: "5.2.2",
                layoutSchemaVersion: "1.0",
                httpClient: initClient
            )
        }
        var failures = 0
        let failed = expectation(description: "one failure on retryable first init failure")
        failed.assertForOverFulfill = true

        impl.initWith(roktTagId: "tag-cold-fail", mParticleKitDetails: nil)
        waitUntil({ initClient.requestCount == 1 }, timeout: 5)

        impl.execute(viewName: "checkout", attributes: [:], config: nil) { event in
            if event is RoktEvent.PlacementFailure {
                failures += 1
                failed.fulfill()
            }
        }
        initClient.completeNext(with: .status(503))

        wait(for: [failed], timeout: 5)
        XCTAssertEqual(failures, 1)
    }

    func test_execute_beforeInitCompletes_timesOutWithPlacementFailure() {
        let initClient = DelayedInitHTTPClient()
        impl.initWaitTimeoutSeconds = 0.2
        impl.makeTxnInitServiceOverride = { tagId, _ in
            TxnInitService(
                environment: .Prod,
                accountId: tagId,
                sdkVersion: "5.2.2",
                layoutSchemaVersion: "1.0",
                httpClient: initClient
            )
        }
        var offersRequestCount = 0
        impl.makeOffersServiceOverride = offersOverride(data: nil, status: 200, onRequest: { _ in
            offersRequestCount += 1
        })
        let failed = expectation(description: "placement failure on init wait timeout")

        impl.initWith(roktTagId: "tag-cold-timeout", mParticleKitDetails: nil)
        waitUntil({ initClient.requestCount == 1 }, timeout: 5)

        impl.execute(viewName: "checkout", attributes: [:], config: nil) { event in
            if event is RoktEvent.PlacementFailure { failed.fulfill() }
        }
        wait(for: [failed], timeout: 5)

        initClient.completeNext(with: .success(data: Self.initSuccessBody))
        waitUntil({ self.impl.isInitialized }, timeout: 5)
        XCTAssertEqual(offersRequestCount, 0)
    }

    func test_execute_beforeInitCompletes_cancelledByClearSession() {
        let initClient = DelayedInitHTTPClient()
        impl.rendersPlacements = false
        impl.makeTxnInitServiceOverride = { tagId, _ in
            TxnInitService(
                environment: .Prod,
                accountId: tagId,
                sdkVersion: "5.2.2",
                layoutSchemaVersion: "1.0",
                httpClient: initClient
            )
        }
        var offersRequestCount = 0
        impl.makeOffersServiceOverride = offersOverride(data: nil, status: 200, onRequest: { _ in
            offersRequestCount += 1
        })
        var failures = 0

        impl.initWith(roktTagId: "tag-cold-clear", mParticleKitDetails: nil)
        waitUntil({ initClient.requestCount == 1 }, timeout: 5)

        impl.execute(viewName: "checkout", attributes: [:], config: nil) { event in
            if event is RoktEvent.PlacementFailure { failures += 1 }
        }
        impl.clearSession()
        initClient.completeNext(with: .success(data: Self.initSuccessBody))
        waitUntil({ self.impl.isInitialized }, timeout: 5)

        XCTAssertEqual(offersRequestCount, 0)
        XCTAssertEqual(failures, 0)
    }

    func test_execute_withoutInitCall_failsImmediatelyWithPlacementFailure() {
        let failed = expectation(description: "immediate placement failure without init")
        impl.execute(viewName: "checkout", attributes: [:], config: nil) { event in
            if event is RoktEvent.PlacementFailure { failed.fulfill() }
        }
        wait(for: [failed], timeout: 1)
    }

    func test_execute_twoCallsBeforeInitCompletes_firstRunsAndSecondFailsBusy() throws {
        let initClient = DelayedInitHTTPClient()
        impl.rendersPlacements = true
        impl.makeTxnInitServiceOverride = { tagId, _ in
            TxnInitService(
                environment: .Prod,
                accountId: tagId,
                sdkVersion: "5.2.2",
                layoutSchemaVersion: "1.0",
                httpClient: initClient
            )
        }
        var offersRequestCount = 0
        impl.makeOffersServiceOverride = offersOverride(data: try renderableFixture(), status: 200, onRequest: { _ in
            offersRequestCount += 1
        })
        var firstFailures = 0
        let secondFailed = expectation(description: "second queued execute fails while first is executing")

        impl.initWith(roktTagId: "tag-cold-two", mParticleKitDetails: nil)
        waitUntil({ initClient.requestCount == 1 }, timeout: 5)

        impl.execute(
            viewName: "first",
            attributes: [:],
            placements: makeEmbeddedPlacement(),
            config: nil
        ) { event in
            if event is RoktEvent.PlacementFailure { firstFailures += 1 }
        }
        impl.execute(viewName: "second", attributes: [:], config: nil) { event in
            if event is RoktEvent.PlacementFailure { secondFailed.fulfill() }
        }

        initClient.completeNext(with: .success(data: Self.initSuccessBody))
        waitUntil({ self.impl.capturedPage != nil }, timeout: 10)
        waitForMainQueueSettled()
        wait(for: [secondFailed], timeout: 5)
        XCTAssertEqual(firstFailures, 0)
        XCTAssertEqual(offersRequestCount, 1)
    }

    func test_initWaitDefaultTimeout_isThreeSeconds() {
        XCTAssertEqual(impl.initWaitTimeoutSeconds, 3)
    }

    func test_execute_beforeInitCompletes_pageChanged_dropsWithPlacementFailure() {
        let initClient = DelayedInitHTTPClient()
        let vcA = UIViewController()
        let vcB = UIViewController()
        var currentVC: UIViewController? = vcA
        impl.currentTopViewControllerProvider = { currentVC }
        impl.rendersPlacements = false
        impl.makeTxnInitServiceOverride = { tagId, _ in
            TxnInitService(
                environment: .Prod,
                accountId: tagId,
                sdkVersion: "5.2.2",
                layoutSchemaVersion: "1.0",
                httpClient: initClient
            )
        }
        var offersRequestCount = 0
        impl.makeOffersServiceOverride = offersOverride(data: nil, status: 200, onRequest: { _ in
            offersRequestCount += 1
        })
        let failed = expectation(description: "placement failure when page changed during init wait")

        impl.initWith(roktTagId: "tag-cold-page-changed", mParticleKitDetails: nil)
        waitUntil({ initClient.requestCount == 1 }, timeout: 5)

        impl.execute(viewName: "checkout", attributes: [:], config: nil) { event in
            if event is RoktEvent.PlacementFailure { failed.fulfill() }
        }
        currentVC = vcB
        initClient.completeNext(with: .success(data: Self.initSuccessBody))
        wait(for: [failed], timeout: 5)
        waitUntil({ self.impl.isInitialized }, timeout: 5)
        XCTAssertEqual(offersRequestCount, 0)
    }

    func test_execute_beforeInitCompletes_unknownPage_keepsAndExecutesOnInitSuccess() throws {
        let initClient = DelayedInitHTTPClient()
        impl.currentTopViewControllerProvider = { nil }
        impl.rendersPlacements = true
        impl.makeTxnInitServiceOverride = { tagId, _ in
            TxnInitService(
                environment: .Prod,
                accountId: tagId,
                sdkVersion: "5.2.2",
                layoutSchemaVersion: "1.0",
                httpClient: initClient
            )
        }
        var offersRequestCount = 0
        impl.makeOffersServiceOverride = offersOverride(data: try renderableFixture(), status: 200, onRequest: { _ in
            offersRequestCount += 1
        })
        var failures = 0

        impl.initWith(roktTagId: "tag-cold-unknown-page", mParticleKitDetails: nil)
        waitUntil({ initClient.requestCount == 1 }, timeout: 5)

        impl.execute(
            viewName: "checkout",
            attributes: [:],
            placements: makeEmbeddedPlacement(),
            config: nil
        ) { event in
            if event is RoktEvent.PlacementFailure { failures += 1 }
        }
        initClient.completeNext(with: .success(data: Self.initSuccessBody))
        waitUntil({ self.impl.capturedPage != nil }, timeout: 10)
        waitForMainQueueSettled()
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(offersRequestCount, 1)
    }

    func test_execute_beforeInitCompletes_queueTimeElapsedPastThreeSeconds_timesOutImmediately() {
        let initClient = DelayedInitHTTPClient()
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_010)
        impl.currentDateProvider = { fixedNow }
        impl.rendersPlacements = false
        impl.makeTxnInitServiceOverride = { tagId, _ in
            TxnInitService(
                environment: .Prod,
                accountId: tagId,
                sdkVersion: "5.2.2",
                layoutSchemaVersion: "1.0",
                httpClient: initClient
            )
        }
        var offersRequestCount = 0
        impl.makeOffersServiceOverride = offersOverride(data: nil, status: 200, onRequest: { _ in
            offersRequestCount += 1
        })
        let failed = expectation(description: "immediate timeout when queue wait already reached 3 s")
        let queuedOptions = RoktPlacementOptions(timestamp: 1_700_000_006_500)

        impl.initWith(roktTagId: "tag-cold-queue-expired", mParticleKitDetails: nil)
        waitUntil({ initClient.requestCount == 1 }, timeout: 5)

        impl.execute(
            viewName: "checkout",
            attributes: [:],
            config: nil,
            placementOptions: queuedOptions
        ) { event in
            if event is RoktEvent.PlacementFailure { failed.fulfill() }
        }
        wait(for: [failed], timeout: 1)
        initClient.completeNext(with: .success(data: Self.initSuccessBody))
        waitUntil({ self.impl.isInitialized }, timeout: 5)
        XCTAssertEqual(offersRequestCount, 0)
    }

    func test_execute_beforeInitCompletes_partialQueueTime_usesRemainingBudget() {
        let initClient = DelayedInitHTTPClient()
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_010)
        impl.currentDateProvider = { fixedNow }
        impl.rendersPlacements = false
        impl.makeTxnInitServiceOverride = { tagId, _ in
            TxnInitService(
                environment: .Prod,
                accountId: tagId,
                sdkVersion: "5.2.2",
                layoutSchemaVersion: "1.0",
                httpClient: initClient
            )
        }
        let failed = expectation(description: "timeout fires after remaining 0.15 s budget")
        let queuedOptions = RoktPlacementOptions(timestamp: 1_700_000_007_150)

        impl.initWith(roktTagId: "tag-cold-queue-partial", mParticleKitDetails: nil)
        waitUntil({ initClient.requestCount == 1 }, timeout: 5)

        impl.execute(
            viewName: "checkout",
            attributes: [:],
            config: nil,
            placementOptions: queuedOptions
        ) { event in
            if event is RoktEvent.PlacementFailure { failed.fulfill() }
        }
        wait(for: [failed], timeout: 1.5)
    }
}
