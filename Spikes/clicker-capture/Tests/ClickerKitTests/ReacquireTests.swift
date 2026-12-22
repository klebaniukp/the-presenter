import Testing

@testable import ClickerKit

private func arrived(
    _ all: [Interface] = [interface(7), laptop], proof: GroupKey? = laptopKey, senders: [Interface] = [clicker],
    confirmed: Interface = clicker
) -> Arrival {
    .arrived(
        profile: profile(senders: senders), all: all, proof: proof, confirmed: InterfaceShape(of: confirmed))
}

private func after(_ events: [Arrival]) -> ReacquireStep {
    events.reduce(ReacquireStep(.held)) { step, event in reacquire(step.state, event) }
}

@Test func aClickerThatReturnsIsHeldAgain() {
    let lost = after([.removed])
    #expect(lost == ReacquireStep(.lost(failures: 0)))
    let found = reacquire(lost.state, arrived())
    #expect(found.state == .found(failures: 0))
    #expect(found.open.map(\.registryID) == [7])
    #expect(found.retryAfterMs == nil && found.refusal == nil)
    #expect(reacquire(found.state, .opened) == ReacquireStep(.held))
}

@Test func twoClickersOnReturnAreAmbiguousAndNothingIsOpened() {
    let step = after([.removed, arrived([interface(7), interface(8, location: 2), laptop])])
    #expect(step == ReacquireStep(.lost(failures: 0), refusal: .ambiguous))
}

@Test(arguments: [
    (arrived([interface(7, builtIn: true), laptop]), Refusal.builtIn),
    (arrived(proof: nil), .noKeyboardProof),
    (arrived([interface(7)]), .noKeyboardProof),
    (arrived(proof: clickerKey), .isYourKeyboard),
    (arrived(confirmed: consumerInterface()), .notConfirmed),
    (arrived([laptop]), .interfaceMissing),
    (arrived([interface(7, heldByOther: true), laptop]), .heldByOther),
    (arrived([interface(7), interface(8), laptop]), .interfaceUnclear),
])
func theGuardRunsAgainOnReturn(event: Arrival, refusal: Refusal) {
    let step = after([.removed, event])
    #expect(step == ReacquireStep(.lost(failures: 0), refusal: refusal))
    // It keeps waiting: the right arrival still works.
    #expect(reacquire(step.state, arrived()).state == .found(failures: 0))
}

@Test func aSecondInterfaceThatComesLaterIsWaitedFor() {
    let senders = [clicker, consumerInterface()]
    let first = after([.removed, arrived(senders: senders)])
    #expect(first == ReacquireStep(.lost(failures: 0), refusal: .interfaceMissing))
    let both = reacquire(first.state, arrived([consumerInterface(8), interface(7), laptop], senders: senders))
    #expect(both.open.map(\.registryID) == [7, 8])
}

@Test func fiveFailedOpensGiveUp() {
    var step = after([.removed])
    for attempt in 1...4 {
        step = reacquire(step.state, arrived())
        #expect(step.open.count == 1)
        step = reacquire(step.state, .openFailed)
        #expect(step == ReacquireStep(.lost(failures: attempt), retryAfterMs: 200))
    }
    step = reacquire(step.state, arrived())
    #expect(step.state == .found(failures: 4))
    #expect(step.open.count == 1)
    step = reacquire(step.state, .openFailed)
    #expect(step == ReacquireStep(.notReseized))
}

@Test(arguments: [arrived(), .removed, .opened, .openFailed])
func givingUpIsFinal(event: Arrival) {
    #expect(reacquire(.notReseized, event) == ReacquireStep(.notReseized))
}

@Test func failuresAreCountedAfreshAfterEachHold() {
    let step = after([.removed, arrived(), .openFailed, arrived(), .opened, .removed])
    #expect(step == ReacquireStep(.lost(failures: 0)))
}

@Test func removalWhileOpeningWaitsAgain() {
    let step = after([.removed, arrived(), .openFailed, arrived(), .removed])
    #expect(step == ReacquireStep(.lost(failures: 1)))
}

@Test(arguments: [
    (Reacquire.held, arrived()), (.held, .opened), (.held, .openFailed), (.lost(failures: 2), .removed),
    (.lost(failures: 2), .opened), (.lost(failures: 2), .openFailed), (.found(failures: 2), arrived()),
])
func otherEventsChangeNothing(state: Reacquire, event: Arrival) {
    #expect(reacquire(state, event) == ReacquireStep(state))
}

/// The registry is judged again before each retry: what was fine for the first open may not be now.
@Test(arguments: 1...4)
func theGuardIsAskedBeforeEveryRetry(failures: Int) {
    var step = after([.removed])
    for _ in 0..<failures {
        step = reacquire(reacquire(step.state, arrived()).state, .openFailed)
    }
    let refused = reacquire(step.state, arrived([interface(7, heldByOther: true), laptop]))
    #expect(refused == ReacquireStep(.lost(failures: failures), refusal: .heldByOther))
}
