import os

enum PlayerLog {
    /// Kind, slide number and timing only: never a title or a path.
    static let logger = Logger(subsystem: "app.presenter", category: "players")
}
