import Foundation

public struct AEFailure: Error, Equatable {
    public enum Kind: String, Equatable, Sendable, Codable {
        case timeout, notRunning, notPermitted, needsConsent, other
    }

    public let kind: Kind
    public let code: Int
    /// May come from the target app and contain a path; `LogRecord` removes paths before writing.
    public let message: String

    /// Maps an Apple Event Manager error code.
    public init(code: Int, message: String? = nil) {
        self.code = code
        let defaultMessage: String
        switch code {
        case -1712: (kind, defaultMessage) = (.timeout, "no reply within the timeout")
        case -600: (kind, defaultMessage) = (.notRunning, "the app is not running")
        case -1743: (kind, defaultMessage) = (.notPermitted, "automation permission refused")
        case -1744: (kind, defaultMessage) = (.needsConsent, "automation permission not granted yet")
        default: (kind, defaultMessage) = (.other, "Apple Event error \(code)")
        }
        self.message = message ?? defaultMessage
    }
}
