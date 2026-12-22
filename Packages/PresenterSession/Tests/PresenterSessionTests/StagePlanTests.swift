import Foundation
import PresenterCore
import Testing
@testable import PresenterSession

struct PlanCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let state: ShowState? // at the last save; nil: no saved show
    let start: OperatorCommand?
    var isBlack = false

    private static let armed = Show.fixture.with { $0.isSituationalArmed = true }
    private static let noLoop = Show.fixture.with { $0.loop = nil }
    private static let onlyDecks = Show(queue: [.A, .B])
    private static let armedWithoutItem = Show.fixture.with { $0.situational = nil; $0.isSituationalArmed = true }

    static let all = [
        PlanCase("no show", nil, nil),
        PlanCase("empty show", ShowState(show: Show()), nil),
        PlanCase("nothing on", ShowState(show: .fixture), .goLoop),
        PlanCase("nothing on, armed", ShowState(show: armed), .goLoop),
        PlanCase("nothing on, no loop", ShowState(show: noLoop), nil),

        PlanCase("loop", .after([.command(.goLoop), nil]), .goLoop),
        PlanCase("loop, armed", .after([.command(.goLoop), nil], in: armed), .goLoop),
        PlanCase("loop, taken out of the show", .after([.command(.goLoop), nil, .showEdited(noLoop)]), nil),
        PlanCase("loop starting", .after([.command(.goLoop)]), nil),
        PlanCase("loop starting, armed", .after([.command(.goLoop)], in: armed), nil),

        PlanCase("situational", .after([.command(.goSituational), nil]), .goSituational),
        PlanCase("situational, taken out", .after([.command(.goSituational), nil, .showEdited(armedWithoutItem)]), .goLoop),
        PlanCase("situational, both taken out", .after([.command(.goSituational), nil, .showEdited(onlyDecks)]), nil),
        PlanCase("situational starting", .after([.command(.goSituational)]), .goLoop),
        PlanCase("situational starting, armed", .after([.command(.goSituational)], in: armed), .goLoop),
        PlanCase("situational starting, no loop", .after([.command(.goSituational)], in: noLoop), nil),

        PlanCase("deck", .deckAtThree(), .goLoop),
        PlanCase("deck, armed", .deckAtThree(in: armed), .goSituational),
        PlanCase("deck, armed without an item", .deckAtThree(in: armedWithoutItem), .goLoop),
        PlanCase("deck, no loop, not armed", .deckAtThree(in: noLoop), nil),
        PlanCase("deck starting", .after([.command(.goNextInQueue)]), .goLoop),
        PlanCase("deck starting, armed", .after([.command(.goNextInQueue)], in: armed), .goSituational),

        PlanCase("loop under black", .after([.command(.goLoop), nil, .input(.black)]), .goLoop, isBlack: true),
        PlanCase("situational under black", .after([.command(.goSituational), nil, .input(.black)]), .goSituational, isBlack: true),
        PlanCase("deck under black", .after([.command(.goNextInQueue), nil, .input(.black)]), .goLoop, isBlack: true),
        PlanCase("loop starting under black", .after([.command(.goLoop), .input(.black)]), nil),
        PlanCase("deck frozen", .after([.command(.goNextInQueue), nil, .command(.freeze)]), .goLoop),
    ]

    init(_ name: String, _ state: ShowState?, _ start: OperatorCommand?, isBlack: Bool = false) {
        testDescription = name; self.state = state; self.start = start; self.isBlack = isBlack
    }
}

@Test(arguments: PlanCase.all) func stagePlan(_ row: PlanCase) throws {
    let restored = try row.state.map { try ShowSnapshot.decode(ShowSnapshot.encode($0, savedAt: Date())) }
    let plan = StagePlan(after: restored)
    #expect(plan.start == row.start)
    #expect(plan.isBlack == row.isBlack)
    let start = row.start.map { [ShowEvent.command($0)] } ?? []
    #expect(plan.events == start + (row.isBlack ? [.input(.black)] : []))
}
