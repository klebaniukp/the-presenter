/// A value of one element of one interface, as the HID callback gives it.
public struct KeyEvent: Equatable, Sendable {
    public let interface: UInt64
    public let usage: Usage
    public let value: Int
    public let ticks: UInt64

    public init(interface: UInt64, usage: Usage, value: Int, ticks: UInt64) {
        self.interface = interface
        self.usage = usage
        self.value = value
        self.ticks = ticks
    }
}

public enum Edge: String, Codable, Sendable { case down, up }

/// A key with the modifiers (usages E0 to E7) that were held when it went down.
public struct Chord: Hashable, Codable, Sendable {
    public let usage: Usage
    public let modifiers: Set<UInt32>

    public init(usage: Usage, modifiers: Set<UInt32> = []) {
        self.usage = usage
        self.modifiers = modifiers
    }
}

/// Turns raw values into key downs and ups. Modifiers and held keys are kept per interface, so a
/// modifier held on the laptop never enters a chord of the clicker.
public struct KeyDecoder: Sendable {
    /// Downs of a key that was already down.
    public private(set) var repeats = 0
    private var modifiers: [UInt64: Set<UInt32>] = [:]
    private var held: [UInt64: [Usage: Chord]] = [:]

    public init() {}

    /// Nil for a modifier, a repeat, an error code and an up without a down. An up has the chord of its
    /// down, also when the modifiers were released first.
    public mutating func decode(_ e: KeyEvent) -> (Chord, Edge)? {
        let isKeyboard = e.usage.page == Usage.keyboardPage
        // 0 to 3 are "none" and the error codes; 0xFFFFFFFF is the placeholder of an array field.
        if e.usage.id == 0xFFFF_FFFF || (isKeyboard && e.usage.id <= 3) { return nil }
        if isKeyboard, (0xE0...0xE7).contains(e.usage.id) {
            if e.value != 0 {
                modifiers[e.interface, default: []].insert(e.usage.id)
            } else {
                modifiers[e.interface]?.remove(e.usage.id)
            }
            return nil
        }
        guard e.value != 0 else {
            return held[e.interface]?.removeValue(forKey: e.usage).map { ($0, .up) }
        }
        guard held[e.interface]?[e.usage] == nil else {
            repeats += 1
            return nil
        }
        let chord = Chord(usage: e.usage, modifiers: modifiers[e.interface] ?? [])
        held[e.interface, default: [:]][e.usage] = chord
        return (chord, .down)
    }

    /// The interface is gone: forget its held keys and modifiers. Nothing fires.
    public mutating func removed(interface: UInt64) {
        modifiers[interface] = nil
        held[interface] = nil
    }
}

public enum Action: String, Codable, CaseIterable, Sendable { case next, previous, black, other }

private let keyboardSuggestions: [UInt32: Action] = [
    0x4E: .next, 0x4F: .next, 0x51: .next, 0x2C: .next, 0x28: .next,
    0x4B: .previous, 0x50: .previous, 0x52: .previous,
    0x05: .black, 0x37: .black,
    0x3E: .other, 0x29: .other, 0x2B: .other,
]

private let consumerSuggestions: [UInt32: Action] = [
    0xB5: .next, 0xE9: .next, 0x225: .next,
    0xB6: .previous, 0xEA: .previous, 0x224: .previous,
    0xCD: .other, 0x223: .other,
]

/// What a key usually means, whatever its modifiers. Only a hint while learning: the owner's press decides.
public func suggestion(for chord: Chord) -> Action? {
    switch chord.usage.page {
    case Usage.keyboardPage: keyboardSuggestions[chord.usage.id]
    case Usage.consumerPage: consumerSuggestions[chord.usage.id]
    default: nil
    }
}
