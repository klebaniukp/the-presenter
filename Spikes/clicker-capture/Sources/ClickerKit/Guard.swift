// What keeps the owner's keyboard: nothing is seized, and no key swallowed, unless `mayCapture` allows it.

/// In the order in which the guard checks them.
public enum Refusal: String, Error, Equatable, CaseIterable, Sendable {
    case builtIn, transport, touchpad, pointerOnly, noKeyboardProof, virtualKeyboard, isYourKeyboard, heldByOther
    case notConfirmed, interfaceMissing, interfaceUnclear, ambiguous
}

/// Transports of external devices, written without spaces and in lower case.
private let externalTransports: Set = ["usb", "bluetooth", "bluetoothlowenergy"]

private func isExternal(_ transport: String?) -> Bool {
    guard let transport else { return false }
    return externalTransports.contains(transport.replacing(" ", with: "").lowercased())
}

/// What rules a group out, whatever was learned or typed. `group` is all interfaces of one physical thing.
public func deviceRefusal(_ group: [Interface]) -> Refusal? {
    if group.contains(where: \.builtIn) { return .builtIn }
    if group.isEmpty || !group.allSatisfy({ isExternal($0.transport) }) { return .transport }
    let isTouchpad = group.contains {
        $0.primary == Usage.touchPad || $0.usages.contains(Usage.touchPad) || $0.elements.contains(Usage.touchPad)
    }
    return isTouchpad ? .touchpad : nil
}

/// A keyboard that is really there, not one that a program types through.
public func isPhysicalKeyboard(_ group: [Interface]) -> Bool {
    group.contains { $0.builtIn || isExternal($0.transport) }
}

/// The group that typed G, O and Return, in that order. Nil unless exactly one did.
public func keyboardProof(_ typed: [(GroupKey, Usage)]) -> GroupKey? {
    let word: [UInt32] = [0x0A, 0x12, 0x28]
    var progress: [GroupKey: Int] = [:]
    for (group, usage) in typed where usage.page == Usage.keyboardPage {
        let typedSoFar = progress[group, default: 0]
        if typedSoFar < word.count, usage.id == word[typedSoFar] { progress[group] = typedSoFar + 1 }
    }
    let complete = progress.filter { $0.value == word.count }
    return complete.count == 1 ? complete.keys.first : nil
}

/// How this run knows that the clicker is the one in the owner's hand.
public enum Confirmation: Equatable, Sendable {
    /// The interface that sent the press of this run.
    case pressed(by: UInt64)
    /// The shape of the interface that was pressed. Only from `reacquire`.
    case returned(InterfaceShape)
}

/// The interfaces that may be seized (or whose keys a tap may swallow) now: exactly those that sent a
/// press while learning, all or none. Ask before every seize, also a repeated one, with a fresh reading
/// of the registry.
public func mayCapture(
    profile: Profile, all: [Interface], proof: GroupKey?, confirmed: Confirmation?
) throws(Refusal) -> [Interface] {
    let present = groups(all)
    let matches = present.filter {
        $0.key.vendor == profile.vendor && $0.key.product == profile.product && $0.key.transport == profile.transport
    }
    // In the order of `Refusal`, so that the answer does not depend on the order of the groups.
    let refusals = Set(matches.values.compactMap(deviceRefusal))
    if let refusal = Refusal.allCases.first(where: refusals.contains) { throw refusal }

    let learned = Set((Array(profile.mapping.keys) + profile.holdNext).map(\.usage))
    if profile.senders.contains(where: \.isPointer) || learned.contains(where: { $0.page == Usage.buttonPage }) {
        throw .pointerOnly
    }
    guard let proof, let keyboard = present[proof] else { throw .noKeyboardProof }
    guard isPhysicalKeyboard(keyboard) else { throw .virtualKeyboard }
    if matches[proof] != nil { throw .isYourKeyboard }

    let members = matches.values.flatMap { $0 }
    if members.contains(where: \.heldByOther) { throw .heldByOther }
    let shape: InterfaceShape? =
        switch confirmed {
        case .pressed(let id): members.first { $0.registryID == id }.map(InterfaceShape.init)
        case .returned(let shape): shape
        case nil: nil
        }
    guard let shape, profile.senders.contains(shape), !learned.isEmpty else { throw .notConfirmed }
    guard profile.senders.isSubset(of: members.map(InterfaceShape.init)) else { throw .interfaceMissing }
    let isSender = { (interface: Interface) in profile.senders.contains(InterfaceShape(of: interface)) }
    for group in matches.values {
        let senders = group.filter(isSender)
        if senders.count > Set(senders.map(InterfaceShape.init)).count { throw .interfaceUnclear }
    }
    if matches.count > 1 { throw .ambiguous }
    return members.filter(isSender).sorted { $0.registryID < $1.registryID }
}
