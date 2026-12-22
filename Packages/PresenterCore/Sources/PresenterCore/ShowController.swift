public protocol ShowEffectHandler: AnyObject {
    /// Must return at once and never block. May call `ShowController.send` synchronously.
    func handle(_ effect: ShowEffect, state: ShowState)
}

/// Owns the state. Not thread-safe by design: the app keeps it on one actor.
public final class ShowController {
    public private(set) var state: ShowState
    private let handler: any ShowEffectHandler
    private var pending: [ShowEvent] = []
    private var isDraining = false

    public init(state: ShowState, handler: any ShowEffectHandler) {
        self.state = state
        self.handler = handler
    }

    /// Events sent while effects are running are applied afterwards, in order.
    public func send(_ event: ShowEvent) {
        pending.append(event)
        guard !isDraining else { return }
        isDraining = true
        defer { isDraining = false }
        while !pending.isEmpty {
            let step = ShowReducer.reduce(state, pending.removeFirst())
            state = step.state
            for effect in step.effects { handler.handle(effect, state: step.state) }
        }
    }
}
