import Foundation

/// What was learned about one clicker. Stored as `runs/<alias>.json`; no serial number or address.
public struct Profile: Codable, Sendable {
    public let alias: String
    public let vendor, product: Int?
    public let transport: String?
    public let mapping: [Chord: Action]
    /// Chords sent by holding Next that are not Next's own.
    public let holdNext: [Chord]
    /// Every interface that sent a press. Never empty.
    public let senders: Set<InterfaceShape>

    public init(
        alias: String, vendor: Int?, product: Int?, transport: String?, mapping: [Chord: Action],
        holdNext: [Chord] = [], senders: Set<InterfaceShape>
    ) {
        self.alias = alias
        self.vendor = vendor
        self.product = product
        self.transport = transport
        self.mapping = mapping
        self.holdNext = holdNext
        self.senders = senders
    }

    private enum CodingKeys: String, CodingKey { case alias, vendor, product, transport, mapping, holdNext, senders }

    private struct Pair: Codable {
        let chord: Chord
        let action: Action
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let pairs = try values.decode([Pair].self, forKey: .mapping)
        let senders = try values.decode(Set<InterfaceShape>.self, forKey: .senders)
        guard !senders.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .senders, in: values, debugDescription: "no interface")
        }
        self.init(
            alias: try values.decode(String.self, forKey: .alias),
            vendor: try values.decodeIfPresent(Int.self, forKey: .vendor),
            product: try values.decodeIfPresent(Int.self, forKey: .product),
            transport: try values.decodeIfPresent(String.self, forKey: .transport),
            mapping: Dictionary(pairs.map { ($0.chord, $0.action) }, uniquingKeysWith: { first, _ in first }),
            holdNext: try values.decode([Chord].self, forKey: .holdNext), senders: senders)
    }

    /// `mapping` is an array of pairs, in the order of the usages.
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(alias, forKey: .alias)
        try values.encodeIfPresent(vendor, forKey: .vendor)
        try values.encodeIfPresent(product, forKey: .product)
        try values.encodeIfPresent(transport, forKey: .transport)
        let pairs = mapping.map { Pair(chord: $0.key, action: $0.value) }.sorted {
            let (a, b) = ($0.chord, $1.chord)
            if a.usage != b.usage { return (a.usage.page, a.usage.id) < (b.usage.page, b.usage.id) }
            return a.modifiers.sorted().lexicographicallyPrecedes(b.modifiers.sorted())
        }
        try values.encode(pairs, forKey: .mapping)
        try values.encode(holdNext, forKey: .holdNext)
        try values.encode(senders, forKey: .senders)
    }
}

public enum ProfileProblem: Error, Equatable {
    case tooLarge
    /// Not a profile, or one without its interfaces: run `learn` again.
    case learnAgain
}

extension Profile {
    /// The largest stored profile that is read. The caller need not read more than one byte beyond it.
    public static let maximumBytes = 64 * 1024

    /// The stored profile. It is input, not permission: `mayCapture` decides anew.
    public static func read(_ data: Data) throws(ProfileProblem) -> Profile {
        guard data.count <= maximumBytes else { throw .tooLarge }
        guard let profile = try? JSONDecoder().decode(Profile.self, from: data) else { throw .learnAgain }
        return profile
    }
}

/// A key down, and the interface that sent it.
public struct Press: Equatable, Sendable {
    public let interface: UInt64
    public let chord: Chord

    public init(interface: UInt64, chord: Chord) {
        self.interface = interface
        self.chord = chord
    }
}

public enum LearnProblem: Error, Equatable {
    case nothingPressed, twoDevices
    case sameKey(Action, Action)
    case refused(Refusal)
}

/// The profile from the presses of one run. `hold` are the downs sent while Next was held. Presses of
/// the proven keyboard, which must be a physical one, are ignored.
public func learn(
    _ presses: [Action: [Press]], hold: [Press], proof: GroupKey, all: [Interface], alias: String
) throws(LearnProblem) -> Profile {
    let present = groups(all)
    guard let keyboard = present[proof] else { throw .refused(.noKeyboardProof) }
    guard isPhysicalKeyboard(keyboard) else { throw .refused(.virtualKeyboard) }
    let interfaces = Dictionary(all.map { ($0.registryID, $0) }, uniquingKeysWith: { first, _ in first })

    // Nil: sent while Next was held.
    let pressed: [(Action?, Press)] =
        Action.allCases.flatMap { action in (presses[action] ?? []).map { (action, $0) } } + hold.map { (nil, $0) }
    var chords: [Action: [Chord]] = [:]
    var held: [Chord] = []
    var sent: [UInt64: Interface] = [:]
    var buttonOnProvenKeyboard = false
    for (action, press) in pressed {
        guard let interface = interfaces[press.interface] else { throw .refused(.interfaceMissing) }
        if GroupKey(of: interface) == proof {
            if action != nil { buttonOnProvenKeyboard = true }
            continue
        }
        sent[press.interface] = interface
        if let action { chords[action, default: []].append(press.chord) } else { held.append(press.chord) }
    }
    guard !chords.isEmpty else {
        // Only the proven keyboard "pressed": the clicker shares its receiver, or the wrong thing was pressed.
        throw buttonOnProvenKeyboard ? .refused(.isYourKeyboard) : .nothingPressed
    }
    let senderGroups = Set(sent.values.map { GroupKey(of: $0) })
    guard senderGroups.count == 1, let group = senderGroups.first, let members = present[group] else {
        throw .twoDevices
    }

    var mapping: [Chord: Action] = [:]
    for action in Action.allCases {
        for chord in chords[action] ?? [] {
            if let taken = mapping[chord], taken != action { throw .sameKey(taken, action) }
            mapping[chord] = action
        }
    }
    var holdNext: [Chord] = []
    var seen: Set<Chord> = []
    for chord in held where mapping[chord] != .next && seen.insert(chord).inserted {
        holdNext.append(chord)
        // A chord that is also another button's keeps that button's action: they cannot be told apart.
        if mapping[chord] == nil { mapping[chord] = .other }
    }

    if let refusal = deviceRefusal(members) { throw .refused(refusal) }
    if sent.values.contains(where: \.isPointer) || mapping.keys.contains(where: { $0.usage.page == Usage.buttonPage }) {
        throw .refused(.pointerOnly)
    }
    let senders = Set(sent.values.map(InterfaceShape.init))
    // Each shape is there at least once; more interfaces than shapes means two look alike.
    if members.count(where: { senders.contains(InterfaceShape(of: $0)) }) > senders.count {
        throw .refused(.interfaceUnclear)
    }
    return Profile(
        alias: alias, vendor: group.vendor, product: group.product, transport: group.transport,
        mapping: mapping, holdNext: holdNext, senders: senders)
}
