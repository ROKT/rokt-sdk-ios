import XCTest
@testable import Rokt_Widget

final class JSONBackingStoreTests: XCTestCase {
    var sut: JSONBackingStore!
    let testFileName = "some-test-file"

    override func setUp() {
        super.setUp()

        sut = JSONBackingStore()

        ensureDocumentDirectoryExists()

        XCTestCase.deleteJSONFileWith(name: testFileName)
    }

    override func tearDown() {
        XCTestCase.deleteJSONFileWith(name: testFileName)

        sut = nil

        super.tearDown()
    }

    func test_write_withData_completesSuccessfully() throws {
        sut.write(payload: anyEncodable(), to: testFileURL()) { [weak self] result in
            guard let self
            else {
                XCTFail("test class deallocated does not exist")
                return
            }

            switch result {
            case .success:
                guard let data = try? Data(contentsOf: self.testFileURL(), options: .mappedIfSafe),
                      let decodedData = try? JSONDecoder().decode([String: String].self, from: data)
                else {
                    XCTFail("data does not exist")
                    return
                }

                XCTAssertEqual(self.anyEncodable(), decodedData)
            case .failure:
                XCTFail("could not write file")
            }
        }
    }

    func test_contentsOfFile_retrievesFileContents() {
        sut.write(payload: anyEncodable(), to: testFileURL(), completion: nil)

        XCTAssertEqual(anyEncodable(), sut.contentsOfFileAt(url: testFileURL(), completion: nil))
    }

    func test_getFileURL_createsURLWithJSONExtension() throws {
        let url = try XCTUnwrap(sut.getFileUrl(fileName: testFileName))

        XCTAssertEqual(url, testFileURL())
    }

    func test_isFileExistent_forNonExistentFile_returnsFalse() {
        XCTAssertFalse(sut.isFileExistent(fileName: "abc"))
    }

    func test_isFileExistent_forExistingFile_returnsTrue() {
        let encodedData = try? JSONEncoder().encode(anyData())
        try? encodedData?.write(to: testFileURL())

        XCTAssertTrue(sut.isFileExistent(fileName: testFileName))
    }

    func test_write_atomicOverwrite_concurrentReadsAlwaysDecodeCompletePayload() throws {
        let store = try XCTUnwrap(sut)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("json-backing-store-atomic-\(UUID().uuidString)")
            .appendingPathExtension("json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        let firstPayload = ["value": String(repeating: "a", count: 4096)]
        let secondPayload = ["value": String(repeating: "b", count: 8192)]
        var initialError: Error?
        store.write(payload: firstPayload, to: url) { result in
            if case .failure(let error) = result { initialError = error }
        }
        XCTAssertNil(initialError)

        let group = DispatchGroup()
        let writerStarted = DispatchSemaphore(value: 0)
        let readerStarted = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var writerFinished = false
        var writeErrors: [Error] = []
        var badReads = 0
        var readCount = 0
        var readsWhileWriting = 0
        let lastWrittenPayload = secondPayload

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                lock.lock()
                writerFinished = true
                lock.unlock()
                group.leave()
            }
            writerStarted.signal()
            _ = readerStarted.wait(timeout: .now() + 5)
            for index in 0..<101 {
                let payload = index.isMultiple(of: 2) ? secondPayload : firstPayload
                store.write(payload: payload, to: url) { result in
                    if case .failure(let error) = result {
                        lock.lock()
                        writeErrors.append(error)
                        lock.unlock()
                    }
                }
            }
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            _ = writerStarted.wait(timeout: .now() + 5)
            readerStarted.signal()
            while true {
                lock.lock()
                let wasWriting = !writerFinished
                lock.unlock()
                let decoded: [String: String]? = store.contentsOfFileAt(url: url, completion: nil)
                lock.lock()
                readCount += 1
                if wasWriting {
                    readsWhileWriting += 1
                }
                if decoded != firstPayload, decoded != secondPayload {
                    badReads += 1
                }
                let done = writerFinished
                lock.unlock()
                if done { break }
            }
        }

        XCTAssertEqual(group.wait(timeout: .now() + 30), .success, "concurrent write/read workers timed out")
        let finalDecoded: [String: String]? = store.contentsOfFileAt(url: url, completion: nil)
        XCTAssertTrue(writeErrors.isEmpty, "unexpected write errors: \(writeErrors)")
        XCTAssertGreaterThan(readCount, 0)
        XCTAssertGreaterThan(readsWhileWriting, 0, "expected concurrent reads while writes were in flight")
        XCTAssertEqual(badReads, 0, "concurrent reads must always see a complete payload")
        XCTAssertEqual(finalDecoded, lastWrittenPayload)
    }

    func test_write_outOfSpaceErrors_retriesNonAtomicallyAndSucceeds() {
        let outOfSpaceErrors: [(String, NSError)] = [
            ("cocoa", NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)),
            ("posix", NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))),
            (
                "wrapped",
                NSError(domain: NSCocoaErrorDomain,
                        code: NSFileWriteUnknownError,
                        userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
            )
        ]

        for (label, injectedError) in outOfSpaceErrors {
            var recordedOptions: [Data.WritingOptions] = []
            let store = JSONBackingStore { _, _, options in
                recordedOptions.append(options)
                if recordedOptions.count == 1 {
                    throw injectedError
                }
            }

            var completionCount = 0
            var receivedError: Error?
            store.write(payload: anyEncodable(), to: testFileURL()) { result in
                completionCount += 1
                if case .failure(let error) = result {
                    receivedError = error
                }
            }

            XCTAssertEqual(recordedOptions, [.atomic, []], "expected fallback retry for \(label) out-of-space error")
            XCTAssertEqual(completionCount, 1, "expected single completion for \(label) out-of-space error")
            XCTAssertNil(receivedError, "expected fallback retry to succeed for \(label) out-of-space error")
        }
    }

    func test_write_unrelatedError_doesNotRetryAndReportsFailureOnce() {
        let injectedError = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
        var recordedOptions: [Data.WritingOptions] = []
        let store = JSONBackingStore { _, _, options in
            recordedOptions.append(options)
            throw injectedError
        }

        var completionCount = 0
        var receivedError: NSError?
        store.write(payload: anyEncodable(), to: testFileURL()) { result in
            completionCount += 1
            if case .failure(let error) = result {
                receivedError = error as NSError
            }
        }

        XCTAssertEqual(recordedOptions, [.atomic])
        XCTAssertEqual(completionCount, 1)
        XCTAssertEqual(receivedError?.domain, NSCocoaErrorDomain)
        XCTAssertEqual(receivedError?.code, NSFileWriteNoPermissionError)
    }

    func test_write_outOfSpaceRetryFails_reportsRetryFailureOnce() {
        let initialError = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        let retryError = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        var recordedOptions: [Data.WritingOptions] = []
        let store = JSONBackingStore { _, _, options in
            recordedOptions.append(options)
            throw recordedOptions.count == 1 ? initialError : retryError
        }

        var completionCount = 0
        var receivedError: NSError?
        store.write(payload: anyEncodable(), to: testFileURL()) { result in
            completionCount += 1
            if case .failure(let error) = result {
                receivedError = error as NSError
            }
        }

        XCTAssertEqual(recordedOptions, [.atomic, []])
        XCTAssertEqual(completionCount, 1)
        XCTAssertEqual(receivedError?.domain, NSPOSIXErrorDomain)
        XCTAssertEqual(receivedError?.code, Int(ENOSPC))
    }

    private func testFileURL() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(testFileName)
            .appendingPathExtension("json")
    }
}
