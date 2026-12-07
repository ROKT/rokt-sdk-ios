import XCTest
@testable import Rokt_Widget
@testable internal import RoktUXHelper

class ExperienceCacheTests: XCTestCase {
    private let mockedViewName = "test-view-name"
    private let mockedAttributes = ["email": "test1593754986316@rokt.com",
                                    "confirmation": "123456"]
    private let mockedNonMatchingAttributes = ["email": "test1593754986316@rokt.com",
                                               "confirmation": "123457"]
    private let mockedExperienceResponse = "experienceResponse"
    private let mockedPluginId = "plugin-id"
    private let mockedGeneration = "generation-a"
    private let mockedNextGeneration = "generation-b"

    private let mockedEventHash1: Set<String> = ["event", "hash", "1"]
    private let mockedEventHash2: Set<String> = ["event", "hash", "2"]

    override func setUp() {
        super.setUp()
        ExperienceCacheTests.prepareExperienceCacheTestFiles()
        ExperienceCacheTests.deleteExperienceCacheTestFiles()
    }

    override func tearDown() {
        RoktSDKDateHandler.customDate = nil
        ExperienceCacheTests.deleteExperienceCacheTestFiles()
        super.tearDown()
    }

    override func tearDownWithError() throws {
        ExperienceCacheTests.deleteExperienceCacheTestFiles()
        super.tearDown()
    }

    // MARK: Experience response cache management

    func testExperienceResponseCacheFileNameUsesCurrentResponseFormat() {
        let fileName = ExperienceCacheUtils.getExperienceResponseCacheFileName(
            viewName: mockedViewName,
            attributes: mockedAttributes
        )

        XCTAssertTrue(fileName.hasPrefix("RoktExperienceResponseV3"))
    }

    func test_cacheExperienceResponse_checkFileContents() {
        let mockedCachedDate = RoktSDKDateHandler.currentDate()
        ExperienceCacheManager.cacheExperienceResponse(viewName: mockedViewName,
                                                       attributes: mockedAttributes,
                                                       experienceResponse: mockedExperienceResponse,
                                                       generation: mockedGeneration)

        let exp = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp], timeout: 1)

        XCTAssertTrue(ExperienceCacheTests.experienceCacheDirectoryExists())
        XCTAssertTrue(ExperienceCacheTests.experienceCacheFileExists(
            viewName: mockedViewName, attributes: mockedAttributes
        ))

        guard let fileData = ExperienceCacheManager.getCachedExperienceResponseFileData(
            viewName: mockedViewName,
            attributes: mockedAttributes
        )
        else {
            XCTFail("File data could not be read")
            return
        }

        do {
            let decodedData = try JSONDecoder().decode(
                ExperienceCacheUtils.ExperienceResponseFileData.self, from: fileData
            )
            XCTAssertEqual(decodedData.experienceResponse, mockedExperienceResponse)
            // Checks cachedTime in file is correctly set to approx. when set cache was called
            XCTAssertLessThan(decodedData.cachedTime.distance(to: mockedCachedDate), TimeInterval(1))
        } catch { XCTFail("File data could not be decoded") }
    }

    func test_cacheSubsequentExperienceResponse_checkFileReplaced() {
        // Set initial cache
        ExperienceCacheManager.cacheExperienceResponse(viewName: mockedViewName,
                                                       attributes: mockedAttributes,
                                                       experienceResponse: mockedExperienceResponse,
                                                       generation: mockedGeneration)

        let exp = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp], timeout: 1)

        XCTAssertTrue(ExperienceCacheTests.experienceCacheDirectoryExists())
        XCTAssertTrue(ExperienceCacheTests.experienceCacheFileExists(
            viewName: mockedViewName, attributes: mockedAttributes
        ))

        // Set subsequent cache
        ExperienceCacheManager.cacheExperienceResponse(viewName: mockedViewName,
                                                       attributes: mockedNonMatchingAttributes,
                                                       experienceResponse: mockedExperienceResponse,
                                                       generation: mockedGeneration)

        let exp2 = expectation(description: "Test subsequent cache after 1s")
        _ = XCTWaiter.wait(for: [exp2], timeout: 1)

        XCTAssertFalse(ExperienceCacheTests.experienceCacheFileExists(
            viewName: mockedViewName, attributes: mockedAttributes
        ))
        XCTAssertTrue(ExperienceCacheTests.experienceCacheFileExists(
            viewName: mockedViewName, attributes: mockedNonMatchingAttributes
        ))
    }

    /// Caching a response evicts every other generation, and nothing of its own. The new response's
    /// view state can reach disk before the eviction runs — the response write is dispatched to a
    /// background queue while the first view state is written straight away — so eviction must not
    /// sweep by file type, which is what destroyed it nondeterministically before.
    func test_cacheExperienceResponse_evictsOtherGenerations_keepingItsOwnViewState() {
        // The superseded response and the view state it produced.
        ExperienceCacheManager.cacheExperienceResponse(viewName: mockedViewName,
                                                       attributes: mockedNonMatchingAttributes,
                                                       experienceResponse: mockedExperienceResponse,
                                                       generation: mockedGeneration)
        ExperienceCacheManager.updatePluginViewStateCache(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            generation: mockedGeneration,
            updateStates: RoktPluginViewState(pluginId: mockedPluginId, offerIndex: 3, isPluginDismissed: true)
        )
        ExperienceCacheManager.cacheExperiencesViewStateSentEventHashes(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            generation: mockedGeneration,
            sentEventHashes: mockedEventHash1
        )
        // View state of the next response, written before that response is cached.
        ExperienceCacheManager.updatePluginViewStateCache(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            generation: mockedNextGeneration,
            updateStates: RoktPluginViewState(pluginId: mockedPluginId, offerIndex: 1)
        )
        ExperienceCacheManager.cacheExperiencesViewStateSentEventHashes(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            generation: mockedNextGeneration,
            sentEventHashes: mockedEventHash2
        )

        let seeded = expectation(description: "Seeded cache after 1s")
        _ = XCTWaiter.wait(for: [seeded], timeout: 1)

        ExperienceCacheManager.cacheExperienceResponse(viewName: mockedViewName,
                                                       attributes: mockedAttributes,
                                                       experienceResponse: mockedExperienceResponse,
                                                       generation: mockedNextGeneration)

        let cached = expectation(description: "Cached response after 1s")
        _ = XCTWaiter.wait(for: [cached], timeout: 1)

        // The new response is cached and the superseded one is gone, with its view state.
        XCTAssertEqual(ExperienceCacheManager.getCachedExperienceResponse(
            viewName: mockedViewName, attributes: mockedAttributes, cacheDuration: TimeInterval(60)
        )?.generation, mockedNextGeneration)
        XCTAssertFalse(ExperienceCacheTests.experienceCacheFileExists(
            viewName: mockedViewName, attributes: mockedNonMatchingAttributes
        ))
        XCTAssertFalse(ExperienceCacheTests.experienceCachePluginViewStateFileExists(
            pluginId: mockedPluginId, viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        ))
        XCTAssertFalse(ExperienceCacheTests.experienceCacheExperiencesViewStateFileExists(
            viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        ))

        // The new response's own view state survived, contents intact.
        XCTAssertEqual(
            ExperienceCacheManager.getOrCreateCachedPluginViewState(
                pluginId: mockedPluginId, viewName: mockedViewName, attributes: mockedAttributes,
                generation: mockedNextGeneration
            ),
            RoktPluginViewState(pluginId: mockedPluginId, offerIndex: 1, isPluginDismissed: false)
        )
        XCTAssertEqual(
            ExperienceCacheManager.getCachedExperiencesViewState(
                viewName: mockedViewName, attributes: mockedAttributes, generation: mockedNextGeneration
            )?.sentEventHashes,
            mockedEventHash2
        )
    }

    /// Responses are cached in the order they were fetched. The later response's eviction must see an
    /// earlier response that is still being written, or that response outlives the one replacing it.
    func test_cacheExperienceResponse_evictsAnEarlierResponseStillBeingWritten() {
        ExperienceCacheManager.cacheExperienceResponse(viewName: mockedViewName,
                                                       attributes: mockedNonMatchingAttributes,
                                                       experienceResponse: mockedExperienceResponse,
                                                       generation: mockedGeneration)
        ExperienceCacheManager.cacheExperienceResponse(viewName: mockedViewName,
                                                       attributes: mockedAttributes,
                                                       experienceResponse: mockedExperienceResponse,
                                                       generation: mockedNextGeneration)

        let cached = expectation(description: "Cached responses after 1s")
        _ = XCTWaiter.wait(for: [cached], timeout: 1)

        XCTAssertFalse(ExperienceCacheTests.experienceCacheFileExists(
            viewName: mockedViewName, attributes: mockedNonMatchingAttributes
        ))
        XCTAssertEqual(ExperienceCacheManager.getCachedExperienceResponse(
            viewName: mockedViewName, attributes: mockedAttributes, cacheDuration: TimeInterval(60)
        )?.generation, mockedNextGeneration)
    }

    /// A response written before responses carried a generation has no view state to pair with, so
    /// it is a cache miss rather than a response served with state from an unknown origin.
    func test_getCachedExperienceResponse_withoutGeneration_returnsNil() throws {
        let fileName = ExperienceCacheUtils.getExperienceResponseCacheFileName(
            viewName: mockedViewName, attributes: mockedAttributes
        )
        let fileUrl = try XCTUnwrap(ExperienceCacheManager.getFileUrl(name: fileName))
        try FileManager.default.createDirectory(at: fileUrl.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let legacy = #"{"experienceResponse":"experienceResponse","cachedTime":\#(Date().timeIntervalSinceReferenceDate)}"#
        try Data(legacy.utf8).write(to: fileUrl)

        XCTAssertNil(ExperienceCacheManager.getCachedExperienceResponse(
            viewName: mockedViewName, attributes: mockedAttributes, cacheDuration: TimeInterval(60)
        ))
    }

    func test_getCachedExperienceResponse_onEmptyCache_returnsNil() {
        let waitExp = expectation(description: "wait for clear to complete")
        _ = XCTWaiter.wait(for: [waitExp], timeout: 1)

        RoktSDKDateHandler.customDate = Date()
        let cachedExperienceResponse = ExperienceCacheManager.getCachedExperienceResponse(
            viewName: nil, attributes: [:], cacheDuration: TimeInterval(60)
        )

        XCTAssertFalse(ExperienceCacheTests.experienceCacheDirectoryExists())
        XCTAssertNil(cachedExperienceResponse)
    }

    func test_getCachedExperienceResponse_onValidMatchingCache_returnsExperienceResponse() {
        ExperienceCacheManager.cacheExperienceResponse(viewName: mockedViewName,
                                                       attributes: mockedAttributes,
                                                       experienceResponse: mockedExperienceResponse,
                                                       generation: mockedGeneration)

        let exp = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp], timeout: 1)

        let cachedExperienceResponse = ExperienceCacheManager.getCachedExperienceResponse(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            cacheDuration: TimeInterval(60)
        )

        XCTAssertTrue(ExperienceCacheTests.experienceCacheDirectoryExists())
        XCTAssertTrue(ExperienceCacheTests.experienceCacheFileExists(
            viewName: mockedViewName, attributes: mockedAttributes
        ))
        XCTAssertEqual(cachedExperienceResponse?.experienceResponse, mockedExperienceResponse)
        XCTAssertEqual(cachedExperienceResponse?.generation, mockedGeneration)
    }

    func test_getCachedExperienceResponse_onNonMatchingCache_returnsNil() {
        ExperienceCacheManager.cacheExperienceResponse(viewName: mockedViewName,
                                                       attributes: mockedAttributes,
                                                       experienceResponse: mockedExperienceResponse,
                                                       generation: mockedGeneration)

        let exp = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp], timeout: 1)

        let cachedExperienceResponse = ExperienceCacheManager.getCachedExperienceResponse(
            viewName: mockedViewName,
            attributes: mockedNonMatchingAttributes,
            cacheDuration: TimeInterval(60)
        )

        XCTAssertTrue(ExperienceCacheTests.experienceCacheDirectoryExists())
        XCTAssertTrue(ExperienceCacheTests.experienceCacheFileExists(
            viewName: mockedViewName, attributes: mockedAttributes
        ))
        XCTAssertNil(cachedExperienceResponse)
    }

    func test_getCachedExperienceResponse_onExpiredMatchingCache_returnsNil() {
        ExperienceCacheManager.cacheExperienceResponse(viewName: mockedViewName,
                                                       attributes: mockedAttributes,
                                                       experienceResponse: mockedExperienceResponse,
                                                       generation: mockedGeneration)

        let exp = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp], timeout: 1)

        // Mock "current time" to after the expiry
        RoktSDKDateHandler.customDate = Date().addingTimeInterval(TimeInterval(61))

        let cachedExperienceResponse = ExperienceCacheManager.getCachedExperienceResponse(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            cacheDuration: TimeInterval(60)
        )

        XCTAssertTrue(ExperienceCacheTests.experienceCacheDirectoryExists())
        XCTAssertTrue(ExperienceCacheTests.experienceCacheFileExists(
            viewName: mockedViewName, attributes: mockedAttributes
        ))
        XCTAssertNil(cachedExperienceResponse)
    }

    // MARK: Plugin view state cache management

    func test_getOrCreateCachePluginViewState_onEmpty_createsCachePluginViewState() {
        let pluginViewState = ExperienceCacheManager.getOrCreateCachedPluginViewState(
            pluginId: mockedPluginId,
            viewName: mockedViewName,
            attributes: mockedAttributes, generation: mockedGeneration
        )

        let exp = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp], timeout: 1)

        XCTAssertEqual(pluginViewState, RoktPluginViewState(pluginId: mockedPluginId))
        XCTAssertTrue(ExperienceCacheTests.experienceCacheDirectoryExists())
        XCTAssertTrue(ExperienceCacheTests.experienceCachePluginViewStateFileExists(
            pluginId: mockedPluginId, viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        ))

        guard let fileData = ExperienceCacheManager.getCachedPluginViewStateFileData(
            pluginId: mockedPluginId, viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        )
        else {
            XCTFail("File data could not be read")
            return
        }

        do {
            let decodedData = try JSONDecoder().decode(
                ExperienceCacheUtils.PluginViewStateFileData.self, from: fileData
            )

            XCTAssertEqual(decodedData.offerIndex, 0)
            XCTAssertEqual(decodedData.isPluginDismissed, false)
            XCTAssertEqual(decodedData.customStateMap, nil)
        } catch { XCTFail("File data could not be decoded") }
    }

    func test_updatePluginViewStateCache_checkFileContents() {
        // 1st update
        ExperienceCacheManager.updatePluginViewStateCache(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            generation: mockedGeneration,
            updateStates: RoktPluginViewState(pluginId: mockedPluginId,
                                              offerIndex: 4)
        )

        let exp = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp], timeout: 1)

        XCTAssertTrue(ExperienceCacheTests.experienceCacheDirectoryExists())
        XCTAssertTrue(ExperienceCacheTests.experienceCachePluginViewStateFileExists(
            pluginId: mockedPluginId, viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        ))

        guard let fileData = ExperienceCacheManager.getCachedPluginViewStateFileData(
            pluginId: mockedPluginId, viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        )
        else {
            XCTFail("File data could not be read")
            return
        }

        do {
            let decodedData = try JSONDecoder().decode(
                ExperienceCacheUtils.PluginViewStateFileData.self, from: fileData
            )

            XCTAssertEqual(decodedData.offerIndex, 4)
            XCTAssertEqual(decodedData.isPluginDismissed, false)
            XCTAssertEqual(decodedData.customStateMap, nil)
        } catch { XCTFail("File data could not be decoded") }

        // 2nd update
        let customStateIdentifiable = CustomStateIdentifiable(position: 5, key: "state")
        let customStateMap = [customStateIdentifiable: 1]
        ExperienceCacheManager.updatePluginViewStateCache(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            generation: mockedGeneration,
            updateStates: RoktPluginViewState(pluginId: mockedPluginId,
                                              isPluginDismissed: true,
                                              customStateMap: customStateMap)
        )

        let exp2 = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp2], timeout: 1)

        XCTAssertTrue(ExperienceCacheTests.experienceCacheDirectoryExists())
        XCTAssertTrue(ExperienceCacheTests.experienceCachePluginViewStateFileExists(
            pluginId: mockedPluginId, viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        ))

        guard let fileData = ExperienceCacheManager.getCachedPluginViewStateFileData(
            pluginId: mockedPluginId, viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        )
        else {
            XCTFail("File data could not be read")
            return
        }

        do {
            let decodedData = try JSONDecoder().decode(
                ExperienceCacheUtils.PluginViewStateFileData.self, from: fileData
            )

            XCTAssertEqual(decodedData.offerIndex, 4)
            XCTAssertEqual(decodedData.isPluginDismissed, true)
            XCTAssertEqual(decodedData.customStateMap, customStateMap)
        } catch { XCTFail("File data could not be decoded") }
    }

    /// View state belongs to one generation: a later response with the same plugin starts clean,
    /// and a partial update to it cannot inherit the earlier generation's dismissal or custom state.
    func test_pluginViewState_isIsolatedBetweenGenerations() {
        let customStateMap = [CustomStateIdentifiable(position: 2, key: "state"): 1]
        ExperienceCacheManager.updatePluginViewStateCache(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            generation: mockedGeneration,
            updateStates: RoktPluginViewState(pluginId: mockedPluginId, offerIndex: 3,
                                              isPluginDismissed: true, customStateMap: customStateMap)
        )

        let exp = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp], timeout: 1)

        XCTAssertEqual(
            ExperienceCacheManager.getOrCreateCachedPluginViewState(
                pluginId: mockedPluginId, viewName: mockedViewName, attributes: mockedAttributes,
                generation: mockedNextGeneration
            ),
            RoktPluginViewState(pluginId: mockedPluginId)
        )

        ExperienceCacheManager.updatePluginViewStateCache(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            generation: mockedNextGeneration,
            updateStates: RoktPluginViewState(pluginId: mockedPluginId, offerIndex: 1)
        )

        let exp2 = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp2], timeout: 1)

        XCTAssertEqual(
            ExperienceCacheManager.getOrCreateCachedPluginViewState(
                pluginId: mockedPluginId, viewName: mockedViewName, attributes: mockedAttributes,
                generation: mockedNextGeneration
            ),
            RoktPluginViewState(pluginId: mockedPluginId, offerIndex: 1, isPluginDismissed: false)
        )
        XCTAssertEqual(
            ExperienceCacheManager.getOrCreateCachedPluginViewState(
                pluginId: mockedPluginId, viewName: mockedViewName, attributes: mockedAttributes,
                generation: mockedGeneration
            ),
            RoktPluginViewState(pluginId: mockedPluginId, offerIndex: 3,
                                isPluginDismissed: true, customStateMap: customStateMap)
        )
    }

    // MARK: Plugin ids and file names stay inside the cache directory

    func test_getPluginViewStateFileName_hashesPluginId_soNoPathBytesReachTheFileName() {
        let prefix = "RoktPluginViewState"
        let pluginIdsWithPathCharacters = ["/../../x", "a/b\\c..d", "..", ""]
        var fileNames = Set<String>()

        for pluginId in pluginIdsWithPathCharacters {
            let fileName = pluginViewStateFileName(for: pluginId)

            XCTAssertTrue(fileName.hasPrefix(prefix), fileName)
            XCTAssertEqual(fileName.count, prefix.count + 128 + mockedGeneration.count, fileName)
            XCTAssertNil(fileName.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\.")), fileName)
            fileNames.insert(fileName)
        }

        XCTAssertEqual(fileNames.count, pluginIdsWithPathCharacters.count, "distinct plugin ids must map to distinct files")
        XCTAssertEqual(pluginViewStateFileName(for: mockedPluginId), pluginViewStateFileName(for: mockedPluginId))
    }

    func test_getFileUrl_rejectsNamesThatWouldLeaveTheCacheDirectory() throws {
        stubDiagnostics(onDiagnosticsReceive: { _ in })
        let cacheDirectory = try XCTUnwrap(ExperienceCacheManager.getCacheDirectoryUrl())

        for name in ["../../escape", "RoktPluginViewStateabc/../../escape", "/escape", "..", ".", "", "a\u{0}b"] {
            XCTAssertNil(ExperienceCacheManager.getFileUrl(name: name), "\(name.debugDescription) must not resolve")
        }

        let accepted = try XCTUnwrap(ExperienceCacheManager.getFileUrl(name: "RoktPluginViewStateabc"))
        XCTAssertEqual(accepted.lastPathComponent, "RoktPluginViewStateabc.json")
        XCTAssertTrue(accepted.isContained(in: cacheDirectory))
        XCTAssertTrue(accepted.path.hasPrefix(cacheDirectory.path + "/"))
    }

    func test_getOrCreateCachedPluginViewState_withTraversalPluginId_writesNothingOutsideTheCacheDirectory() throws {
        stubDiagnostics(onDiagnosticsReceive: { _ in })
        let fileManager = FileManager.default
        let cacheDirectory = try XCTUnwrap(ExperienceCacheManager.getCacheDirectoryUrl())
        let traversingPluginId = "/../../rokt-traversal-probe"
        // Where a verbatim id would have landed: the `..` segments collapse the whole
        // prefix+hash component, so any 64-character stand-in resolves to the same path.
        let escapedTarget = cacheDirectory
            .appendingPathComponent("RoktPluginViewState" + String(repeating: "0", count: 64) + traversingPluginId)
            .appendingPathExtension("json")
            .standardizedFileURL
        XCTAssertFalse(escapedTarget.isContained(in: cacheDirectory), "the probe must target a path outside the cache")
        try? fileManager.removeItem(at: escapedTarget)
        addTeardownBlock { try? fileManager.removeItem(at: escapedTarget) }

        _ = ExperienceCacheManager.getOrCreateCachedPluginViewState(
            pluginId: "/x", viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        )
        let created = ExperienceCacheManager.getOrCreateCachedPluginViewState(
            pluginId: traversingPluginId, viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        )

        let exp = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp], timeout: 1)

        XCTAssertEqual(created, RoktPluginViewState(pluginId: traversingPluginId))
        XCTAssertFalse(fileManager.fileExists(atPath: escapedTarget.path), "plugin view state escaped the cache directory")
        XCTAssertTrue(ExperienceCacheTests.experienceCachePluginViewStateFileExists(
            pluginId: traversingPluginId, viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        ), "the view state should still be cached, inside the cache directory")

        let contents = try XCTUnwrap(
            fileManager.enumerator(at: cacheDirectory, includingPropertiesForKeys: nil)?.allObjects as? [URL]
        )
        XCTAssertFalse(contents.isEmpty)
        for item in contents {
            XCTAssertTrue(item.isContained(in: cacheDirectory), item.path)
        }
    }

    private func pluginViewStateFileName(for pluginId: String) -> String {
        ExperienceCacheUtils.getPluginViewStateFileName(
            pluginId: pluginId, viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        )
    }

    // MARK: Experiences view state cache management

    func test_cacheExperienceViewState_checkFileContents() {
        ExperienceCacheManager.cacheExperiencesViewStateSentEventHashes(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            generation: mockedGeneration,
            sentEventHashes: mockedEventHash1
        )

        let exp = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp], timeout: 1)

        XCTAssertTrue(ExperienceCacheTests.experienceCacheDirectoryExists())
        XCTAssertTrue(ExperienceCacheTests.experienceCacheExperiencesViewStateFileExists(
            viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        ))

        guard let fileData = ExperienceCacheManager.getCachedExperiencesViewStateFileData(
            viewName: mockedViewName,
            attributes: mockedAttributes, generation: mockedGeneration
        )
        else {
            XCTFail("File data could not be read")
            return
        }

        do {
            let decodedData = try JSONDecoder().decode(ExperiencesViewState.self, from: fileData)
            XCTAssertEqual(decodedData.sentEventHashes, mockedEventHash1)
        } catch { XCTFail("File data could not be decoded") }
    }

    func test_cacheSubsequentExperienceViewState_checkFileContentsUpdated() {
        // Set initial cache
        ExperienceCacheManager.cacheExperiencesViewStateSentEventHashes(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            generation: mockedGeneration,
            sentEventHashes: mockedEventHash1
        )

        let exp = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp], timeout: 1)

        guard let fileData = ExperienceCacheManager.getCachedExperiencesViewStateFileData(
            viewName: mockedViewName,
            attributes: mockedAttributes, generation: mockedGeneration
        )
        else {
            XCTFail("File data could not be read")
            return
        }

        do {
            let decodedData = try JSONDecoder().decode(ExperiencesViewState.self, from: fileData)
            XCTAssertEqual(decodedData.sentEventHashes, mockedEventHash1)
        } catch { XCTFail("File data could not be decoded") }

        // Add subsequent cache
        ExperienceCacheManager.cacheExperiencesViewStateSentEventHashes(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            generation: mockedGeneration,
            sentEventHashes: mockedEventHash2
        )

        let exp2 = expectation(description: "Test subsequent cache after 1s")
        _ = XCTWaiter.wait(for: [exp2], timeout: 1)

        guard let fileData = ExperienceCacheManager.getCachedExperiencesViewStateFileData(
            viewName: mockedViewName,
            attributes: mockedAttributes, generation: mockedGeneration
        )
        else {
            XCTFail("File data could not be read")
            return
        }

        do {
            let decodedData = try JSONDecoder().decode(ExperiencesViewState.self, from: fileData)
            XCTAssertEqual(decodedData.sentEventHashes, mockedEventHash2)
        } catch { XCTFail("File data could not be decoded") }
    }

    func test_getCachedExperiencesViewState_onEmptyCache_returnsNil() {
        let cachedExperiencesViewState = ExperienceCacheManager.getCachedExperiencesViewState(viewName: mockedViewName,
                                                                                              attributes: mockedAttributes,
                                                                                              generation: mockedGeneration)
        XCTAssertNil(cachedExperiencesViewState)
    }

    func test_getCachedExperiencesViewState_onValidMatchingCache_returnsExperiencesViewState() {
        ExperienceCacheManager.cacheExperiencesViewStateSentEventHashes(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            generation: mockedGeneration,
            sentEventHashes: mockedEventHash1
        )

        let exp = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp], timeout: 1)

        let cachedExperiencesViewState = ExperienceCacheManager.getCachedExperiencesViewState(
            viewName: mockedViewName,
            attributes: mockedAttributes, generation: mockedGeneration
        )

        XCTAssertTrue(ExperienceCacheTests.experienceCacheDirectoryExists())
        XCTAssertTrue(ExperienceCacheTests.experienceCacheExperiencesViewStateFileExists(
            viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        ))
        XCTAssertEqual(cachedExperiencesViewState?.sentEventHashes, mockedEventHash1)
    }

    func test_getCachedExperiencesViewState_onNonMatchingCache_returnsNil() {
        ExperienceCacheManager.cacheExperiencesViewStateSentEventHashes(
            viewName: mockedViewName,
            attributes: mockedAttributes,
            generation: mockedGeneration,
            sentEventHashes: mockedEventHash1
        )

        let exp = expectation(description: "Test after 1s")
        _ = XCTWaiter.wait(for: [exp], timeout: 1)

        let cachedExperiencesViewState = ExperienceCacheManager.getCachedExperiencesViewState(
            viewName: mockedViewName,
            attributes: mockedNonMatchingAttributes, generation: mockedGeneration
        )

        XCTAssertTrue(ExperienceCacheTests.experienceCacheDirectoryExists())
        XCTAssertTrue(ExperienceCacheTests.experienceCacheExperiencesViewStateFileExists(
            viewName: mockedViewName, attributes: mockedAttributes, generation: mockedGeneration
        ))
        XCTAssertNil(cachedExperiencesViewState)
    }

    // MARK: Per-call purchase attributes

    func test_isPerCallPurchaseAttributeKey_matchesKeysWhateverTheirCaseOrSeparators() {
        for key in ["paymenttype", "paymentType", "payment_type", "Payment-Type", "PAYMENT TYPE",
                    "rawPaymentType", "ccbin", "cc_bin", "last4", "confirmationref", "confirmationNumber",
                    "orderId", "order_number", "transactionId", "amount", "totalPrice", "subtotal", "tax",
                    "shipping", "discount", "currency", "cartItems", "quantity", "conversionType",
                    "paypalPayerId", "paymentBinFirst6", "cardType", "paymentMethod", "last4digits",
                    "creditCardBin", "totalTax", "total_shipping"] {
            XCTAssertTrue(ExperienceCacheUtils.isPerCallPurchaseAttributeKey(key), "\(key) should count")
        }
    }

    func test_isPerCallPurchaseAttributeKey_matchesPaymentServiceProviderPrefix() {
        XCTAssertTrue(ExperienceCacheUtils.isPerCallPurchaseAttributeKey("paymentServiceProvider"))
        XCTAssertTrue(ExperienceCacheUtils.isPerCallPurchaseAttributeKey("payment_service_provider_id"))
    }

    func test_isPerCallPurchaseAttributeKey_ignoresOtherKeys() {
        for key in ["email", "firstname", "country", "confirmation", "taxonomy", ""] {
            XCTAssertFalse(ExperienceCacheUtils.isPerCallPurchaseAttributeKey(key), "\(key) should not count")
        }
    }

    func test_isPerCallPurchaseAttributeKey_matchesNamespacedKeysByTheirLastPart() {
        for key in ["rokt.ccbin", "ppu.paymentType", "checkout.order_id", "rokt.last4Digits"] {
            XCTAssertTrue(ExperienceCacheUtils.isPerCallPurchaseAttributeKey(key), "\(key) should count")
        }
        for key in ["rokt.taxonomy", "payment.", "."] {
            XCTAssertFalse(ExperienceCacheUtils.isPerCallPurchaseAttributeKey(key), "\(key) should not count")
        }
    }
}

extension XCTestCase {
    private static let testCacheDirectoryName =
        "test_RoktExperienceCache-\(ProcessInfo.processInfo.processIdentifier)"

    static func prepareExperienceCacheTestFiles() {
        ExperienceCacheManager.setCacheDirectoryName(testCacheDirectoryName)
    }

    static func deleteExperienceCacheTestFiles() {
        let completion = DispatchSemaphore(value: 0)
        ExperienceCacheManager.clearCache(
            success: { completion.signal() },
            failure: { completion.signal() }
        )
        _ = completion.wait(timeout: .now() + 5)
    }

    static func experienceCacheDirectoryExists() -> Bool {
        var isDirectory: ObjCBool = false
        guard let cacheDirectoryUrl = ExperienceCacheManager.getCacheDirectoryUrl() else {
            return false
        }
        let exists = FileManager.default.fileExists(atPath: cacheDirectoryUrl.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }

    static func experienceCacheFileExists(viewName: String, attributes: [String: String]) -> Bool {
        let fileName = ExperienceCacheUtils.getExperienceResponseCacheFileName(
            viewName: viewName,
            attributes: attributes
        )
        guard let fileURL = ExperienceCacheManager.getFileUrl(name: fileName) else {
            return false
        }
        return FileManager.default.fileExists(atPath: fileURL.path)
    }

    static func experienceCachePluginViewStateFileExists(pluginId: String, viewName: String,
                                                         attributes: [String: String],
                                                         generation: String) -> Bool {
        let fileName = ExperienceCacheUtils.getPluginViewStateFileName(
            pluginId: pluginId,
            viewName: viewName,
            attributes: attributes,
            generation: generation
        )
        guard let fileURL = ExperienceCacheManager.getFileUrl(name: fileName) else {
            return false
        }
        return FileManager.default.fileExists(atPath: fileURL.path)
    }

    static func experienceCacheExperiencesViewStateFileExists(viewName: String, attributes: [String: String],
                                                              generation: String) -> Bool {
        let fileName = ExperienceCacheUtils.getExperiencesViewStateFileName(
            viewName: viewName,
            attributes: attributes,
            generation: generation
        )
        guard let fileURL = ExperienceCacheManager.getFileUrl(name: fileName) else {
            return false
        }
        return FileManager.default.fileExists(atPath: fileURL.path)
    }
}
