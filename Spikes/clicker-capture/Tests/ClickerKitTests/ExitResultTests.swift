import Testing

@testable import ClickerKit

struct ExitCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var fired: Exit? = .time
    var endedOtherwise = false
    var seenAtStart = true
    var stillThere = false
    let expected: Bool?
}

@Test(arguments: [
    ExitCase(testDescription: "the named exit, nothing left", expected: true),
    ExitCase(testDescription: "something left", stillThere: true, expected: false),
    ExitCase(testDescription: "another exit", fired: .stuck, expected: false),
    ExitCase(testDescription: "no exit logged", fired: nil, expected: false),
    ExitCase(testDescription: "not seen at the start", seenAtStart: false, expected: nil),
    ExitCase(testDescription: "not seen, and another exit", fired: .stuck, seenAtStart: false, expected: nil),
    ExitCase(testDescription: "ended for another reason", fired: nil, endedOtherwise: true, expected: nil),
    ExitCase(testDescription: "ended otherwise although the exit fired", endedOtherwise: true, expected: nil),
])
func theExitResult(_ test: ExitCase) {
    let result = exitResult(
        expected: .time, fired: test.fired, endedOtherwise: test.endedOtherwise, seenAtStart: test.seenAtStart,
        stillThere: test.stillThere)
    #expect(result == test.expected)
}
