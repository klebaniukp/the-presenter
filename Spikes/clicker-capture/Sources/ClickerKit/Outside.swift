import Foundation

// What can be seen of a run from outside: the clients of a device, a key mapping, what is left of a
// process that has ended.

/// An `IOHIDLibUserClient` under a device, as the I/O Registry describes it. Nil: could not be read.
public struct DeviceClient: Equatable, Sendable {
    public let pid: Int32?
    public let name: String?
    /// The options it opened the device with. Bit 0: exclusive.
    public let options: Int?
    public let opened: Bool?
    /// Another client holds the device exclusively, so this one gets nothing.
    public let shutOut: Bool?

    public init(pid: Int32?, name: String? = nil, options: Int?, opened: Bool?, shutOut: Bool? = false) {
        self.pid = pid
        self.name = name
        self.options = options
        self.opened = opened
        self.shutOut = shutOut
    }

    /// `creator` is the text "pid 12, name".
    public init(creator: String?, options: Int?, opened: Bool?, shutOut: Bool?) {
        let parts = creator?.wholeMatch(of: /pid (\d+), (.*)/)?.output
        self.init(
            pid: parts.flatMap { Int32($0.1) }, name: parts.map { String($0.2) }, options: options, opened: opened,
            shutOut: shutOut)
    }

    var isExclusive: Bool { options.map { $0 & 1 != 0 } ?? false }

    public var text: String {
        let how =
            switch (options, opened) {
            case (_, false): "not open"
            case (nil, _): "open, options unknown"
            default: isExclusive ? "open exclusively" : "open shared"
            }
        return "\(name ?? "unknown program") (\(how))"
    }
}

/// Whether another process has an exclusive open. An open client whose options, or whose state, cannot
/// be read counts as one.
public func isHeldByOther(_ clients: [DeviceClient], ownPID: Int32) -> Bool {
    clients.contains { $0.pid != ownPID && ($0.isExclusive || ($0.options == nil && $0.opened != false)) }
}

/// Whether our own client is there, open and getting the events.
func isOurs(_ clients: [DeviceClient], ownPID: Int32, exclusive: Bool) -> Bool {
    clients.contains { $0.pid == ownPID && $0.opened == true && $0.shutOut != true && $0.isExclusive == exclusive }
}

/// Whether a key mapping is set, from the output of `hidutil property --get UserKeyMapping`. Nil if no
/// device answered.
public func mappingIsSet(_ output: String) -> Bool? {
    if output.contains("HIDKeyboardModifierMappingSrc") { return true }
    return output.contains("UserKeyMapping") ? false : nil
}

/// The process id in a run id (see `RunLog`).
public func processID(ofRun run: String) -> Int32? {
    let parts = run.split(separator: "-")
    return parts.count >= 5 ? Int32(parts[3]) : nil
}

/// The tool's half of a row 0 answer, found by a new process after the run has ended.
///
/// `processStart`: when the process with that id started, nil if there is none. `clientsLeft`: how many
/// clients and taps carry that id. Nil if the run is not an exit run.
public func exitCheck(
    run: String, records: [Record], processStart: (Int32) -> Date?, clientsLeft: (Int32) -> Int
) -> Record? {
    let mine = records.filter { $0.row == "0" && $0.run == run && $0.owner == nil }
    guard let start = mine.first(where: { $0.numbers[Record.startedKey] == 1 }), let pid = processID(ofRun: run),
        let expected = start.condition.route.split(separator: "/").last.flatMap({ Exit(rawValue: String($0)) })
    else { return nil }
    let end = latest(mine.filter { $0.fired != nil || $0.numbers[Record.endedOtherwiseKey] == 1 })
    let process = processStart(pid)
    // A process that started after the run only has its number again.
    let isReused = process.map { $0 > start.time } ?? false
    let alive = process != nil && !isReused
    let left = isReused ? 0 : clientsLeft(pid)
    let seen = mine.contains { $0.numbers[Record.seenAtStartKey] == 1 }
    let result = exitResult(
        expected: expected, fired: end?.fired, endedOtherwise: end != nil && end?.fired == nil, seenAtStart: seen,
        stillThere: alive || left > 0)
    let findings = [
        end.map { end in
            end.fired.map { "ended by \($0.rawValue)" }
                ?? (end.note.isEmpty ? "ended for another reason" : "ended for another reason: \(end.note)")
        } ?? "no end logged",
        seen ? nil : "client not seen at the start", alive ? "the process is still there" : nil,
        left > 0 ? "\(left) of its clients left" : nil,
    ]
    return Record(
        row: "0", run: run, condition: start.condition, tool: result,
        note: findings.compactMap(\.self).joined(separator: ", "))
}

/// What the guard says of every real device, used as if it had been learned. Each line is a hole: a
/// device that could be seized without a proven keyboard, or although it is the proven keyboard.
public func guardHoles(_ all: [Interface]) -> [String] {
    groups(all).sorted { $0.value[0].registryID < $1.value[0].registryID }.flatMap { key, members in
        members.flatMap { interface -> [String] in
            let profile = Profile(
                alias: "C1", vendor: key.vendor, product: key.product, transport: key.transport,
                mapping: [Chord(usage: Usage(page: Usage.keyboardPage, id: 0x4E)): .next],
                senders: [InterfaceShape(of: interface)])
            let builtIn = members.contains(where: \.builtIn)
            return [nil, key].compactMap { proof in
                let answer = Result { () throws(Refusal) in
                    try mayCapture(
                        profile: profile, all: all, proof: proof, confirmed: .pressed(by: interface.registryID))
                }
                switch answer {
                case .success: return "\(interface.name ?? "a device") would be seized"
                case .failure(let refusal):
                    return builtIn && refusal != .builtIn ? "a built-in device is refused only as \(refusal)" : nil
                }
            }
        }
    }
}
