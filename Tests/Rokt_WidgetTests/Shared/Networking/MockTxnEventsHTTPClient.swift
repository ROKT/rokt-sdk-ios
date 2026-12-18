import Foundation
import XCTest
@testable import Rokt_Widget

final class MockTxnEventsHTTPClient: HTTPClientAdapter {
    enum Response {
        case success(status: Int, data: Data)
        case status(Int)
        case statusWithHeaders(Int, [String: String])
        case transport(Error)
    }

    struct CapturedBatch {
        let headers: RoktHTTPHeaders
        let body: RoktHTTPParameters
    }

    private let lock = NSLock()
    private var _results: [Response] = []
    private var _callCount = 0
    private var _capturedBatches: [CapturedBatch] = []
    private var _capturedEventCounts: [Int] = []
    private var _capturedRequestTimeouts: [TimeInterval?] = []
    private var _updateTimeoutCallCount = 0

    var results: [Response] {
        get { lock.withLock { _results } }
        set { lock.withLock { _results = newValue } }
    }
    var callCount: Int { lock.withLock { _callCount } }
    var capturedHeaders: [RoktHTTPHeaders] { lock.withLock { _capturedBatches.map(\.headers) } }
    // Number of events in each request body, in the order requests were made.
    var capturedEventCounts: [Int] { lock.withLock { _capturedEventCounts } }
    // Full request bodies, so tests can assert on per-event fields such as `session_id`.
    var capturedBodies: [RoktHTTPParameters] { lock.withLock { _capturedBatches.map(\.body) } }
    var capturedRequestTimeouts: [TimeInterval?] { lock.withLock { _capturedRequestTimeouts } }
    var updateTimeoutCallCount: Int { lock.withLock { _updateTimeoutCallCount } }

    func capturedBatchesSnapshot() -> [CapturedBatch] {
        lock.withLock { _capturedBatches }
    }

    func capturedEvent(
        withInstanceId instanceId: String
    ) -> (headers: RoktHTTPHeaders, event: [String: Any])? {
        for batch in capturedBatchesSnapshot() {
            guard let events = batch.body["events"] as? [[String: Any]],
                  let matching = events.first(where: { ($0["instance_id"] as? String) == instanceId }) else {
                continue
            }
            return (headers: batch.headers, event: matching)
        }
        return nil
    }

    func updateTimeout(timeout: Double) {
        lock.withLock { _updateTimeoutCallCount += 1 }
    }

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
        let response: Response = lock.withLock {
            _capturedBatches.append(CapturedBatch(headers: headers ?? [:], body: parameters ?? [:]))
            _capturedEventCounts.append((parameters?["events"] as? [Any])?.count ?? 0)
            _capturedRequestTimeouts.append(requestTimeout)
            let chosen = _results.isEmpty
                ? .success(status: 202, data: Data(#"{ "event_ids": ["event-1"] }"#.utf8))
                : _results[min(_callCount, _results.count - 1)]
            _callCount += 1
            return chosen
        }

        let url = URL(string: urlAddress) ?? URL(string: "https://apps.rokt.com")!
        let result: RoktHTTPRequestResult
        switch response {
        case .success(let status, let data):
            result = RoktHTTPRequestResult(
                httpURLResponse: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil),
                responseData: data,
                responseError: nil,
                jsonSerialisedResponseData: .success(NSNull())
            )
        case .status(let code):
            result = RoktHTTPRequestResult(
                httpURLResponse: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil),
                responseData: nil,
                responseError: nil,
                jsonSerialisedResponseData: .success(NSNull())
            )
        case .statusWithHeaders(let code, let headers):
            result = RoktHTTPRequestResult(
                httpURLResponse: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers),
                responseData: nil,
                responseError: nil,
                jsonSerialisedResponseData: .success(NSNull())
            )
        case .transport(let error):
            result = RoktHTTPRequestResult(
                httpURLResponse: nil,
                responseData: nil,
                responseError: error,
                jsonSerialisedResponseData: .failure(error)
            )
        }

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
