import XCTest
import Nimble
@testable import Rokt_Widget

class UnitTests: XCTestCase {

    private var previousPendingEventStore: TxnPendingEventStoring?

    override func setUp() {
        super.setUp()
        previousPendingEventStore = Rokt.shared.roktImplementation.txnPendingEventStore
        Rokt.shared.roktImplementation.txnPendingEventStore = TxnPendingEventStore(fileURL: nil)
        Rokt.shared.roktImplementation.isInitialized = false
        stubInit()
        Rokt.initWith(roktTagId: "123123123")
        expect(Rokt.shared.roktImplementation.isInitialized).toEventually(beTrue(), timeout: .seconds(5))
    }

    override func tearDown() {
        if let store = previousPendingEventStore {
            Rokt.shared.roktImplementation.txnPendingEventStore = store
            previousPendingEventStore = nil
        }
        super.tearDown()
    }

    func testInit() {
        expect(Rokt.shared).to(beAKindOf(Rokt.self))
    }

    func testExpectEventuallyRecordedFailsOnDuplicateInSecondAsyncPost() {
        var events: [EventModel] = []
        stubDiagnostics()
        stubEvents { event in
            events.append(event)
        }
        defer {
            Rokt.shared.roktImplementation.makeTxnEventServiceOverride = nil
            EventDeliveryFence.shared.reset()
        }

        let expected = EventModel(
            eventType: "SignalImpression",
            parentGuid: "00000000-0000-4000-8000-000000000001",
            pageInstanceGuid: "00000000-0000-4000-8000-000000000002"
        )
        let txnEvent = TxnEvent(
            eventType: "impression",
            instanceId: "instance-1",
            timestamp: 1_700_000_000_000,
            data: [
                "parent_id": .string(expected.parentGuid),
                "page_instance_guid": .string(expected.pageInstanceGuid ?? "")
            ]
        )

        Rokt.shared.roktImplementation.dispatchTxnEvents([txnEvent])
        expect(events.filter { $0 == expected }.count).toEventually(equal(1), timeout: .seconds(5))
        expect(EventDeliveryFence.shared.isIdle).toEventually(beTrue(), timeout: .seconds(5))

        stubEvents(delay: .milliseconds(300)) { event in
            events.append(event)
        }
        Rokt.shared.roktImplementation.dispatchTxnEvents([txnEvent])

        XCTExpectFailure("Duplicate delivered in a second async POST fails expectEventuallyRecorded") {
            expectEventuallyRecorded([expected], in: events, timeout: .seconds(5))
        }
        expect(events.filter { $0 == expected }.count).to(equal(2))
    }

}
