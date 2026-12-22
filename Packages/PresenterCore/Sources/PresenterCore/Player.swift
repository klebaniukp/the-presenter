/// Where a PDF page carries speaker notes beside the slide (Beamer's "show notes on second screen").
public enum PDFNotesPlacement: String, Codable, Sendable, CaseIterable { case right, left, top, bottom }

public struct MediaTime: Equatable, Sendable {
    public var elapsed: Double
    public var duration: Double
    public init(elapsed: Double, duration: Double) { self.elapsed = elapsed; self.duration = duration }
}

/// Why a player cannot play. `reason` goes to the operator: no titles, no paths.
public enum PlayerError: Error, Equatable, Sendable {
    case fileMissing, unreadable, passwordProtected, empty, unsupported, tooSlow, stopped
    case other(String)

    public var reason: String {
        switch self {
        case .fileMissing: "file missing"
        case .unreadable: "file cannot be read"
        case .passwordProtected: "file needs a password"
        case .empty: "nothing to show in the file"
        case .unsupported: "format not supported"
        case .tooSlow: "slide not ready in time"
        case .stopped: "stopped"
        case .other(let text): text
        }
    }
}

public typealias PlayerEventSink = @MainActor (PlayerEvent) -> Void

@MainActor public protocol Player: AnyObject {
    var slideCount: Int? { get }
    var position: Position? { get }
    var mediaTime: MediaTime? { get }
    var isMuted: Bool { get set }
    func preload() async throws(PlayerError)
    func start(at slide: Int, loops: Bool, events: @escaping PlayerEventSink)
    func next()
    func previous()
    func goTo(slide: Int)
    func stop()
    func notes(for slide: Int) async -> String?
}
