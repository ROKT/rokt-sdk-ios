import Foundation
import UIKit
import XCTest
import Quick
import Nimble
import Mocker
@testable import Rokt_Widget
@testable import RoktUXHelper

let kValidInitWithCacheFilename = "validInitWithCache"

var mockImplementation: MockRoktInternalImplementation!

class MockRoktInternalImplementation: RoktInternalImplementation {
    var executingLayoutPage: LayoutPageExecutePayload? {
        didSet {
            if executingLayoutPage == nil { executingPageString = nil }
        }
    }
    // Raw experience JSON for the in-flight execute; cleared whenever executingLayoutPage is.
    var executingPageString: String?
    var executingPluginIds: [String]? {
        executingLayoutPage?.pageModel.layoutPlugins?.compactMap { $0.pluginId }
    }
    override func processLayoutPageExecutePayload(_ page: String,
                                                  selectionId: String,
                                                  viewName: String? = nil,
                                                  attributes: [String: String],
                                                  cacheGeneration: String? = nil,
                                                  config: RoktConfig? = nil,
                                                  privacyControl: RoktPrivacyControl? = nil) -> LayoutPageExecutePayload? {
        executingPageString = page
        executingLayoutPage = super.processLayoutPageExecutePayload(
            page,
            selectionId: selectionId,
            viewName: viewName,
            attributes: attributes,
            cacheGeneration: cacheGeneration,
            config: config,
            privacyControl: privacyControl
        )
        return executingLayoutPage
    }
}

class RoktExperienceCacheExecuteTests: QuickSpec {
    private let testCacheDirectoryName = "test_RoktExperienceCache"
    private let mockedViewName = "test-view-name"
    private let mockedNonMatchingViewName = "test-different-view-name"
    private let mockedAttributes = ["email": "test1593754986316@rokt.com",
                                    "confirmation": "123456"]
    private let mockedReorderedAttributes = ["confirmation": "123456",
                                             "email": "test1593754986316@rokt.com"]
    private let mockedNonMatchingAttributes = ["email": "test1593754986316@rokt.com",
                                               "confirmation": "123457"]
    private let mockedExperienceResponse = ["response": "experienceResponse"]

    func executeRokt(viewName: String? = nil,
                     attributes: [String: String] = [:],
                     config: RoktConfig? = nil) {
        mockImplementation.mapEvents(isGlobal: true, onEvent: { event in
            if event is RoktEvent.InitComplete {
                mockImplementation.execute(
                    viewName: viewName,
                    attributes: attributes,
                    placements: nil,
                    config: config,
                    onRoktEvent: nil
                )
            }
        })

        mockImplementation.initWith(
            roktTagId: "test_tag_id",
            mParticleKitDetails: nil,
        )
    }

    /// Waits for an `onPluginViewStateChange` update to reach the plugin view state cache file and,
    /// with `responseCacheDuration`, for the response it belongs to as well: view state is only
    /// restored on a cache hit, and the response is written asynchronously.
    ///
    /// The SDK writes both as async work while the next execute reads synchronously, so waiting a
    /// fixed interval instead lets a loaded machine read first — and a read that already returned
    /// stale data is a hard failure, not something a wider budget can rescue.
    func waitForCachedPluginViewState(_ expected: RoktPluginViewState,
                                      cacheProperties: LayoutPageCacheProperties?,
                                      responseCacheDuration: TimeInterval? = nil,
                                      file: StaticString = #filePath,
                                      line: UInt = #line) {
        guard let cacheProperties else {
            return XCTFail("cacheProperties should not be nil", file: file, line: line)
        }

        // Not `kPipelineWaitTimeout`: this awaits local file writes, not a whole pipeline.
        expect(file: "\(file)", line: line) { () -> Bool in
            guard self.cachedPluginViewState(pluginId: expected.pluginId, cacheProperties: cacheProperties) == expected
            else { return false }
            guard let responseCacheDuration else { return true }
            return ExperienceCacheManager.getCachedExperienceResponse(
                viewName: cacheProperties.viewName,
                attributes: cacheProperties.experienceCacheAttributes,
                cacheDuration: responseCacheDuration
            )?.generation == cacheProperties.generation
        }
        .toEventually(beTrue(), timeout: .seconds(10), description: "cached plugin view state")
    }

    /// Reads the cached plugin view state file directly while polling for the asynchronous write.
    func cachedPluginViewState(pluginId: String, cacheProperties: LayoutPageCacheProperties) -> RoktPluginViewState? {
        let fileName = ExperienceCacheUtils.getPluginViewStateFileName(
            pluginId: pluginId,
            viewName: cacheProperties.viewName,
            attributes: cacheProperties.experienceCacheAttributes,
            generation: cacheProperties.generation
        )
        guard let fileUrl = ExperienceCacheManager.getFileUrl(name: fileName),
              let data = try? Data(contentsOf: fileUrl, options: []) else { return nil }
        return ExperienceCacheUtils.getValidPluginViewState(pluginId: pluginId, data: data)
    }

    override func spec() {
        describe("Rokt modal controller") {

            var testVC: UIViewController!

            beforeEach {
                testVC = nil
                UIApplication.shared.keyWindow!.rootViewController = nil
                mockImplementation = MockRoktInternalImplementation()
            }

            context("Test execute with cache enabled") {

                beforeEach {
                    self.prepareExperienceCacheTestFiles(self.testCacheDirectoryName)

                    // Stub response for init call
                    self.stubInit(kValidInitWithCacheFilename)

                    // Stub response for execute call
                    self.stubExecute(kValidLayoutEmbeddedFilename, isLayout: true)

                    mockImplementation.executingLayoutPage = nil

                    testVC = UIViewController()

                    UIApplication.shared.keyWindow!.rootViewController = testVC
                    _ = testVC.view
                }

                it("uses execute response when no cache config") {
                    let stubCachedResponseAsString = self.expectedOffersPage(forV1Fixture: kValidLayoutEmbeddedFilename)
                    let stubNewResponseAsString = self.expectedOffersPage(forV1Fixture: kValidLayoutEmbedded4Filename)

                    // Initial execute with original response
                    self.executeRokt()
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubCachedResponseAsString), timeout: kPipelineWaitTimeout
                    )

                    // Stub execute to return new response
                    self.stubExecute(kValidLayoutEmbedded4Filename, isLayout: true)

                    // Reset executingLayoutPage before second execute
                    mockImplementation.executingLayoutPage = nil

                    // Second execute with new response
                    self.executeRokt()

                    // Check uses new response
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubNewResponseAsString), timeout: .seconds(60)
                    )
                }

                it("uses valid cache based off cache attributes") {
                    // Set cache config with cache attributes
                    let config = RoktConfig.Builder()
                        .cacheConfig(RoktConfig.CacheConfig(
                            cacheAttributes: self.mockedAttributes
                        ))
                        .build()
                    let stubCachedResponseAsString = self.expectedOffersPage(forV1Fixture: kValidLayoutEmbeddedFilename)

                    // Initial execute with original response
                    self.executeRokt(config: config)
                    expect(mockImplementation.executingPageString)
                        .toEventually(equal(stubCachedResponseAsString), timeout: kPipelineWaitTimeout)

                    // Stub execute to return new response
                    self.stubExecute(kValidLayoutEmbedded4Filename, isLayout: true)

                    // Second execute with same config, returning new response
                    self.executeRokt(config: config)

                    // Check uses original (cached) response
                    expect(mockImplementation.executingPageString)
                        .toEventually(equal(stubCachedResponseAsString), timeout: kPipelineWaitTimeout)
                }

                it("does not use cache on non-matching cache attributes") {
                    // Set cache config with cache attributes
                    let config = RoktConfig.Builder()
                        .cacheConfig(RoktConfig.CacheConfig(
                            cacheAttributes: self.mockedAttributes
                        ))
                        .build()
                    let stubCachedResponseAsString = self.expectedOffersPage(forV1Fixture: kValidLayoutEmbeddedFilename)

                    // Initial execute with original response
                    self.executeRokt(config: config)
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubCachedResponseAsString),
                        timeout: kPipelineWaitTimeout
                    )

                    // Stub execute to return new response
                    self.stubExecute(kValidLayoutEmbedded4Filename, isLayout: true)

                    // Second execute with different cache attributes, returning new response
                    let newConfig = RoktConfig.Builder()
                        .cacheConfig(RoktConfig.CacheConfig(
                            cacheAttributes: self.mockedNonMatchingAttributes
                        ))
                        .build()
                    self.executeRokt(config: newConfig)

                    // Check uses new response
                    let stubNewResponseAsString = self.expectedOffersPage(forV1Fixture: kValidLayoutEmbedded4Filename)
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubNewResponseAsString),
                        timeout: kPipelineWaitTimeout
                    )
                }

                it("uses valid cache based off execute attributes") {
                    // Set cache config
                    let config = RoktConfig.Builder()
                        .cacheConfig(RoktConfig.CacheConfig())
                        .build()
                    let stubCachedResponseAsString = self.expectedOffersPage(forV1Fixture: kValidLayoutEmbeddedFilename)

                    // Initial execute with execute attributes, returning original response
                    self.executeRokt(attributes: self.mockedAttributes, config: config)
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubCachedResponseAsString),
                        timeout: kPipelineWaitTimeout
                    )

                    // Stub execute to return new response
                    self.stubExecute(kValidLayoutEmbedded4Filename, isLayout: true)

                    // Second execute with same execute attributes, returning new response
                    self.executeRokt(attributes: self.mockedAttributes, config: config)

                    // Check uses original response
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubCachedResponseAsString),
                        timeout: kPipelineWaitTimeout
                    )
                }

                it("does not use cache on non-matching execute attributes") {
                    // Set cache config
                    let config = RoktConfig.Builder()
                        .cacheConfig(RoktConfig.CacheConfig())
                        .build()
                    let stubCachedResponseAsString = self.expectedOffersPage(forV1Fixture: kValidLayoutEmbeddedFilename)

                    // Initial execute with execute attributes, returning original response
                    self.executeRokt(attributes: self.mockedAttributes, config: config)
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubCachedResponseAsString),
                        timeout: kPipelineWaitTimeout
                    )

                    // Stub execute to return new response
                    self.stubExecute(kValidLayoutEmbedded4Filename, isLayout: true)

                    // Second execute with different execute attributes, returning new response
                    self.executeRokt(attributes: self.mockedNonMatchingAttributes, config: config)

                    // Check uses new response
                    let stubNewResponseAsString = self.expectedOffersPage(forV1Fixture: kValidLayoutEmbedded4Filename)
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubNewResponseAsString),
                        timeout: kPipelineWaitTimeout
                    )
                }

                it("uses valid cache based off re-ordered attributes") {
                    // Set cache config
                    let config = RoktConfig.Builder()
                        .cacheConfig(RoktConfig.CacheConfig())
                        .build()
                    let stubCachedResponseAsString = self.expectedOffersPage(forV1Fixture: kValidLayoutEmbeddedFilename)

                    // Initial execute with execute attributes, returning original response
                    self.executeRokt(attributes: self.mockedAttributes, config: config)
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubCachedResponseAsString),
                        timeout: kPipelineWaitTimeout
                    )

                    // Stub execute to return new response
                    self.stubExecute(kValidLayoutEmbedded4Filename, isLayout: true)

                    // Second execute with reordered attributes, returning new response
                    self.executeRokt(attributes: self.mockedReorderedAttributes, config: config)

                    // Check uses original response
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubCachedResponseAsString),
                        timeout: kPipelineWaitTimeout
                    )
                }

                it("uses valid cache based off viewName") {
                    // Set cache config
                    let config = RoktConfig.Builder()
                        .cacheConfig(RoktConfig.CacheConfig())
                        .build()
                    let stubCachedResponseAsString = self.expectedOffersPage(forV1Fixture: kValidLayoutEmbeddedFilename)

                    // Initial execute with execute viewName and attributes, returning original response
                    self.executeRokt(viewName: self.mockedViewName, attributes: self.mockedAttributes, config: config)
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubCachedResponseAsString),
                        timeout: kPipelineWaitTimeout
                    )

                    // Stub execute to return new response
                    self.stubExecute(kValidLayoutEmbedded4Filename, isLayout: true)

                    // Second execute with same viewName and attributes, returning new response
                    self.executeRokt(viewName: self.mockedViewName, attributes: self.mockedAttributes, config: config)

                    // Check uses original response
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubCachedResponseAsString),
                        timeout: kPipelineWaitTimeout
                    )
                }

                it("does not use cache on non-matching viewName") {
                    // Set cache config
                    let config = RoktConfig.Builder()
                        .cacheConfig(RoktConfig.CacheConfig())
                        .build()
                    let stubCachedResponseAsString = self.expectedOffersPage(forV1Fixture: kValidLayoutEmbeddedFilename)

                    // Initial execute with execute attributes, returning original response
                    self.executeRokt(attributes: self.mockedAttributes, config: config)
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubCachedResponseAsString),
                        timeout: kPipelineWaitTimeout
                    )

                    // Stub execute to return new response
                    self.stubExecute(kValidLayoutEmbedded4Filename, isLayout: true)

                    // Second execute with different viewName, returning new response
                    self.executeRokt(
                        viewName: self.mockedNonMatchingViewName,
                        attributes: self.mockedAttributes,
                        config: config
                    )

                    // Check uses new response
                    let stubNewResponseAsString = self.expectedOffersPage(forV1Fixture: kValidLayoutEmbedded4Filename)
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubNewResponseAsString),
                        timeout: kPipelineWaitTimeout
                    )
                }

                it("uses cached plugin view states") {
                    // Set cache config with cache attributes
                    let config = RoktConfig.Builder()
                        .cacheConfig(RoktConfig.CacheConfig(
                            cacheAttributes: self.mockedAttributes
                        ))
                        .build()

                    // Initial execute
                    self.executeRokt(config: config)

                    let exp = self.expectation(description: "Await execute")
                    _ = XCTWaiter.wait(for: [exp], timeout: 2)

                    let exp2 = self.expectation(description: "Await events")
                    _ = XCTWaiter.wait(for: [exp2], timeout: 5)

                    // Check initial plugin view state
                    guard let pluginId = mockImplementation.executingPluginIds?.first else {
                        return XCTFail("pluginId should not be nil")
                    }
                    let initialPluginViewState = RoktPluginViewState(pluginId: pluginId)
                    let states = mockImplementation.executingLayoutPage?.cacheProperties?.pluginViewStates
                    expect(states?.contains(initialPluginViewState))
                        .toEventually(beTrue(), timeout: kPipelineWaitTimeout)

                    // Update plugin view states
                    let customStateId = CustomStateIdentifiable(position: 3, key: "state")
                    let customStateMap = RoktUXCustomStateMap(uniqueKeysWithValues: [(key: customStateId,
                                                                                      value: 1)])
                    let pluginViewStateUpdates = RoktPluginViewState(
                        pluginId: pluginId,
                        offerIndex: 4,
                        isPluginDismissed: true,
                        customStateMap: customStateMap
                    )
                    mockImplementation.executingLayoutPage?.cacheProperties?.onPluginViewStateChange?(pluginViewStateUpdates)

                    // Wait for the async barrier write triggered by onPluginViewStateChange, and for the
                    // response it belongs to, to reach disk before the second execute reads them back.
                    self.waitForCachedPluginViewState(
                        pluginViewStateUpdates,
                        cacheProperties: mockImplementation.executingLayoutPage?.cacheProperties,
                        responseCacheDuration: config.cacheConfig.cacheDuration
                    )

                    // Second execute with same config
                    self.executeRokt(config: config)

                    let exp3 = self.expectation(description: "Await execute and events")
                    _ = XCTWaiter.wait(for: [exp3], timeout: 10)

                    // Check uses cached plugin view state
                    let pluginViewState = RoktPluginViewState(
                        pluginId: pluginId,
                        offerIndex: 4,
                        isPluginDismissed: true,
                        customStateMap: customStateMap
                    )
                    expect(mockImplementation.executingLayoutPage?.cacheProperties?.pluginViewStates?.contains(pluginViewState))
                        .toEventually(beTrue(), timeout: kPipelineWaitTimeout)
                }

                it("sends a layout impression for each fresh response when cache attributes differ") {
                    let pageInstance = "bfbc0187-2d0f-4ad4-be6b-7545f9273567"
                    let impression = EventModel(eventType: "SignalImpression",
                                                parentGuid: "31b61e93-24bd-4735-995a-2f14d0673ec3",
                                                pageInstanceGuid: pageInstance)
                    guard let initFixture = self.getJsonFileContents(kValidInitWithCacheFilename),
                          let offersFixture = self.getJsonFileContents(kValidLayoutOverlayFilename),
                          offersFixture.contains(pageInstance), offersFixture.contains(impression.parentGuid),
                          var initResponse = (try? JSONSerialization.jsonObject(with: Data(initFixture.utf8)))
                          as? [String: Any] else {
                        return XCTFail("Invalid init or layout fixture")
                    }
                    initResponse.removeValue(forKey: "fonts")
                    guard let initData = try? JSONSerialization.data(withJSONObject: initResponse),
                          let offersBody = makeOffersData(fromV1Experience: Data(offersFixture.utf8)) else {
                        return XCTFail("Could not encode init or offers fixture")
                    }

                    let previousEnvironment = config.environment
                    let previousImplementation = Rokt.shared.roktImplementation
                    config.environment = .custom(baseURL: "https://example.invalid")
                    guard let offersURL = URL(string: txnOffersResourceURL) else {
                        config.environment = previousEnvironment
                        return XCTFail("Invalid offers mock URL")
                    }
                    Mocker.removeAll()
                    mockImplementation.txnPendingEventStore = TxnPendingEventStore(fileURL: nil)
                    Rokt.shared.roktImplementation = mockImplementation
                    var pendingOverlayPresentations = 0
                    defer {
                        testVC.waitForPresentedOverlayDismissal(
                            expectingPresentation: pendingOverlayPresentations > 0
                        )
                        Rokt.shared.roktImplementation = previousImplementation
                        config.environment = previousEnvironment
                    }

                    self.registerTxnInitStub(legacyData: initData, statusCode: 200)
                    var offersRequestCount = 0
                    var offersMock = Mock(url: offersURL, dataType: .json, statusCode: 200,
                                          data: [.post: offersBody])
                    offersMock.onRequest = { _, _ in
                        DispatchQueue.main.async {
                            offersRequestCount += 1
                        }
                    }
                    offersMock.register()
                    for endpoint in [timingsResourceURL, timingsEventsResourceURL] {
                        guard let url = URL(string: endpoint) else { return XCTFail("Invalid timing mock URL") }
                        Mock(url: url, dataType: .json, statusCode: 200, data: [.post: Data()]).register()
                    }
                    self.stubDiagnostics()
                    var events: [EventModel] = []
                    self.stubEvents { event in
                        events.append(event)
                    }

                    let cacheConfig = RoktConfig.Builder().cacheConfig(RoktConfig.CacheConfig()).build()

                    func hasRecordedAndCachedFirstResponse() -> Bool {
                        guard offersRequestCount >= 1,
                              events.contains(where: { $0.countKey() == impression.countKey() }),
                              let properties = mockImplementation.executingLayoutPage?.cacheProperties else {
                            return false
                        }
                        return ExperienceCacheManager.getCachedExperienceResponse(
                            viewName: properties.viewName,
                            attributes: properties.experienceCacheAttributes,
                            cacheDuration: cacheConfig.cacheConfig.cacheDuration
                        )?.generation == properties.generation
                    }

                    func isOverlayPresentedAndSettled() -> Bool {
                        guard let presented = testVC.presentedViewController,
                              !presented.isBeingPresented,
                              !presented.isBeingDismissed,
                              testVC.transitionCoordinator == nil,
                              presented.transitionCoordinator == nil else {
                            return false
                        }
                        return true
                    }

                    var firstDismissalStarted = false
                    var firstDismissed = false
                    var firstOverlaySettled = false
                    pendingOverlayPresentations += 1
                    self.executeRokt(attributes: ["confirmation": "first"], config: cacheConfig)
                    expect { () -> Bool in
                        guard hasRecordedAndCachedFirstResponse() else { return false }
                        if !firstDismissalStarted {
                            guard isOverlayPresentedAndSettled() else { return false }
                            firstDismissalStarted = true
                            testVC.dismiss(animated: false) {
                                firstDismissed = true
                            }
                        }
                        guard firstDismissed,
                              testVC.presentedViewController == nil,
                              testVC.transitionCoordinator == nil else {
                            return false
                        }
                        if !firstOverlaySettled {
                            firstOverlaySettled = true
                            pendingOverlayPresentations -= 1
                        }
                        EventQueue.flush()
                        return EventDeliveryFence.shared.isIdle
                    }
                    .toEventually(beTrue(), timeout: kPipelineWaitTimeout,
                                  description: "first layout impression, cached response, dismissal, and settled delivery")
                    expect(offersRequestCount).to(equal(1), description: "single offers fetch on first execute")
                    expectRecordedExactly([impression], in: events.filter { $0 == impression })
                    guard offersRequestCount == 1,
                          firstDismissed,
                          testVC.presentedViewController == nil,
                          events.filter({ $0 == impression }).count == 1 else { return }

                    let implementation = Rokt.shared.roktImplementation
                    events.removeAll()
                    pendingOverlayPresentations += 1
                    implementation.execute(attributes: ["confirmation": "second"], config: cacheConfig)
                    var dismissalStarted = false
                    var secondDismissed = false
                    var secondOverlaySettled = false
                    expect { () -> Bool in
                        let hasImpression = events.contains { $0.countKey() == impression.countKey() }
                        if !dismissalStarted,
                           offersRequestCount >= 2,
                           hasImpression,
                           isOverlayPresentedAndSettled() {
                            dismissalStarted = true
                            testVC.dismiss(animated: false) {
                                secondDismissed = true
                            }
                        }
                        guard secondDismissed,
                              testVC.presentedViewController == nil,
                              testVC.transitionCoordinator == nil,
                              offersRequestCount >= 2,
                              hasImpression else {
                            return false
                        }
                        if !secondOverlaySettled {
                            secondOverlaySettled = true
                            pendingOverlayPresentations -= 1
                        }
                        EventQueue.flush()
                        return EventDeliveryFence.shared.isIdle
                    }
                    .toEventually(beTrue(), timeout: kPipelineWaitTimeout,
                                  description: "second layout impression after fresh offers fetch and settled delivery")
                    expect(offersRequestCount).to(equal(2), description: "fresh offers fetch on cache miss")
                    expectRecordedExactly([impression], in: events.filter { $0 == impression })
                }

                it("uses initial plugin view states on non-matching attributes") {
                    // Set cache config with cache attributes
                    let config = RoktConfig.Builder()
                        .cacheConfig(RoktConfig.CacheConfig(
                            cacheAttributes: self.mockedAttributes
                        ))
                        .build()

                    // Initial execute
                    self.executeRokt(attributes: self.mockedAttributes, config: config)

                    let exp = self.expectation(description: "Test after 1s")
                    _ = XCTWaiter.wait(for: [exp], timeout: 1)

                    // Check initial plugin view state
                    guard let pluginId = mockImplementation.executingPluginIds?.first else {
                        return XCTFail("pluginId should not be nil")
                    }
                    let initialPluginViewState = RoktPluginViewState(pluginId: pluginId)
                    expect(mockImplementation.executingLayoutPage?.cacheProperties?.pluginViewStates?
                        .contains(initialPluginViewState))
                        .toEventually(beTrue(), timeout: kPipelineWaitTimeout)

                    // Update plugin view states
                    let customStateId = CustomStateIdentifiable(position: 3, key: "state")
                    let customStateMap = RoktUXCustomStateMap(uniqueKeysWithValues: [(key: customStateId,
                                                                                      value: 1)])
                    let pluginViewStateUpdates = RoktPluginViewState(
                        pluginId: pluginId,
                        offerIndex: 4,
                        isPluginDismissed: true,
                        customStateMap: customStateMap
                    )
                    mockImplementation.executingLayoutPage?.cacheProperties?.onPluginViewStateChange?(pluginViewStateUpdates)

                    // Second execute with different cache attributes
                    self.executeRokt(attributes: self.mockedNonMatchingAttributes, config: config)

                    // Check uses initial plugin view state
                    expect(mockImplementation.executingLayoutPage?.cacheProperties?.pluginViewStates?
                        .contains(initialPluginViewState))
                        .toEventually(beTrue(), timeout: kPipelineWaitTimeout)
                }

                it("uses initial plugin view states after cache expiry") {
                    let config = RoktConfig.Builder()
                        .cacheConfig(RoktConfig.CacheConfig(
                            cacheAttributes: self.mockedAttributes
                        ))
                        .build()

                    self.executeRokt(config: config)

                    // The customer dismisses the first placement as soon as it renders. One wait covers
                    // the render and the dismissal reaching disk, keeping the spec within two waits.
                    var dismissedState: RoktPluginViewState?
                    var firstPage: LayoutPageCacheProperties?
                    expect { () -> Bool in
                        guard let cacheProperties = mockImplementation.executingLayoutPage?.cacheProperties,
                              let pluginId = mockImplementation.executingPluginIds?.first else { return false }
                        if dismissedState == nil {
                            let state = RoktPluginViewState(pluginId: pluginId, offerIndex: 4, isPluginDismissed: true)
                            dismissedState = state
                            firstPage = cacheProperties
                            cacheProperties.onPluginViewStateChange?(state)
                        }
                        return self.cachedPluginViewState(pluginId: pluginId, cacheProperties: cacheProperties)
                            == dismissedState
                    }
                    .toEventually(beTrue(), timeout: kPipelineWaitTimeout, description: "dismissed first placement")
                    guard let firstPage, let pluginId = dismissedState?.pluginId else {
                        return XCTFail("the first placement never rendered")
                    }

                    // Then the cached experience expires.
                    RoktSDKDateHandler.customDate = RoktSDKDateHandler.currentDate()
                        .addingTimeInterval(RoktConfig.CacheConfig.maxCacheDuration + 1)

                    mockImplementation.executingLayoutPage = nil
                    self.executeRokt(config: config)

                    // The fresh experience starts clean instead of completing on the stale dismissal.
                    expect(mockImplementation.executingLayoutPage?.cacheProperties?.pluginViewStates)
                        .toEventually(equal([RoktPluginViewState(pluginId: pluginId)]), timeout: kPipelineWaitTimeout)
                    expect(mockImplementation.executingLayoutPage?.cacheProperties?.generation)
                        .notTo(equal(firstPage.generation))
                }

                afterEach {
                    testVC?.waitForPresentedOverlayDismissal()
                    RoktSDKDateHandler.customDate = nil
                    self.deleteExperienceCacheTestFiles()
                    mockImplementation.executingLayoutPage = nil
                    testVC = nil
                    UIApplication.shared.keyWindow!.rootViewController = nil
                }
            }

            context("Test execute without cache enabled") {

                beforeEach {
                    // Stub response for init call (cache feature flag NOT enabled)
                    self.stubInit(validInitFilename)

                    // Stub response for execute call
                    self.stubExecute(kValidLayoutEmbeddedFilename, isLayout: true)

                    mockImplementation.executingLayoutPage = nil

                    testVC = UIViewController()

                    UIApplication.shared.keyWindow!.rootViewController = testVC
                    _ = testVC.view
                }

                it("ignores cached") {
                    let config = RoktConfig.Builder()
                        .colorMode(.dark)
                        .cacheConfig(RoktConfig.CacheConfig(
                            cacheDuration: TimeInterval(20),
                            cacheAttributes: self.mockedAttributes
                        ))
                        .build()
                    let stubCachedResponseAsString = self.expectedOffersPage(forV1Fixture: kValidLayoutEmbeddedFilename)
                    let stubNewResponseAsString = self.expectedOffersPage(forV1Fixture: kValidLayoutEmbedded4Filename)

                    self.executeRokt(config: config)
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubCachedResponseAsString),
                        timeout: kPipelineWaitTimeout
                    )

                    self.stubExecute(kValidLayoutEmbedded4Filename, isLayout: true)
                    self.executeRokt(config: config)
                    expect(mockImplementation.executingPageString).toEventually(
                        equal(stubNewResponseAsString),
                        timeout: kPipelineWaitTimeout
                    )
                }

                afterEach {
                    testVC?.waitForPresentedOverlayDismissal()
                    self.deleteExperienceCacheTestFiles()
                    testVC = nil
                    UIApplication.shared.keyWindow!.rootViewController = nil
                }
            }

            afterEach {
                self.deleteExperienceCacheTestFiles()
            }
        }
    }
}
