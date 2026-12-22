import Foundation

/// Why a command does not start, and its exit code.
public struct Stop: Error, Equatable {
    public let code: Int32
    public let message: String

    public init(code: Int32, message: String) {
        self.code = code
        self.message = message
    }
}

/// Proof that `preflight` let a command pass. Nothing else can make one, and `CaptureSession` needs it.
public struct Clearance: Sendable {
    public enum Kind: Equatable, Sendable {
        case learn
        case exits(Exit)
        case listen(mapped: Bool)
        case seize(Exit?)
        case tap(swallow: Bool, exit: Exit?)
    }

    public let kind: Kind
    public let alias: String
    /// Nil only for `learn`.
    public let profile: Profile?
    public let limit: TimeLimit
    public let env: Environment
    public let asRoot: Bool

    /// The exit this run is to prove.
    var exit: Exit? {
        switch kind {
        case .exits(let exit): exit
        case .seize(let exit), .tap(_, let exit): exit
        case .learn, .listen: nil
        }
    }

    var isExclusive: Bool { if case .seize = kind { true } else { false } }

    /// Takes keys away from the other apps: a seize or a swallowing tap.
    var takesKeys: Bool {
        switch kind {
        case .seize, .tap(swallow: true, _): true
        case .learn, .exits, .listen, .tap(swallow: false, _): false
        }
    }

    /// Has an event tap: the tap command, and the witness of row 4 with its control run.
    var hasTap: Bool {
        switch kind {
        case .tap, .seize(nil), .listen(mapped: false): true
        case .learn, .exits, .listen(mapped: true), .seize(_?): false
        }
    }

    func condition(transport: String?) -> Condition {
        let held = "seized-\(asRoot ? "root" : "user")"
        let route =
            switch kind {
            case .learn: "shared"
            case .exits(let exit): "shared/\(exit.rawValue)"
            case .listen(let mapped): mapped ? "mapping" : "shared"
            case .seize(let exit?): "\(held)/\(exit.rawValue)"
            case .seize(nil): asRoot ? "root" : "user"
            case .tap(_, let exit?): "tap/\(exit.rawValue)"
            case .tap(_, nil): "tap"
            }
        return Condition(clicker: alias, transport: transport ?? unknownTransport, route: route, env: env.rawValue)
    }

    fileprivate init(
        kind: Kind, alias: String, profile: Profile?, limit: TimeLimit, env: Environment, asRoot: Bool
    ) {
        self.kind = kind
        self.alias = alias
        self.profile = profile
        self.limit = limit
        self.env = env
        self.asRoot = asRoot
    }
}

private let unknownTransport = "unknown"

/// Everything that must hold before a command may open its first device. Opens nothing itself.
///
/// `mappingSet`: whether a key mapping is set for the clicker, nil if that could not be read; only
/// `listen` asks. `permission` is asked last, and only checks: it never requests. So does `accessibility`,
/// after it and only for a swallowing tap: creating one without it would prompt. It names the check that said
/// no; nil: allowed.
public func preflight(
    _ command: Command, asRoot: Bool, profile: Profile?, records: [Record], mappingSet: () -> Bool?,
    permission: () -> Bool, accessibility: () -> String? = { "not checked" }
) throws(Stop) -> Clearance {
    if asRoot, !command.allowedAsRoot { throw Stop(code: 2, message: "refused: only seize may run under sudo") }
    let kind: Clearance.Kind
    let alias: String
    let options: RunOptions
    switch command {
    case .learn(let name, let given): (kind, alias, options) = (.learn, name, given)
    case .exits(let name, let exit, let given): (kind, alias, options) = (.exits(exit), name, given)
    case .listen(let name, let mapped, let given): (kind, alias, options) = (.listen(mapped: mapped), name, given)
    case .seize(let name, let exit, let given): (kind, alias, options) = (.seize(exit), name, given)
    case .tap(let name, let swallow, let exit, let given):
        // Otherwise a tap that cannot swallow would prove the exits of one that can.
        guard swallow || exit == nil else { throw Stop(code: 2, message: "refused: --exit needs --swallow") }
        (kind, alias, options) = (.tap(swallow: swallow, exit: exit), name, given)
    default: throw Stop(code: 2, message: "this command opens no device")
    }
    guard let limit = TimeLimit(seconds: options.seconds) else {
        throw Stop(code: 2, message: "refused: the time limit is 5 to 300 seconds")
    }
    if case .seize(_?) = kind, options.seconds > RunOptions.unprovenSeconds {
        throw Stop(code: 2, message: "refused: --exit runs take at most \(RunOptions.unprovenSeconds) seconds")
    }
    if case .tap(_, _?) = kind, options.seconds > RunOptions.unprovenSeconds {
        throw Stop(code: 2, message: "refused: --exit runs take at most \(RunOptions.unprovenSeconds) seconds")
    }
    if kind != .learn, profile?.alias != alias {
        throw Stop(code: 2, message: "\(alias) is not learned: clicker-spike learn \(alias)")
    }
    let locks = locked(
        command, asRoot: asRoot, clicker: alias, transport: profile?.transport ?? unknownTransport, records: records)
    guard locks.isEmpty else { throw Stop(code: 2, message: lockMessage(locks, alias: alias)) }
    if case .listen(let mapped) = kind {
        guard let isSet = mappingSet() else {
            throw Stop(
                code: 2, message: "refused: the key mapping of \(alias) cannot be read. Is it connected and awake?")
        }
        if mapped, !isSet { throw Stop(code: 2, message: "refused: --mapped, but no key mapping is set") }
        if !mapped, isSet { throw Stop(code: 2, message: "refused: a key mapping is set for \(alias), undo it first") }
    }
    guard permission() else {
        throw Stop(code: 3, message: "Input Monitoring is not allowed for this Terminal: clicker-spike access --ask")
    }
    if case .tap(swallow: true, _) = kind, let check = accessibility() {
        throw Stop(
            code: 3,
            message: "Accessibility is not allowed for this Terminal (\(check) says no): System Settings, "
                + "Privacy & Security, Accessibility; then restart Terminal")
    }
    return Clearance(
        kind: kind, alias: alias, profile: kind == .learn ? nil : profile, limit: limit, env: options.env,
        asRoot: asRoot)
}
