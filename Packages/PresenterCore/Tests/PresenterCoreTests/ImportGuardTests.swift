import Foundation
import Testing

/// PresenterCore must stay platform-neutral so a Windows port stays possible.
/// Adding a module to `allowed` is a deliberate decision.
private let allowed: Set<String> = ["Foundation"]

private func importedModules(in source: String) -> [String] {
    // Comments become line breaks. Line comments and strings are matched too, so a "/*"
    // inside one of them does not swallow the real imports that follow.
    let code = source.replacing(/"(?:\\.|[^"\\\n])*"|\/\/.*|\/\*[\s\S]*?\*\//, with: "\n")
    let pattern = /(?:^|;)\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?`?(\w+)/
        .anchorsMatchLineEndings()
    return code.matches(of: pattern).map { String($0.output.1) }
}

@Test(arguments: [
    ("import AppKit", "AppKit"),
    ("  import IOKit.hid", "IOKit"),
    ("@preconcurrency import AppKit", "AppKit"),
    ("public import Cocoa", "Cocoa"),
    ("import class AppKit.NSWindow", "AppKit"),
    ("import Foundation; import IOKit", "IOKit"),
    ("#if os(macOS)\nimport AppKit\n#endif", "AppKit"),
    ("import `AppKit`", "AppKit"),
    ("/* ui */ import AppKit", "AppKit"),
    ("import /* ui */ AppKit", "AppKit"),
    ("@preconcurrency/**/import AppKit", "AppKit"),
    ("// Sources/*\nimport AppKit\n/* end */", "AppKit"),
    ("let glob = \"/*\"\nimport AppKit\n/* end */", "AppKit"),
])
func scannerFindsImport(source: String, module: String) {
    #expect(importedModules(in: source).contains(module))
}

@Test func scannerIgnoresComments() {
    #expect(importedModules(in: "// import AppKit\n/// import IOKit") == [])
    #expect(importedModules(in: "/* import AppKit */\n/*\nimport IOKit\n*/") == [])
}

@Test func coreImportsOnlyAllowedModules() throws {
    let sources = URL(filePath: #filePath)
        .deletingLastPathComponent()  // PresenterCoreTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // PresenterCore
        .appending(path: "Sources/PresenterCore")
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
