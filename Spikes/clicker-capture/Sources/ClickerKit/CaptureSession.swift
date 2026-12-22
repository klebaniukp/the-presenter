import Foundation

// One run that opens devices, from the keyboard proof to the release. Everything is decided here; the
// tool only supplies the registry, the opener and the exits.

// MARK: Opening

/// Leave to open one interface exclusively. Only the guard's own answer makes one: `granted` asks it,
/// and `ReacquireStep.open` is filled by a guard that has just passed.
public struct SeizePermit: Equatable, Sendable {
    public let interface: UInt64
    fileprivate let primary: Usage?

    private init(_ interface: Interface) {
        self.interface = interface.registryID
        primary = interface.primary
    }

    fileprivate static func granted(
        profile: Profile, all: [Interface], proof: GroupKey?, confirmed: Confirmation
    ) throws(Refusal) -> [SeizePermit] {
        try mayCapture(profile: profile, all: all, proof: proof, confirmed: confirmed).map(SeizePermit.init)
    }

    fileprivate static func granted(by step: ReacquireStep) -> [SeizePermit] { step.open.map(SeizePermit.init) }
}

public enum OpenRequest: Equatable, Sendable {
    case shared(UInt64)
    case exclusive(SeizePermit)

    public var interface: UInt64 {
        switch self {
        case .shared(let id): id
        case .exclusive(let permit): permit.interface
        }
    }
}

/// The options to open with. `seize`: the system's option for an exclusive open.
public func openOptions(_ request: OpenRequest, seize: UInt32) -> UInt32 {
    switch request {
    case .shared: 0
    case .exclusive: seize
    }
}

/// An `IOReturn` that is not success.
public struct OpenFailure: Equatable, Sendable {
    public let code: UInt32

    public init(code: UInt32) { self.code = code }

    public static let noDevice = OpenFailure(code: 0xE000_02C0)
    public static let notPrivileged = OpenFailure(code: 0xE000_02C1)
    public static let exclusiveAccess = OpenFailure(code: 0xE000_02C5)
    public static let aborted = OpenFailure(code: 0xE000_02EB)
    public static let notPermitted = OpenFailure(code: 0xE000_02E2)

    var text: String {
        let name =
            switch self {
            case .noDevice: "no device "
            case .notPrivileged: "not privileged "
            case .exclusiveAccess: "exclusive access "
            case .aborted: "aborted "
            case .notPermitted: "not permitted "
            default: ""
            }
        return "\(name)0x\(String(code, radix: 16))"
    }
}

public protocol DeviceRegistry: Sendable {
    /// Every HID interface, read from the I/O Registry now. Opens nothing.
    func interfaces() -> [Interface]
    func clients(of interface: UInt64) -> [DeviceClient]
}

/// Called on the capture queue only.
public protocol DeviceOpener: Sendable {
    /// Nil: open. After a failure the device may still have a client attached, so `close` follows.
    func open(_ request: OpenRequest) -> OpenFailure?
    func close(_ interface: UInt64)
}

public protocol RecordSink: Sendable {
    var id: String { get }
    func append(_ record: Record) throws
}

extension RunLog: RecordSink {}

// MARK: The session

/// Unchecked: after `init`, everything but `startIsLogged` is touched on the capture queue only.
public final class CaptureSession: @unchecked Sendable {
    /// What the session needs from outside.
    public struct Surroundings: Sendable {
        public var registry: any DeviceRegistry
        public var opener: any DeviceOpener
        public var clock: any SpikeClock
        public var sources: any ExitSources
        public var sink: any RecordSink
        public var pid: Int32
        /// Nanoseconds per tick of the event timestamps, as a fraction.
        public var timebase: (numer: UInt32, denom: UInt32)
        public var say: @Sendable (String) -> Void
        public var save: @Sendable (Profile) throws -> Void
        /// Reads the key mapping again at the end of `listen`.
        public var mappingSet: @Sendable () -> Bool?
        /// Blocks that thread for good, for `--exit stuck`.
        public var block: @Sendable (Watched) -> Void
        /// Aborts, for `--exit crash`.
        public var crash: @Sendable () -> Void
        /// The run is over, with this exit code. Every device is closed.
        public var done: @Sendable (Int32) -> Void
        /// Nil: no event tap can be made, so there is no witness either.
        public var tap: (any EventTapping)?

        public init(
            registry: any DeviceRegistry, opener: any DeviceOpener, clock: any SpikeClock, sources: any ExitSources,
            sink: any RecordSink, pid: Int32, timebase: (numer: UInt32, denom: UInt32),
            say: @escaping @Sendable (String) -> Void, save: @escaping @Sendable (Profile) throws -> Void,
            mappingSet: @escaping @Sendable () -> Bool?, block: @escaping @Sendable (Watched) -> Void,
            crash: @escaping @Sendable () -> Void, done: @escaping @Sendable (Int32) -> Void,
            tap: (any EventTapping)? = nil
        ) {
            self.registry = registry
            self.opener = opener
            self.clock = clock
            self.sources = sources
            self.sink = sink
            self.pid = pid
            self.timebase = timebase
            self.say = say
            self.save = save
            self.mappingSet = mappingSet
            self.block = block
            self.crash = crash
            self.done = done
            self.tap = tap
        }
    }

    private enum Phase: Equatable {
        case idle
        /// "Type go and press Return."
        case typing
        /// "Press Next." `down`: it is down; the run begins when it is up again, because a key that is
        /// seized while down would stay down for every other app.
        case pressing(down: Press?)
        case learning, running
    }

    static let proofSettles = 0.3
    /// When `stuck` and `crash` strike, after the device was opened.
    static let strikesAfter = 1.0
    static let notSeizedThen = "the clicker was not seized when the exit fired"
    static let pauseSeconds = 60.0
    static let doubleFireMs = 250.0
    /// A clicker that came back and cannot be opened shared: when it is tried again, and how often. As in
    /// `reacquire`.
    static let reopenAfter = 0.2
    static let reopenTries = 5

    private let clearance: Clearance
    private let world: Surroundings
    /// Whether this run's start is in the log, so that how it ends has to be there too.
    private let startIsLogged: Flag
    private var exits: ExitGuard!

    private var phase = Phase.idle
    private var released = false
    private var opened: Set<UInt64> = []
    private var decoder = KeyDecoder()

    private var typed: [(GroupKey, Usage)] = []
    private var groupOf: [UInt64: GroupKey] = [:]
    private var proof: GroupKey?
    private var proofInterfaces: Set<UInt64> = []
    private var chordsNotLearned = 0

    private var learning = Lesson()
    private var transport: String?

    private var captured: Set<UInt64> = []
    private var pressedShape: InterfaceShape?
    private var notCaptured = 0
    private var counts = Counts()
    private var holding = Reacquire.held
    private var lostOnce = false
    /// The interfaces to seize that the last reading of the registry had, while the clicker is not held.
    private var listed: Set<UInt64> = []
    /// When the first of them came back. Nil while the clicker, or a part of it, is away.
    private var arrivedAt: Double?
    private var cameBackUnseized = false
    private var slowestReturnMs: Double?
    private var lastRefusal: Refusal?
    /// Why the clicker, back again, is not open.
    private var notOpened: String?
    private var failedReopens = 0
    private var failedReopensInARow = 0
    /// The run ends because the clicker came back and could not be opened. That is a result.
    private var gaveUp = false
    private var shownSeconds: Int?

    private var tapIsOn = false
    /// Stays after the tap is removed, with its counts.
    private var watcher: TapWatcher?

    /// Arms every exit. Nothing is open yet; `start`, on the capture queue, opens the first device. That
    /// queue must not run anything before this has returned.
    public init(_ clearance: Clearance, _ world: Surroundings) {
        self.clearance = clearance
        self.world = world
        let startIsLogged = Flag()
        self.startIsLogged = startIsLogged
        transport = clearance.profile?.transport
        let condition = clearance.condition(transport: transport)
        exits = ExitGuard.armed(
            clock: world.clock, sources: world.sources, hasTap: clearance.hasTap && world.tap != nil,
            logStuck: {
                if startIsLogged.isSet {
                    try? world.sink.append(
                        Record(row: "0", run: world.sink.id, condition: condition, fired: .stuck, note: "forced exit"))
                }
                world.say("Forced exit: a thread was stuck. The system releases the clicker.")
            },
            release: { [self] in release() })
    }

    // MARK: Events from outside, on the capture queue

    public func start() {
        guard phase == .idle, !isEnding else { return }
        phase = .typing
        openKeyboards(world.registry.interfaces())
        guard !opened.isEmpty else { return end(.failed("no keyboard could be opened")) }
        world.say("Type go and press Return on the keyboard you will keep. You have \(TimeLimit.standard.seconds) s.")
    }

    /// `receivedAt`: the mach clock when the callback ran.
    public func handle(_ event: KeyEvent, receivedAt: UInt64) {
        guard !isEnding, opened.contains(event.interface), let group = groupOf[event.interface] else { return }
        if phase == .typing { return typing(event, group) }
        guard isKeyPage(event.usage), let (chord, edge) = decoder.decode(event) else { return }
        let press = Press(interface: event.interface, chord: chord)
        if proofInterfaces.contains(event.interface) { return keyboardKey(chord, edge, event) }
        switch phase {
        case .pressing(let down): confirming(press, edge, down: down)
        case .learning: lesson(press, edge)
        case .running: count(press, edge, event, receivedAt: receivedAt)
        case .idle, .typing: break
        }
    }

    /// Something was connected or has gone. Reads the registry anew.
    public func devicesChanged() {
        guard !isEnding, phase != .idle else { return }
        let all = world.registry.interfaces()
        let present = Set(all.map(\.registryID))
        // First of all: without the proven keyboard nothing may stay open.
        guard proofInterfaces.isSubset(of: present) else { return end(.keyboardLost) }
        let gone = opened.subtracting(present)
        for interface in gone { close(interface) }
        switch phase {
        case .idle: break
        case .typing: openKeyboards(all)
        case .pressing(let down):
            if let down, gone.contains(down.interface) { phase = .pressing(down: nil) }
            openCandidates(all)
        case .learning:
            if !gone.isEmpty { end(.failed("the clicker was disconnected")) }
        case .running:
            if clearance.isExclusive {
                seizeChanged(gone: gone, all: all)
            } else if clearance.takesKeys {
                if !gone.isEmpty { end(.failed("the clicker is gone, and nothing is swallowed without it")) }
            } else {
                sharedChanged(gone: gone, all: all)
            }
        }
    }

    /// A line typed in Terminal.
    public func line(_ text: String) {
        guard !isEnding, phase == .learning, text.trimmingCharacters(in: .whitespaces) == "skip" else { return }
        learning.skip()
        continueLesson()
    }

    /// About four times a second.
    public func tick() {
        guard !isEnding else { return }
        if phase == .learning, learning.holdIsOver(at: world.clock.steady) {
            learning.skip()
            continueLesson()
        }
        let seconds = exits.remaining
        if phase == .running, seconds > 0, seconds % 10 == 0, seconds != shownSeconds {
            shownSeconds = seconds
            world.say("\(seconds) s left")
        }
    }

    // MARK: Opening and closing

    private var isEnding: Bool { released || exits.requested != nil }

    /// Every open of the tool goes through here. A failed one is closed at once, because its client can
    /// stay attached; so is one that finishes after the run has ended.
    private func open(_ request: OpenRequest, in group: GroupKey) -> OpenFailure? {
        guard !isEnding else { return .aborted }
        let failure = world.opener.open(request)
        if failure != nil || isEnding {
            world.opener.close(request.interface)
            return failure ?? .aborted
        }
        opened.insert(request.interface)
        groupOf[request.interface] = group
        return nil
    }

    private func close(_ interface: UInt64) {
        guard opened.remove(interface) != nil else { return }
        world.opener.close(interface)
        decoder.removed(interface: interface)
        captured.remove(interface)
    }

    /// Opens all, or none: if one fails, the others are closed. All are tried, so that each code is known.
    private func openAll(_ requests: [OpenRequest], in group: GroupKey) -> [OpenFailure?] {
        let failures = requests.map { open($0, in: group) }
        if failures.contains(where: { $0 != nil }) {
            for request in requests { close(request.interface) }
        } else {
            captured = Set(requests.map(\.interface))
        }
        return failures
    }

    private func openKeyboards(_ all: [Interface]) {
        for interface in all where isKeyboard(interface) && !opened.contains(interface.registryID) {
            if let failure = open(.shared(interface.registryID), in: GroupKey(of: interface)) {
                if failure == .notPermitted { return end(.notPermitted) }
                world.say("\(interface.name ?? "A keyboard") cannot be opened: \(failure.text)")
            }
        }
    }

    // MARK: The keyboard proof

    private func typing(_ event: KeyEvent, _ group: GroupKey) {
        // Never any other key.
        let word: Set<UInt32> = [0x0A, 0x12, 0x28]
        guard event.value != 0, event.usage.page == Usage.keyboardPage, word.contains(event.usage.id) else { return }
        typed.append((group, event.usage))
        guard event.usage.id == 0x28 else { return }
        // A moment later: a program that repeats the keys on a device of its own must be seen too.
        world.sources.onCapture(after: Self.proofSettles) { [weak self] in self?.judgeProof() }
    }

    private func judgeProof() {
        guard !isEnding, phase == .typing, !typed.isEmpty else { return }
        let answer = keyboardProof(typed)
        typed = []
        guard let answer else { return world.say("Not yet. Type go and press Return, on one keyboard only.") }
        let all = world.registry.interfaces()
        let members = groups(all)[answer] ?? []
        // `learn` and a seize need a keyboard that is really there. The others only open shared.
        if clearance.takesKeys || clearance.kind == .learn, !isPhysicalKeyboard(members) {
            return refuse(members.isEmpty ? .noKeyboardProof : .virtualKeyboard)
        }
        proof = answer
        proofInterfaces = opened.filter { groupOf[$0] == answer }
        guard proofInterfaces.isSubset(of: all.map(\.registryID)) else { return end(.keyboardLost) }
        for interface in opened.subtracting(proofInterfaces) { close(interface) }
        phase = .pressing(down: nil)
        world.say("Your keyboard: \(members.compactMap(\.name).first ?? "no name").")
        world.say("Now press Next on the clicker once.")
        openCandidates(all)
    }

    // MARK: Which clicker

    /// The interfaces that could send the press. While learning that is every external device with keys.
    private func openCandidates(_ all: [Interface]) {
        let present = groups(all)
        if let profile = clearance.profile {
            let matches = matching(profile, present)
            if let refusal = matches.values.compactMap(deviceRefusal).first { return refuse(refusal) }
            if proof.map({ matches[$0] != nil }) ?? false { return refuse(.isYourKeyboard) }
        }
        for interface in all where !opened.contains(interface.registryID) {
            let group = GroupKey(of: interface)
            guard group != proof, let members = present[group], deviceRefusal(members) == nil, hasKeys(interface) else {
                continue
            }
            if let profile = clearance.profile {
                guard isMatch(profile, group), profile.senders.contains(InterfaceShape(of: interface)) else { continue }
            }
            guard let failure = open(.shared(interface.registryID), in: group) else { continue }
            if failure == .notPermitted { return end(.notPermitted) }
            let name = interface.name ?? "A device"
            let why = "\(name) cannot be opened: \(failure.text)\(holders(interface.registryID))"
            // While learning, another device can be in use elsewhere.
            guard clearance.profile != nil else {
                world.say(why)
                continue
            }
            return failure == .exclusiveAccess && clearance.takesKeys
                ? refuse(.heldByOther, why) : end(.failed(why))
        }
    }

    private func confirming(_ press: Press, _ edge: Edge, down: Press?) {
        if edge == .down {
            guard down == nil else { return }
            if let profile = clearance.profile, profile.mapping[press.chord] != .next {
                chordsNotLearned += 1
                return world.say("That was \(text(press.chord)), not Next as learned. Press Next.")
            }
            phase = .pressing(down: press)
        } else if press == down {
            begin(press)
        }
    }

    /// The clicker is known. Everything but the proven keyboard is closed, then the run opens its own.
    private func begin(_ press: Press) {
        guard let group = groupOf[press.interface] else { return }
        for interface in opened.subtracting(proofInterfaces) { close(interface) }
        switch clearance.kind {
        case .learn: beginLesson(group)
        case .exits, .listen: beginShared()
        case .seize: beginSeize(press)
        case .tap(let swallow, _): beginTap(press, swallow: swallow)
        }
    }

    // MARK: Learning

    private func beginLesson(_ group: GroupKey) {
        let members = groups(world.registry.interfaces())[group] ?? []
        exits.beginRun(clearance.limit)
        transport = group.transport
        let failures = openAll(members.filter(hasKeys).map { .shared($0.registryID) }, in: group)
        guard !isEnding else { return }
        if let failure = failures.compactMap(\.self).first {
            return end(
                failure == .notPermitted ? .notPermitted : .failed("the clicker cannot be opened: \(failure.text)"))
        }
        guard !captured.isEmpty else { return end(.failed("the clicker was disconnected")) }
        phase = .learning
        let name = members.compactMap(\.name).first ?? "no name"
        world.say("The clicker: \(name). Open shared for \(clearance.limit.seconds) s.")
        world.say(learning.prompt)
    }

    private func lesson(_ press: Press, _ edge: Edge) {
        if edge == .down {
            let hint = suggestion(for: press.chord).map { " (usually \($0.rawValue))" } ?? ""
            world.say("  \(text(press.chord))\(hint)")
        }
        if learning.take(press, edge, at: world.clock.steady) { continueLesson() }
    }

    private func continueLesson() {
        guard learning.isOver else { return world.say(learning.prompt) }
        guard let proof else { return refuse(.noKeyboardProof) }
        let all = world.registry.interfaces()
        do throws(LearnProblem) {
            let profile = try learn(
                learning.presses, hold: learning.hold, proof: proof, all: all, alias: clearance.alias)
            do { try world.save(profile) } catch { return end(.failed("the profile could not be saved: \(error)")) }
            let members = matching(profile, groups(all)).values.flatMap { $0 }
            let identity = [
                "vendor \(profile.vendor.map(String.init) ?? "none")",
                "product \(profile.product.map(String.init) ?? "none")",
                "interfaces \(members.map { $0.primary.map(text) ?? "none" }.sorted().joined(separator: " "))",
            ]
            write("1", tool: true, note: identity.joined(separator: ", "))
            write("2", tool: true, note: summary(profile))
            world.say("Learned: \(summary(profile))")
            sayNotes(["1", "2"])
            end(.finished)
        } catch {
            switch error {
            case .refused(let refusal): refuse(refusal)
            case .sameKey(let one, let other):
                let why = "\(one.rawValue) and \(other.rawValue) send the same key"
                write("2", tool: false, note: why)
                end(.failed(why))
            case .nothingPressed, .twoDevices: end(.failed("nothing learned: \(error)"))
            }
        }
    }

    private func summary(_ profile: Profile) -> String {
        let buttons = Action.allCases.compactMap { action -> String? in
            let chords = profile.mapping.filter { $0.value == action }.keys.map(text).sorted()
            return chords.isEmpty ? nil : "\(action.rawValue) \(chords.joined(separator: " "))"
        }
        let shared = profile.holdNext.filter { profile.mapping[$0] != .other }.map(text)
        let hold = shared.isEmpty ? [] : ["holding Next sends another button's key: \(shared.joined(separator: " "))"]
        return (buttons + hold).joined(separator: ", ")
    }

    // MARK: Open shared: exits, listen

    /// The interfaces of the clicker to open shared, if there is exactly one such clicker.
    private func sharedTargets(_ all: [Interface]) throws(Refusal) -> (GroupKey, [Interface]) {
        guard let profile = clearance.profile else { throw .notConfirmed }
        let matches = matching(profile, groups(all))
        if let refusal = matches.values.compactMap(deviceRefusal).first { throw refusal }
        guard let (group, members) = matches.first else { throw .interfaceMissing }
        if matches.count > 1 { throw .ambiguous }
        if group == proof { throw .isYourKeyboard }
        let senders = members.filter { profile.senders.contains(InterfaceShape(of: $0)) }
        if senders.count < profile.senders.count { throw .interfaceMissing }
        if senders.count > profile.senders.count { throw .interfaceUnclear }
        notCaptured = members.count - senders.count
        return (group, senders)
    }

    private func beginShared() {
        do throws(Refusal) {
            let (group, targets) = try sharedTargets(world.registry.interfaces())
            guard logStart() else { return }
            exits.beginRun(clearance.limit)
            let failures = openAll(targets.map { .shared($0.registryID) }, in: group)
            guard !isEnding else { return }
            if let failure = failures.compactMap(\.self).first {
                let holding = targets.map { holders($0.registryID) }.joined()
                return end(
                    failure == .notPermitted
                        ? .notPermitted : .failed("the clicker cannot be opened: \(failure.text)\(holding)"))
            }
            hasBegun()
        } catch {
            refuse(error)
        }
    }

    /// A clicker that went to sleep and came back is listened to again.
    private func sharedChanged(gone: Set<UInt64>, all: [Interface]) {
        if !gone.isEmpty {
            counts.deviceLeft = true
            world.say("The clicker is gone. Waiting for it.")
            for interface in captured { close(interface) }
        }
        guard captured.isEmpty else { return }
        do throws(Refusal) {
            let (group, targets) = try sharedTargets(all)
            let failed = openAll(targets.map { .shared($0.registryID) }, in: group).compactMap(\.self)
            guard !isEnding else { return }
            if failed.isEmpty {
                (notOpened, failedReopensInARow) = (nil, 0)
                return world.say("The clicker is back.")
            }
            reopenFailed(failed.map(\.text).joined(separator: ", "))
        } catch {
            // Not there, or not yet complete.
            guard error != .interfaceMissing else { return notOpened = nil }
            if notOpened != error.rawValue { world.say("The clicker is back but not opened: \(error.rawValue)") }
            notOpened = error.rawValue
        }
    }

    private func reopenFailed(_ codes: String) {
        notOpened = codes
        failedReopens += 1
        failedReopensInARow += 1
        world.say("The clicker is back but cannot be opened: \(codes)")
        guard failedReopensInARow < Self.reopenTries else {
            gaveUp = true
            return end(.failed("not opened again: \(codes)"))
        }
        world.sources.onCapture(after: Self.reopenAfter) { [weak self] in
            guard let self, !isEnding else { return }
            devicesChanged()
        }
    }

    // MARK: Event tap

    private func beginTap(_ press: Press, swallow: Bool) {
        guard let profile = clearance.profile else { return refuse(.notConfirmed) }
        let all = world.registry.interfaces()
        do throws(Refusal) {
            let request: TapRequest =
                swallow
                ? .swallowing(
                    try SwallowPermit.granted(
                        profile: profile, all: all, proof: proof, confirmed: .pressed(by: press.interface)))
                : .listening
            let (group, targets) = try sharedTargets(all)
            guard logStart() else { return }
            exits.beginRun(clearance.limit)
            let failures = openAll(targets.map { .shared($0.registryID) }, in: group)
            guard !isEnding else { return }
            if let failure = failures.compactMap(\.self).first {
                return end(
                    failure == .notPermitted
                        ? .notPermitted : .failed("the clicker cannot be opened: \(failure.text)"))
            }
            if swallow, clearance.exit == .stuck {
                world.say(
                    "In a moment no keyboard will work for up to about 3 seconds. Do not type. The mouse works. "
                        + "The run ends by itself.")
            }
            let isOn = startTap(request)
            guard !isEnding else { return }
            guard isOn else { return end(.failed("the event tap could not be created")) }
            hasBegun()
            world.say(
                swallow
                    ? "The tap keeps the clicker's learned keys from other apps. In doubt a key goes through."
                    : "The tap only listens: every key reaches the other apps.")
            let missing = keysWithoutCode
            if !missing.isEmpty {
                world.say("No tap can match these keys: \(missing.map(text).joined(separator: " "))")
            }
        } catch {
            refuse(error)
        }
    }

    /// Row 4 needs to know whether presses reach other apps. Only listens; the run goes on without it.
    private func startWitness() {
        guard world.tap != nil else { return }
        guard keysWithoutCode.isEmpty else { return world.say("No witness: a learned key has no key code.") }
        let isOn = startTap(.listening)
        if !isOn, !isEnding { world.say("No witness: the event tap could not be created.") }
    }

    /// The one place that has a tap created. One that is there only after the run has ended is removed.
    private func startTap(_ request: TapRequest) -> Bool {
        guard !isEnding, let tap = world.tap, let profile = clearance.profile else { return false }
        let watcher = TapWatcher(request, learned: profile.mapping.keys)
        let isOn = tap.create(request, watcher) { [self] why in
            world.sources.onCapture(after: 0) { [self] in tapDisabled(why) }
        }
        guard isOn, !isEnding else {
            watcher.stop()
            tap.remove()
            return false
        }
        self.watcher = watcher
        tapIsOn = true
        return true
    }

    /// The system has disabled the tap. It stays so: the run ends.
    private func tapDisabled(_ why: String) {
        guard !isEnding, tapIsOn else { return }
        let reason = "the system disabled the event tap: \(why)"
        if case .tap(let swallow, nil) = clearance.kind { write("10", tool: swallow ? false : nil, note: reason) }
        end(.failed(reason))
    }

    /// Learned keys that no event can be matched with, such as media keys.
    private var keysWithoutCode: [Usage] {
        Set((clearance.profile?.mapping ?? [:]).keys.map(\.usage)).filter { keyCode(of: $0) == nil }
            .sorted { ($0.page, $0.id) < ($1.page, $1.id) }
    }

    // MARK: Seize

    private func beginSeize(_ press: Press) {
        guard let profile = clearance.profile else { return refuse(.notConfirmed) }
        let all = world.registry.interfaces()
        do throws(Refusal) {
            let permits = try SeizePermit.granted(
                profile: profile, all: all, proof: proof, confirmed: .pressed(by: press.interface))
            guard let pressed = all.first(where: { $0.registryID == press.interface }) else { throw .notConfirmed }
            let group = GroupKey(of: pressed)
            pressedShape = InterfaceShape(of: pressed)
            notCaptured = (groups(all)[group]?.count ?? 0) - permits.count
            guard logStart() else { return }
            exits.beginRun(clearance.limit)
            let failures = openAll(permits.map(OpenRequest.exclusive), in: group)
            guard !isEnding else { return }
            judgeSeize(permits, failures)
        } catch {
            refuse(error)
        }
    }

    private func judgeSeize(_ permits: [SeizePermit], _ failures: [OpenFailure?]) {
        let codes = zip(permits, failures).map { permit, failure in
            "\(permit.primary.map(text) ?? "none"): \(failure?.text ?? "opened")"
        }.joined(separator: ", ")
        let failed = failures.compactMap(\.self)
        guard failed.isEmpty else {
            let isTaken = failed.allSatisfy { $0 == .exclusiveAccess }
            let isResult = !isTaken && !failed.contains(.notPermitted)
            if clearance.exit == nil { write("3", tool: isResult ? false : nil, note: codes) }
            let others = permits.map { holders($0.interface) }.joined()
            if failed.contains(.notPrivileged) {
                world.say("Not privileged is the expected answer for a clicker that presents itself as a keyboard.")
            }
            if isTaken { world.say("Another program holds the clicker\(others). The tap command may still work.") }
            return end(failed.contains(.notPermitted) ? .notPermitted : .failed("not seized: \(codes)"))
        }
        let seen = hasBegun()
        if clearance.exit == nil { write("3", tool: seen, note: seen ? codes : "\(codes), but our client is not seen") }
    }

    private func seizeChanged(gone: Set<UInt64>, all: [Interface]) {
        if !gone.isEmpty, holding == .held {
            holding = reacquire(holding, .removed).state
            listed = captured
            for interface in captured { close(interface) }
            (lostOnce, arrivedAt, lastRefusal) = (true, nil, nil)
            world.say("The clicker is gone. Waiting for it.")
        }
        seizeAgain(all)
    }

    /// The guard is asked inside `reacquire`, with the reading `all`, before anything is opened.
    private func seizeAgain(_ all: [Interface]) {
        guard !isEnding, case .lost = holding, let profile = clearance.profile, let pressedShape else { return }
        let present = matching(profile, groups(all))
        noteArrival(profile, present)
        guard let group = present.keys.first else { return }
        let step = reacquire(holding, .arrived(profile: profile, all: all, proof: proof, confirmed: pressedShape))
        holding = step.state
        if let refusal = step.refusal {
            // Its other interfaces may still be on their way.
            cameBackUnseized = arrivedAt != nil && refusal != .interfaceMissing
            if refusal != lastRefusal { world.say("Not seized again yet: \(refusal.rawValue)") }
            lastRefusal = refusal
            return
        }
        (cameBackUnseized, lastRefusal) = (true, nil)
        let arrival = arrivedAt ?? world.clock.steady
        let permits = SeizePermit.granted(by: step)
        guard !permits.isEmpty else { return }
        let failures = openAll(permits.map(OpenRequest.exclusive), in: group)
        guard !isEnding else { return }
        let failed = failures.compactMap(\.self)
        notOpened = failed.isEmpty ? nil : failed.map(\.text).joined(separator: ", ")
        let next = reacquire(holding, failed.isEmpty ? .opened : .openFailed)
        holding = next.state
        if holding == .held {
            cameBackUnseized = false
            let ms = (world.clock.steady - arrival) * 1000
            slowestReturnMs = max(slowestReturnMs ?? 0, ms)
            world.say("The clicker is seized again, after \(Int(ms.rounded())) ms.")
        } else if let delay = next.retryAfterMs {
            world.sources.onCapture(after: Double(delay) / 1000) { [weak self] in
                guard let self, !isEnding else { return }
                // A fresh reading, which also notices a lost keyboard, before each retry.
                devicesChanged()
            }
        } else {
            gaveUp = true
            end(.failed("not seized again: \(failed.map(\.text).joined(separator: ", "))"))
        }
    }

    /// Only the time from the arrival counts, never the time away: each interface that leaves again resets it.
    /// One that stayed in the registry all the while has not arrived.
    private func noteArrival(_ profile: Profile, _ present: [GroupKey: [Interface]]) {
        let senders = present.values.joined().filter { profile.senders.contains(InterfaceShape(of: $0)) }
        let now = Set(senders.map(\.registryID))
        if !listed.isSubset(of: now) { (arrivedAt, cameBackUnseized, notOpened) = (nil, false, nil) }
        if arrivedAt == nil, !now.isSubset(of: listed) { arrivedAt = world.clock.steady }
        listed = now
    }

    /// Whether every interface is ours exclusively right now, by the registry too: a removal may not have been
    /// reported yet.
    private var isSeizedNow: Bool {
        holding == .held && !captured.isEmpty
            && captured.allSatisfy { isOurs(world.registry.clients(of: $0), ownPID: world.pid, exclusive: true) }
    }

    // MARK: The run

    /// Written before the open that the exit is about. False: it could not be, so nothing may be opened.
    private func logStart() -> Bool {
        guard let exit = clearance.exit else { return true }
        do {
            try world.sink.append(
                Record(
                    row: "0", run: world.sink.id, condition: clearance.condition(transport: transport),
                    numbers: [Record.startedKey: 1]))
        } catch {
            end(.failed("the start could not be logged, so nothing was opened"))
            return false
        }
        startIsLogged.set()
        world.say("After this run: clicker-spike note 0 --run \(world.sink.id) yes|no")
        switch exit {
        case .controlC: world.say("Press Control-C here now.")
        case .terminate: world.say("In a second window: kill -TERM \(world.pid)")
        case .hangup: world.say("Close this Terminal window now.")
        case .time, .stuck, .crash: world.say("Wait. The run ends by itself.")
        }
        return true
    }

    /// The devices of the run are open. Whether our clients are seen in the registry.
    @discardableResult private func hasBegun() -> Bool {
        phase = .running
        counts.lastPress = world.clock.steady
        let clientsSeen = captured.allSatisfy {
            isOurs(world.registry.clients(of: $0), ownPID: world.pid, exclusive: clearance.isExclusive)
        }
        // The witness is no part of this: it starts below.
        let seen = clientsSeen && (!tapIsOn || world.tap?.isListed() == true)
        world.say("Open \(clearance.isExclusive ? "exclusively" : "shared") for \(clearance.limit.seconds) s.")
        if notCaptured > 0 { world.say("Not captured: \(notCaptured) other interfaces of the clicker.") }
        if !tapIsOn, clearance.hasTap { startWitness() }
        guard let exit = clearance.exit else { return seen }
        if seen { write("0", numbers: [Record.seenAtStartKey: 1]) }
        guard exit == .stuck || exit == .crash else { return seen }
        world.sources.onCapture(after: Self.strikesAfter) { [weak self] in
            guard let self, !isEnding else { return }
            // Blocked, the run could no longer tell that nothing was seized.
            if clearance.isExclusive, !isSeizedNow { return end(.failed(Self.notSeizedThen)) }
            // A tap's own thread is the one that can hold the keys of every keyboard.
            if exit == .stuck { return world.block(clearance.takesKeys && !clearance.isExclusive ? .tap : .capture) }
            write("0", fired: .crash)
            world.crash()
        }
        return seen
    }

    private func count(_ press: Press, _ edge: Edge, _ event: KeyEvent, receivedAt: UInt64) {
        guard let action = clearance.profile?.mapping[press.chord] else {
            watcher?.clickerUnlearned(press.chord, edge, at: seconds(event))
            if edge == .down { world.say("\(text(press.chord)) was not learned") }
            return
        }
        watcher?.clicker(press.chord, edge, at: seconds(event))
        guard edge == .down else { return }
        let (numer, denom) = world.timebase
        let ms = { (from: UInt64, to: UInt64) in milliseconds(from: from, to: to, numer: numer, denom: denom) }
        counts.latencies.append(ms(event.ticks, receivedAt))
        if let before = counts.lastDown[press.chord], ms(before, event.ticks) < Self.doubleFireMs {
            counts.doubleFires += 1
        }
        counts.lastDown[press.chord] = event.ticks
        // `other` is what holding Next sends besides Next: not a press of its own.
        if action != .other {
            let now = world.clock.steady
            if now - counts.lastPress >= Self.pauseSeconds { counts.hasPaused = true }
            counts.lastPress = now
            counts.presses += 1
            if counts.hasPaused || counts.deviceLeft { counts.pressesAfterPause += 1 }
        }
        world.say("\(counts.presses) \(action.rawValue)  \(text(press.chord))")
    }

    /// The proven keyboard: a count, never the key.
    private func keyboardKey(_ chord: Chord, _ edge: Edge, _ event: KeyEvent) {
        if phase == .running { watcher?.keyboard(chord, edge, at: seconds(event)) }
        guard edge == .down else { return }
        if case .pressing = phase {
            world.say("That came from your keyboard. A clicker that shares its receiver cannot be used.")
        }
        guard phase == .running else { return }
        counts.keyboardDowns += 1
        let isLearned = clearance.profile?.mapping.keys.contains { $0.usage == chord.usage } ?? false
        if isLearned { counts.keyboardLearned += 1 }
    }

    /// When it happened, on the clock of the tap's events.
    private func seconds(_ event: KeyEvent) -> Double {
        milliseconds(from: 0, to: event.ticks, numer: world.timebase.numer, denom: world.timebase.denom) / 1000
    }

    // MARK: The end

    private func refuse(_ refusal: Refusal, _ why: String? = nil) {
        if let why { world.say(why) }
        if refusal == .ambiguous || refusal == .interfaceUnclear { world.say("Two clickers look alike: unplug one.") }
        // Not a result, but the table says why there is none. Row 0 keeps nothing of a refused run.
        if clearance.isExclusive, clearance.exit == nil { write("3", note: "refused: \(refusal.rawValue)") }
        end(.refused(refusal))
    }

    /// Ends the run at once: the request arms the watchdog, then everything is released here.
    private func end(_ cause: EndCause) {
        exits.request(cause)
        release()
    }

    /// Every way out comes through here, once. How it ended is logged first, so that it is there even if
    /// closing gets stuck.
    private func release() {
        guard !released, let cause = exits.requested else { return }
        released = true
        if startIsLogged.isSet {
            if case .exit(let exit) = cause {
                if clearance.isExclusive, !isSeizedNow {
                    write("0", numbers: [Record.endedOtherwiseKey: 1], note: Self.notSeizedThen)
                } else {
                    write("0", fired: exit)
                }
            } else {
                write("0", numbers: [Record.endedOtherwiseKey: 1], note: cause.name)
            }
        }
        // First the tap, so that every key passes again whatever closing does.
        if tapIsOn {
            watcher?.stop()
            world.tap?.remove()
        }
        for interface in opened { world.opener.close(interface) }
        opened = []
        exits.released()
        world.say("Released, everything is closed: \(cause.name).")
        finish(cause)
    }

    private func finish(_ cause: EndCause) {
        let wasRunning = phase == .running
        if case .exit = cause {
            if !wasRunning { world.say("The run itself had not begun.") }
            if clearance.exit == nil { wasRunning ? writeResults() : writeUnseenMapping() }
        } else if gaveUp, clearance.exit == nil {
            writeResults()
        }
        let code: Int32 =
            switch cause {
            case .exit: wasRunning ? 0 : 1
            case .finished: 0
            case .refused: 2
            case .notPermitted: 3
            case .keyboardLost, .failed: 1
            }
        world.done(code)
    }

    private func writeResults() {
        let presses = [Record.pressesKey: Double(counts.presses)]
        switch clearance.kind {
        case .learn, .exits: break
        case .listen(mapped: true):
            let isSet = world.mappingSet() == true
            let enough = counts.presses >= 5
            write(
                "11", tool: isSet && enough ? true : nil, numbers: presses,
                note: isSet ? (enough ? "" : "under 5 presses") : "the mapping was gone at the end")
            sayNotes(["11"])
        case .listen(mapped: false):
            // Nil: the clicker is asleep or gone, and no mapping was set when the run began.
            if world.mappingSet() == true { return write("7", note: "a key mapping was set during the run") }
            writeControl(presses)
            if !counts.hasPaused, world.clock.steady - counts.lastPress >= Self.pauseSeconds { counts.hasPaused = true }
            guard counts.hasPaused || counts.deviceLeft else { return }
            writeWaking()
        case .seize:
            let uncaptured = notCaptured > 0 ? [Record.notCapturedKey: Double(notCaptured)] : [:]
            write(
                "4", tool: counts.presses >= 10 ? true : nil,
                numbers: presses.merging(uncaptured) { first, _ in first }.merging(witnessed) { first, _ in first }
                    .merging([Record.keyboardLearnedKey: Double(counts.keyboardLearned)]) { first, _ in first },
                note: counts.presses >= 10 ? "" : "under 10 presses")
            write(
                "5", tool: counts.keyboardDowns > 0 ? true : nil,
                numbers: [Record.keyboardDownsKey: Double(counts.keyboardDowns)],
                note: counts.keyboardDowns > 0 ? "" : "no key of the laptop was seen")
            write("6", tool: counts.presses > 0 ? true : nil, numbers: presses)
            writeLatency(presses)
            sayNotes(["4", "5"])
            sayNotes(["6"], pressed: true)
            guard lostOnce else { return }
            if cameBackUnseized {
                let why = lastRefusal?.rawValue ?? notOpened ?? "open failed"
                write("9", tool: false, note: "came back but was not seized: \(why)")
            } else if let slowestReturnMs, holding == .held {
                write("9", tool: true, numbers: [Record.reacquireMsKey: slowestReturnMs])
                sayNotes(["9"])
            } else {
                write("9", note: "the clicker was not back at the end")
            }
        case .tap(let swallow, _):
            writeLatency(presses)
            writeTap(swallow: swallow)
            if swallow { sayNotes(["10"]) }
        }
    }

    /// Row 8. If the tool could not listen, a press that it did not count says nothing about the clicker.
    private func writeWaking() {
        let why: String? =
            if let notOpened {
                "the clicker came back but was not opened: \(notOpened)"
            } else if failedReopens > 0 {
                "presses may be missing: \(failedReopens) failed opens after it came back"
            } else if captured.isEmpty, counts.pressesAfterPause == 0 {
                "the clicker was not back at the end"
            } else {
                nil
            }
        write(
            "8", tool: why == nil ? true : nil,
            numbers: [
                Record.pressesKey: Double(counts.pressesAfterPause), Record.deviceLeftKey: counts.deviceLeft ? 1 : 0,
            ], note: why ?? "")
        if why == nil { sayNotes(["8"], pressed: true) }
    }

    /// Row 10. An event names no device, so only totals are compared.
    private func writeTap(swallow: Bool) {
        guard let watcher else { return }
        let seen = watcher.counts
        var numbers = [
            Record.clickerDownsKey: Double(seen.clickerDowns), Record.swallowedKey: Double(seen.swallowed),
            Record.letThroughKey: Double(seen.letThrough), Record.repeatsKey: Double(seen.repeats),
            Record.heldLeaksKey: Double(seen.heldLeaks), Record.longestHoldMsKey: seen.longestHold * 1000,
            Record.keyboardLearnedKey: Double(counts.keyboardLearned),
        ]
        if let gap = latency(watcher.gaps.map(abs)) {
            numbers[Record.medianGapMsKey] = gap.median
            numbers[Record.maxGapMsKey] = gap.maximum
        }
        let missing = keysWithoutCode
        let result: (tool: Bool?, note: String) =
            if missing.contains(where: { $0.page == Usage.consumerPage }) {
                (false, "a tap cannot swallow media keys")
            } else if !missing.isEmpty {
                (nil, "no key code is known for \(missing.map(text).joined(separator: " "))")
            } else if !swallow {
                (nil, "listen-only: nothing is swallowed")
            } else if seen.clickerDowns == 0 {
                (nil, "no press of the clicker")
            } else if seen.heldLeaks > 0 {
                (false, "\(seen.heldLeaks) times a held key reached other apps")
            } else if seen.swallowed != seen.clickerDowns || seen.letThrough < counts.keyboardLearned {
                (false, "the totals differ")
            } else if seen.letThrough > counts.keyboardLearned, seen.nearClicker > 0 {
                (false, "\(seen.nearClicker) times a learned key got through during a press of the clicker")
            } else if seen.letThrough > counts.keyboardLearned {
                (nil, "a learned key came from elsewhere, such as Fn+Down on the laptop")
            } else if counts.keyboardLearned == 0 {
                (nil, "no learned key was typed on the laptop")
            } else {
                (true, "")
            }
        write("10", tool: result.tool, numbers: numbers, note: result.note)
    }

    /// What the witness saw. Empty: there was none.
    private var witnessed: [String: Double] {
        guard let seen = watcher?.counts else { return [:] }
        return [
            Record.witnessKey: Double(seen.learnedDowns), Record.witnessAllKey: Double(seen.allDowns),
            Record.keyboardLearnedKey: Double(counts.keyboardLearned),
        ]
    }

    /// Row 7 of `listen`, which is also the control run of the witness. It has to have seen the clicker: some
    /// event belonged to one of its reports. If the keyboard sent a learned key, the count is of both.
    private func writeControl(_ presses: [String: Double]) {
        var witnessed = witnessed
        if counts.keyboardLearned > 0 || watcher?.gaps.isEmpty != false { witnessed[Record.witnessKey] = nil }
        writeLatency(presses.merging(witnessed) { first, _ in first })
    }

    /// `listen --mapped` where the clicker sent keys, but never the learned one: the mapping hides it.
    private func writeUnseenMapping() {
        guard clearance.kind == .listen(mapped: true), chordsNotLearned > 0 else { return }
        write("11", tool: false, note: "listening no longer sees the learned key")
    }

    private func writeLatency(_ presses: [String: Double]) {
        var numbers = presses
        numbers[Record.doubleFiresKey] = Double(counts.doubleFires)
        let measured = latency(counts.latencies)
        if let measured {
            numbers[Record.medianMsKey] = measured.median
            numbers[Record.p95MsKey] = measured.p95
            numbers[Record.maxMsKey] = measured.maximum
        }
        write("7", tool: measured == nil ? nil : true, numbers: numbers)
    }

    private func write(
        _ row: String, tool: Bool? = nil, fired: Exit? = nil, numbers: [String: Double] = [:], note: String = ""
    ) {
        let condition = clearance.condition(transport: transport)
        let record = Record(
            row: row, run: world.sink.id, condition: condition, tool: tool, fired: fired, numbers: numbers, note: note)
        do { try world.sink.append(record) } catch { world.say("row \(row) could not be logged: \(error)") }
    }

    private func sayNotes(_ rows: [String], pressed: Bool = false) {
        for row in rows {
            world.say("clicker-spike note \(row) --run \(world.sink.id) yes|no\(pressed ? " --pressed N" : "")")
        }
    }

    /// The other programs that have a client on this interface, for the owner.
    private func holders(_ interface: UInt64) -> String {
        let others = world.registry.clients(of: interface).filter { $0.pid != world.pid }.map(\.text)
        return others.isEmpty ? "" : "; in use by \(others.joined(separator: ", "))"
    }
}

// MARK: Parts

/// Set once, read from another thread.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

private struct Counts {
    var presses = 0
    var latencies: [Double] = []
    var doubleFires = 0
    var lastDown: [Chord: UInt64] = [:]
    var keyboardDowns = 0
    var keyboardLearned = 0
    /// When the last press was, or when the run began.
    var lastPress = 0.0
    var hasPaused = false
    var deviceLeft = false
    var pressesAfterPause = 0
}

/// Next, Previous and Black three times each, then Next held.
private struct Lesson {
    private enum Step: Int { case next, previous, black, hold, over }

    static let times = 3
    static let holdSeconds = 2.0
    /// Silence after which a held button counts as let go.
    static let quietSeconds = 0.5

    private(set) var presses: [Action: [Press]] = [:]
    private(set) var hold: [Press] = []
    private var step = Step.next
    private var down: [Press] = []
    private var done = 0
    private var heldSince: Double?
    private var lastEvent = 0.0

    var isOver: Bool { step == .over }

    var prompt: String {
        switch step {
        case .next: "Press Next 3 times."
        case .previous: "Press Previous 3 times."
        case .black: "Press Black 3 times, or type skip and press Return."
        case .hold: "Hold Next for 2 seconds, or type skip and press Return."
        case .over: ""
        }
    }

    /// True: on to the next step.
    mutating func take(_ press: Press, _ edge: Edge, at time: Double) -> Bool {
        lastEvent = time
        if edge == .up {
            down.removeAll { $0 == press }
            guard down.isEmpty, step != .hold, step != .over else { return false }
            done += 1
            guard done == Self.times else { return false }
            advance()
            return true
        }
        down.append(press)
        switch step {
        case .next: presses[.next, default: []].append(press)
        case .previous: presses[.previous, default: []].append(press)
        case .black: presses[.black, default: []].append(press)
        case .hold:
            if heldSince == nil { heldSince = time }
            hold.append(press)
        case .over: break
        }
        return false
    }

    func holdIsOver(at time: Double) -> Bool {
        guard step == .hold, let heldSince else { return false }
        return down.isEmpty && time - heldSince >= Self.holdSeconds && time - lastEvent >= Self.quietSeconds
    }

    /// Only Black and holding Next may be left out.
    mutating func skip() { if step == .black || step == .hold { advance() } }

    private mutating func advance() {
        step = Step(rawValue: step.rawValue + 1) ?? .over
        (down, done) = ([], 0)
    }
}

private func isMatch(_ profile: Profile, _ group: GroupKey) -> Bool {
    group.vendor == profile.vendor && group.product == profile.product && group.transport == profile.transport
}

private func matching(_ profile: Profile, _ present: [GroupKey: [Interface]]) -> [GroupKey: [Interface]] {
    present.filter { isMatch(profile, $0.key) }
}

private func isKeyboard(_ interface: Interface) -> Bool {
    ([interface.primary].compactMap(\.self) + interface.usages).contains {
        $0.page == Usage.genericDesktopPage && ($0.id == 0x06 || $0.id == 0x07)
    }
}

/// Keys and buttons, not the movement of a mouse. AC Pan (0x238) is the sideways wheel.
private func isKeyPage(_ usage: Usage) -> Bool {
    switch usage.page {
    case Usage.keyboardPage, Usage.buttonPage: true
    case Usage.consumerPage: usage.id != 0x238
    default: false
    }
}

/// Whether it can send keys at all, as far as the registry tells: something else than vendor pages. The
/// single keys are not in the registry's element list.
private func hasKeys(_ interface: Interface) -> Bool {
    ([interface.primary].compactMap(\.self) + interface.usages).contains { $0.page < 0xFF00 }
}

/// Page and usage in hexadecimal, such as `7/4E`.
private func text(_ usage: Usage) -> String {
    "\(String(usage.page, radix: 16, uppercase: true))/\(String(usage.id, radix: 16, uppercase: true))"
}

private func text(_ chord: Chord) -> String {
    (chord.modifiers.sorted().map { String($0, radix: 16, uppercase: true) } + [text(chord.usage)])
        .joined(separator: "+")
}
