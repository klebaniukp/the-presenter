import Foundation

/// One Apple Event as a pure value. It becomes a descriptor only in the sender.
///
/// Every code is written as in the sdef: four characters (`"Knst"`) or a number (`"0x00cc0018"`).
public struct AppleEvent: Sendable, Equatable {
    /// Readable name such as "show next", used in the results.
    public var name: String
    public var eventClass: String
    public var eventID: String
    public var direct: AEValue?
    public var params: [String: AEValue]

    public init(
        name: String, eventClass: String, eventID: String,
        direct: AEValue? = nil, params: [String: AEValue] = [:]
    ) {
        self.name = name
        self.eventClass = eventClass
        self.eventID = eventID
        self.direct = direct
        self.params = params
    }

    /// A read of an object or property: `core`/`getd`.
    public static func get(_ object: ObjectSpecifier, name: String) -> AppleEvent {
        AppleEvent(name: name, eventClass: "core", eventID: "getd", direct: .object(object))
    }
}

public indirect enum AEValue: Sendable, Equatable {
    case none, int(Int), real(Double), bool(Bool), text(String), enumCode(String), type(String)
    case file(URL), object(ObjectSpecifier), list([AEValue]), record([String: AEValue])
    /// Only in replies: a value of this descriptor type that EngineKit cannot represent, for example
    /// an object specifier by unique id. The command itself succeeded. It cannot be sent.
    case unsupported(String)
}

public indirect enum ObjectSpecifier: Sendable, Equatable {
    case application
    /// 1-based, as in AppleScript.
    case index(cls: String, Int, of: ObjectSpecifier)
    case property(String, of: ObjectSpecifier)
    case every(cls: String, of: ObjectSpecifier)
}
