import Foundation
import Testing

/// The session has no windows of its own: AppKit stays out. Adding a module here is a deliberate decision.
private let allowed: Set<String> = ["Darwin", "Foundation", "Observation", "os", "PresenterCore", "PresenterLibrary"]

// The scanner of PresenterCore's `ImportGuardTests`, where it has tests of its own.
private func importedModules(in source: String) -> [String] {
    // Comments become line breaks. Line comments and strings are matched too, so a "/*"
    // inside one of them does not swallow the real imports that follow.
    let code = source.replacing(/"(?:\\.|[^"\\\n])*"|\/\/.*|\/\*[\s\S]*?\*\//, with: "\n")
    let pattern = /(?:^|;)\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?`?(\w+)/
        .anchorsMatchLineEndings()
    return code.matches(of: pattern).map { String($0.output.1) }
}

@Test func theSessionImportsOnlyAllowedModules() throws {
    let sources = URL(filePath: #filePath)
        .deletingLastPathComponent()  // PresenterSessionTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // PresenterSession
        .appending(path: "Sources/PresenterSession")
    let walker = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    var scanned = 0
    for case let file as URL in walker where file.pathExtension == "swift" {
        scanned += 1
        for module in importedModules(in: try String(contentsOf: file, encoding: .utf8)) {
            #expect(allowed.contains(module), "\(file.lastPathComponent) imports \(module)")
        }
    }
    #expect(scanned > 0)
}
