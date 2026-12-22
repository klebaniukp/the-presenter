import Foundation
import Testing

@testable import ClickerKit

private func thrice(_ chords: Chord..., from interface: UInt64 = 1) -> [Press] {
    (0..<3).flatMap { _ in chords.map { Press(interface: interface, chord: $0) } }
}

private let devices = [clicker, laptop]
private let twoInterfaces = [clicker, consumerInterface(), laptop]
private let buttons: [Action: [Press]] = [
    .next: thrice(pageDown), .previous: thrice(pageUp), .black: thrice(blackKey),
]
private let trackNext = Chord(usage: consumer(0xB5))

private func learned(
    _ presses: [Action: [Press]], hold: [Press] = [], all: [Interface] = devices, proof: GroupKey = laptopKey
) -> Result<Profile, LearnProblem> {
    Result { () throws(LearnProblem) -> Profile in
        try learn(presses, hold: hold, proof: proof, all: all, alias: "C1")
    }
}

private func shapes(_ interfaces: Interface...) -> Set<InterfaceShape> {
    Set(interfaces.map(InterfaceShape.init))
}

@Test func threeButtonsGiveAProfile() throws {
    let result = try learned(buttons).get()
    #expect(result.alias == "C1")
    #expect(result.vendor == 0x1111 && result.product == 0x2222 && result.transport == "USB")
    #expect(result.mapping == mapping)
    #expect(result.holdNext.isEmpty)
    #expect(result.senders == shapes(clicker))
}

@Test func onlyTheInterfacesThatSentAPressAreSenders() throws {
    #expect(try learned(buttons, all: twoInterfaces).get().senders == shapes(clicker))
    let both = try learned([.next: thrice(pageDown), .previous: thrice(trackNext, from: 2)], all: twoInterfaces).get()
    #expect(both.senders == shapes(clicker, consumerInterface()))
}

@Test func aSkippedButtonIsLeftOut() throws {
    let result = try learned([.next: thrice(pageDown), .previous: thrice(pageUp)]).get()
    #expect(result.mapping == [pageDown: .next, pageUp: .previous])
}

@Test func anAlternatingButtonGetsAllItsChords() throws {
    let result = try learned([.next: thrice(pageDown), .black: thrice(f5Key, escapeKey)]).get()
    #expect(result.mapping == [pageDown: .next, f5Key: .black, escapeKey: .black])
}

@Test func aModifierMakesAnotherChord() throws {
    let shifted = Chord(usage: pageDown.usage, modifiers: [0xE1])
    let result = try learned([.next: thrice(pageDown), .previous: thrice(shifted)]).get()
    #expect(result.mapping == [pageDown: .next, shifted: .previous])
}

struct HoldCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let held: [Press]
    let holdNext: [Chord]
    let meaning: [Chord: Action]
}

@Test(arguments: [
    HoldCase(testDescription: "a new chord", held: thrice(f5Key), holdNext: [f5Key], meaning: [f5Key: .other]),
    HoldCase(testDescription: "Next's own chord", held: thrice(pageDown), holdNext: [], meaning: [:]),
    HoldCase(
        testDescription: "Previous's chord stays Previous", held: thrice(pageUp), holdNext: [pageUp], meaning: [:]),
    HoldCase(testDescription: "Black's chord stays Black", held: thrice(blackKey), holdNext: [blackKey], meaning: [:]),
    HoldCase(
        testDescription: "Next's chord, then two others", held: thrice(pageDown, f5Key, escapeKey),
        holdNext: [f5Key, escapeKey], meaning: [f5Key: .other, escapeKey: .other]),
    HoldCase(testDescription: "the laptop is ignored", held: thrice(f5Key, from: 100), holdNext: [], meaning: [:]),
])
func holdingNext(_ test: HoldCase) throws {
    let result = try learned(buttons, hold: test.held).get()
    #expect(result.holdNext == test.holdNext)
    #expect(result.mapping == mapping.merging(test.meaning) { _, new in new })
}

@Test(arguments: [thrice(trackNext, from: 2), thrice(pageDown, from: 2)])
func holdingNextFromAnotherInterfaceMakesItASender(held: [Press]) throws {
    let result = try learned(buttons, hold: held, all: twoInterfaces).get()
    #expect(result.senders == shapes(clicker, consumerInterface()))
}

@Test func theProvenKeyboardsPressesAreIgnored() throws {
    var presses = buttons
    presses[.next] = thrice(escapeKey, from: 100) + thrice(pageDown)
    let result = try learned(presses).get()
    #expect(result.mapping == mapping)
    #expect(result.senders == shapes(clicker))
}

@Test func aBuiltInKeyboardWithoutATransportProves() throws {
    let keyboard = interface(100, vendor: 1, location: nil, transport: nil, builtIn: true)
    let result = learned(buttons, all: [clicker, keyboard], proof: GroupKey(of: keyboard))
    #expect(try result.get().mapping == mapping)
}

@Test func aMouseThatSentNothingIsNoProblem() throws {
    let result = try learned(buttons, all: [clicker, interface(4, primary: mousePrimary), laptop]).get()
    #expect(result.senders == shapes(clicker))
}

struct ProblemCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var presses = buttons
    var hold: [Press] = []
    var all: [Interface] = devices
    var proof = laptopKey
    let expected: LearnProblem
}

private let mouseButton = Chord(usage: Usage(page: 0x09, id: 1))
private let elsewhere = [clicker, interface(2, location: 2), laptop]

@Test(arguments: [
    ProblemCase(testDescription: "no presses", presses: [:], expected: .nothingPressed),
    ProblemCase(testDescription: "empty lists", presses: [.next: [], .black: []], expected: .nothingPressed),
    ProblemCase(testDescription: "only held", presses: [:], hold: thrice(f5Key), expected: .nothingPressed),
    ProblemCase(
        testDescription: "only the proven keyboard",
        presses: [.next: thrice(pageDown, from: 100)], expected: .refused(.isYourKeyboard)),
    ProblemCase(
        testDescription: "a receiver shared with the proven keyboard", proof: clickerKey,
        expected: .refused(.isYourKeyboard)),
    ProblemCase(
        testDescription: "two devices", presses: [.next: thrice(pageDown), .previous: thrice(pageUp, from: 2)],
        all: elsewhere, expected: .twoDevices),
    ProblemCase(
        testDescription: "two devices on one button",
        presses: [.next: thrice(pageDown) + thrice(pageDown, from: 2)], all: elsewhere, expected: .twoDevices),
    ProblemCase(testDescription: "held on another device", hold: thrice(f5Key, from: 2), all: elsewhere,
        expected: .twoDevices),
    ProblemCase(
        testDescription: "Next and Previous send the same",
        presses: [.next: thrice(pageDown), .previous: thrice(pageDown)], expected: .sameKey(.next, .previous)),
    ProblemCase(
        testDescription: "Previous and Black share one of two chords",
        presses: [.next: thrice(pageDown), .previous: thrice(escapeKey), .black: thrice(f5Key, escapeKey)],
        expected: .sameKey(.previous, .black)),
    ProblemCase(
        testDescription: "a press from an unknown interface", presses: [.next: thrice(pageDown, from: 7)],
        expected: .refused(.interfaceMissing)),
    ProblemCase(testDescription: "held from an unknown interface", hold: thrice(f5Key, from: 7),
        expected: .refused(.interfaceMissing)),
    ProblemCase(
        testDescription: "two interfaces with the sender's shape", all: [clicker, interface(2), laptop],
        expected: .refused(.interfaceUnclear)),
    ProblemCase(
        testDescription: "two identical clickers without a location",
        presses: [.next: thrice(pageDown)], all: [interface(1, location: nil), interface(2, location: nil), laptop],
        expected: .refused(.interfaceUnclear)),
    ProblemCase(
        testDescription: "no proven keyboard", all: [clicker], expected: .refused(.noKeyboardProof)),
    ProblemCase(
        testDescription: "a virtual proof", all: [clicker, interface(100, vendor: 5, transport: "Virtual")],
        proof: GroupKey(of: interface(100, vendor: 5, transport: "Virtual")), expected: .refused(.virtualKeyboard)),
    ProblemCase(
        testDescription: "a proof without a transport",
        all: [clicker, interface(100, vendor: 5, transport: nil)],
        proof: GroupKey(of: interface(100, vendor: 5, transport: nil)), expected: .refused(.virtualKeyboard)),
    ProblemCase(
        testDescription: "built in", all: [clicker, interface(2, builtIn: true), laptop],
        expected: .refused(.builtIn)),
    ProblemCase(
        testDescription: "virtual", all: [interface(1, transport: "Virtual"), laptop],
        expected: .refused(.transport)),
    ProblemCase(
        testDescription: "touchpad", all: [interface(1, primary: touchPadUsage), laptop],
        expected: .refused(.touchpad)),
    ProblemCase(
        testDescription: "a press from a mouse interface", all: [interface(1, primary: mousePrimary), laptop],
        expected: .refused(.pointerOnly)),
    ProblemCase(
        testDescription: "a mouse button", presses: [.next: thrice(mouseButton)], expected: .refused(.pointerOnly)),
])
func learningProblems(_ test: ProblemCase) {
    switch learned(test.presses, hold: test.hold, all: test.all, proof: test.proof) {
    case .success: Issue.record("learned")
    case .failure(let problem): #expect(problem == test.expected)
    }
}

private let stored = Profile(
    alias: "C2", vendor: nil, product: 5, transport: "Bluetooth",
    mapping: [pageDown: .next, Chord(usage: consumer(0xB6), modifiers: [0xE1, 0xE0]): .previous],
    holdNext: [f5Key], senders: [InterfaceShape(of: clicker), InterfaceShape(of: consumerInterface())])

@Test func theProfileSurvivesARoundTrip() throws {
    let data = try JSONEncoder().encode(stored)
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let pairs = try #require(object["mapping"] as? [[String: Any]])
    #expect(pairs.count == 2)
    #expect(pairs.map { $0["action"] as? String } == ["next", "previous"])

    let read = try Profile.read(data)
    #expect(read.alias == "C2" && read.vendor == nil && read.product == 5 && read.transport == "Bluetooth")
    #expect(read.mapping == stored.mapping)
    #expect(read.holdNext == [f5Key])
    #expect(read.senders == stored.senders)
}

/// The stored profile with one key changed; nil removes it.
private func changed(_ key: String, to value: Any?) throws -> Data {
    let data = try JSONEncoder().encode(stored)
    var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    object[key] = value
    return try JSONSerialization.data(withJSONObject: object)
}

@Test func aFileWithoutInterfacesMeansLearnAgain() throws {
    // As it was stored before the shape had a descriptor.
    let old: [Any] = [["primary": ["page": 1, "id": 6], "usages": [["page": 1, "id": 6]], "elements": [Any]()]]
    #expect(throws: ProfileProblem.learnAgain) { try Profile.read(changed("senders", to: old)) }
    for data in [try changed("senders", to: nil), try changed("senders", to: [Any]()), Data("{".utf8), Data()] {
        #expect(throws: ProfileProblem.learnAgain) { try Profile.read(data) }
    }
}

@Test func aFileOverTheSizeLimitIsNotDecoded() throws {
    let data = try JSONEncoder().encode(stored)
    let padding = Data(repeating: UInt8(ascii: " "), count: Profile.maximumBytes - data.count)
    #expect(Profile.maximumBytes == 65536)
    #expect(try Profile.read(data + padding).alias == "C2")
    #expect(throws: ProfileProblem.tooLarge) { try Profile.read(data + padding + Data(" ".utf8)) }
}
