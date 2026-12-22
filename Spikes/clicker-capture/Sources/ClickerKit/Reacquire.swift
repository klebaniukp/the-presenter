// Seizing again after the clicker was gone: held → lost → found → held.

/// Where a seize stands.
public enum Reacquire: Equatable, Sendable {
    case held
    /// Waiting for the clicker. `failures` counts the opens that failed since it was held.
    case lost(failures: Int)
    /// The guard allowed it; the open is being tried.
    case found(failures: Int)
    /// Given up. Nothing more is opened in this run.
    case notReseized

    static let attempts = 5
    static let retryDelayMs = 200
}

/// What happened.
public enum Arrival: Sendable {
    /// A captured interface left the registry.
    case removed
    /// The registry has the clicker, or may have it: after an arrival, and again for each retry. `all`
    /// is read anew each time. `confirmed` is the shape of the interface that was pressed.
    case arrived(profile: Profile, all: [Interface], proof: GroupKey?, confirmed: InterfaceShape)
    /// Every interface of the step was opened.
    case opened
    /// One was not. The caller has closed the others.
    case openFailed
}

/// The new state, and what to do now.
public struct ReacquireStep: Equatable, Sendable {
    public let state: Reacquire
    /// Interfaces to open exclusively now. Only a guard that has just passed fills it.
    public let open: [Interface]
    /// Set: feed `arrived` again after this many milliseconds, with a fresh reading of the registry.
    public let retryAfterMs: Int?
    /// Why the guard refused what arrived.
    public let refusal: Refusal?

    init(_ state: Reacquire, open: [Interface] = [], retryAfterMs: Int? = nil, refusal: Refusal? = nil) {
        self.state = state
        self.open = open
        self.retryAfterMs = retryAfterMs
        self.refusal = refusal
    }
}

/// The guard runs before every open, also before a retry. A refusal keeps waiting: the time limit of
/// the run ends the wait.
public func reacquire(_ state: Reacquire, _ event: Arrival) -> ReacquireStep {
    switch (state, event) {
    case (.held, .removed):
        return ReacquireStep(.lost(failures: 0))
    case (.found(let failures), .removed):
        return ReacquireStep(.lost(failures: failures))
    case (.lost(let failures), .arrived(let profile, let all, let proof, let shape)):
        do throws(Refusal) {
            let open = try mayCapture(profile: profile, all: all, proof: proof, confirmed: .returned(shape))
            return ReacquireStep(.found(failures: failures), open: open)
        } catch {
            return ReacquireStep(state, refusal: error)
        }
    case (.found, .opened):
        return ReacquireStep(.held)
    case (.found(let failures), .openFailed):
        guard failures + 1 < Reacquire.attempts else { return ReacquireStep(.notReseized) }
        return ReacquireStep(.lost(failures: failures + 1), retryAfterMs: Reacquire.retryDelayMs)
    default:
        return ReacquireStep(state)
    }
}
