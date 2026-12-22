import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation

public enum FakeResponse: Sendable {
    /// A delay longer than the caller's timeout becomes a timeout, as with the real sender.
    case reply(AEValue, after: Duration = .zero)
    case timeOut
    case fail(AEFailure)
}

/// Stands in for an app in tests: records every event and answers from a closure, which may keep state.
public final class FakeSender: EventSending, @unchecked Sendable {
    private let lock = NSLock()
    private let respond: (AppleEvent) -> FakeResponse
    private var recorded: [AppleEvent] = []

    /// `respond` is called for one event at a time and must not send events itself.
    public init(_ respond: @escaping (AppleEvent) -> FakeResponse) {
        self.respond = respond
    }

    /// Every event received so far, in order, including those that failed.
    public var sent: [AppleEvent] { lock.withLock { recorded } }

    public func send(_ event: AppleEvent, timeout: Duration) throws(AEFailure) -> AEValue {
        let response = lock.withLock {
            recorded.append(event)
            return respond(event)
        }
        switch response {
        case .reply(let value, let delay) where delay <= timeout:
            if delay > .zero { Thread.sleep(forTimeInterval: delay.seconds) }
            return value
        case .reply, .timeOut:
            Thread.sleep(forTimeInterval: timeout.seconds)
            throw AEFailure(code: -1712)
        case .fail(let failure):
            throw failure
        }
    }
}
