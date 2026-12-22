import Testing

@testable import ClickerKit

private func event(_ usage: Usage, _ value: Int, interface: UInt64 = 1) -> KeyEvent {
    KeyEvent(interface: interface, usage: usage, value: value, ticks: 0)
}

/// What each event gave, as `down 4e` with modifiers appended, or `-`.
private func decoded(_ events: [KeyEvent], with decoder: inout KeyDecoder) -> [String] {
    events.map { event in
        guard let (chord, edge) = decoder.decode(event) else { return "-" }
        let modifiers = chord.modifiers.sorted().map { "+" + String($0, radix: 16) }.joined()
        return "\(edge.rawValue) \(String(chord.usage.id, radix: 16))\(modifiers)"
    }
}

struct DecoderCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let events: [KeyEvent]
    let expected: [String]
    var repeats = 0
}

@Test(arguments: [
    DecoderCase(
        testDescription: "down and up", events: [event(key(0x4E), 1), event(key(0x4E), 0)],
        expected: ["down 4e", "up 4e"]),
    DecoderCase(
        testDescription: "any non-zero value is down", events: [event(key(0x4E), -1), event(key(0x4E), 0)],
        expected: ["down 4e", "up 4e"]),
    DecoderCase(
        testDescription: "a second down is a repeat",
        events: [event(key(0x4E), 1), event(key(0x4E), 1), event(key(0x4E), 0), event(key(0x4E), 1)],
        expected: ["down 4e", "-", "up 4e", "down 4e"], repeats: 1),
    DecoderCase(
        testDescription: "up without down", events: [event(key(0x4E), 0)], expected: ["-"]),
    DecoderCase(
        testDescription: "a modifier is part of the chord, also at release",
        events: [event(key(0xE1), 1), event(key(0x3E), 1), event(key(0xE1), 0), event(key(0x3E), 0)],
        expected: ["-", "down 3e+e1", "-", "up 3e+e1"]),
    DecoderCase(
        testDescription: "the first and last modifier",
        events: [event(key(0xE0), 1), event(key(0xE7), 1), event(key(0x05), 1)],
        expected: ["-", "-", "down 5+e0+e7"]),
    DecoderCase(
        testDescription: "a released modifier is gone",
        events: [event(key(0xE1), 1), event(key(0xE1), 0), event(key(0x05), 1)], expected: ["-", "-", "down 5"]),
    DecoderCase(
        testDescription: "a modifier of another interface does not count",
        events: [event(key(0xE1), 1, interface: 2), event(key(0x4E), 1)], expected: ["-", "down 4e"]),
    DecoderCase(
        testDescription: "none and error codes",
        events: (0...3).map { event(key($0), 1) } + [event(key(4), 1)],
        expected: ["-", "-", "-", "-", "down 4"]),
    DecoderCase(
        testDescription: "array placeholder",
        events: [event(key(0xFFFF_FFFF), 1), event(consumer(0xFFFF_FFFF), 1)], expected: ["-", "-"]),
    DecoderCase(
        testDescription: "consumer keys",
        events: [event(consumer(0xB5), 1), event(consumer(0xB5), 0), event(consumer(0x225), 1)],
        expected: ["down b5", "up b5", "down 225"]),
    DecoderCase(
        testDescription: "consumer usages 1 to 3 and E0 are keys",
        events: [event(consumer(2), 1), event(consumer(0xE0), 1)], expected: ["down 2", "down e0"]),
])
func decoding(_ test: DecoderCase) {
    var decoder = KeyDecoder()
    #expect(decoded(test.events, with: &decoder) == test.expected)
    #expect(decoder.repeats == test.repeats)
}

@Test func unpluggingWhileHeldClearsKeysAndModifiersWithoutAnAction() {
    var decoder = KeyDecoder()
    _ = decoded([event(key(0xE1), 1), event(key(0x4E), 1), event(key(0x4B), 1, interface: 2)], with: &decoder)
    decoder.removed(interface: 1)
    #expect(
        decoded([event(key(0x4E), 0), event(key(0x4E), 1), event(key(0x4B), 0, interface: 2)], with: &decoder)
            == ["-", "down 4e", "up 4b"])
    #expect(decoder.repeats == 0)
}

@Test(arguments: [
    (Action.next, [key(0x4E), key(0x4F), key(0x51), key(0x2C), key(0x28)]),
    (.previous, [key(0x4B), key(0x50), key(0x52)]),
    (.black, [key(0x05), key(0x37)]),
    (.other, [key(0x3E), key(0x29), key(0x2B)]),
    (.next, [consumer(0xB5), consumer(0xE9), consumer(0x225)]),
    (.previous, [consumer(0xB6), consumer(0xEA), consumer(0x224)]),
    (.other, [consumer(0xCD), consumer(0x223)]),
])
func suggestions(action: Action, usages: [Usage]) {
    for usage in usages {
        #expect(suggestion(for: Chord(usage: usage)) == action)
    }
}

@Test(arguments: [key(0x04), consumer(0x30), Usage(page: 0x09, id: 1), consumer(0x4E)])
func noSuggestionForOtherKeys(usage: Usage) {
    #expect(suggestion(for: Chord(usage: usage)) == nil)
}
