import Foundation
internal import RoktUXHelper

private let eventDelay: Double = 0.25
private let eventQueueLabel = "EventsAccessQueue"

class EventQueue: NSObject {
    private static let queue = DispatchQueue(label: eventQueueLabel)
    private static var pendingWorkItem: DispatchWorkItem?
    private static var generation: UInt64 = 0
    private static var events = [EventRequest]()
    private static var callback: (([EventRequest]) -> Void)?

    static func call(event: EventRequest, callback: @escaping (([EventRequest]) -> Void)) {
        queue.sync {
            events.append(event)
            self.callback = callback
            pendingWorkItem?.cancel()
            generation &+= 1
            let scheduledGeneration = generation
            let workItem = DispatchWorkItem {
                EventQueue.fireOnQueue(expectedGeneration: scheduledGeneration)
            }
            pendingWorkItem = workItem
            queue.asyncAfter(deadline: .now() + eventDelay, execute: workItem)
        }
    }

    // Must run on `queue`. Invokes `callback` while still serialized on `queue` so a
    // concurrent `flush()` (e.g. during `clearSession`) waits until an in-flight debounce
    // callback has finished capturing session state before returning.
    private static func fireOnQueue(expectedGeneration: UInt64) {
        guard generation == expectedGeneration, !events.isEmpty else { return }
        let drainedEvents = events
        let drainedCallback = callback
        events = []
        callback = nil
        pendingWorkItem = nil
        drainedCallback?(drainedEvents)
    }

    /// Drains the buffer immediately, cancelling the pending debounce timer. A no-op when the
    /// buffer is empty. Used to flush queued events when the app backgrounds so they are not
    /// lost inside the debounce window (analog of web's pagehide/visibilitychange flush).
    static func flush() {
        queue.sync {
            pendingWorkItem?.cancel()
            pendingWorkItem = nil
            generation &+= 1
            guard !events.isEmpty else { return }
            let drainedEvents = events
            let drainedCallback = callback
            events = []
            callback = nil
            drainedCallback?(drainedEvents)
        }
    }
}
