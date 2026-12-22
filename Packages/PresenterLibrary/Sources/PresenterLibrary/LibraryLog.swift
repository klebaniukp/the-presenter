import os

enum LibraryLog {
    /// Entry ids, issue ids, counts and timing only: never a title, a name or a path.
    static let logger = Logger(subsystem: "app.presenter", category: "library")
}
