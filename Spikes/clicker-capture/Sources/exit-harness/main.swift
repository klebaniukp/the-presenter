// Runs the real signals, timers, watchdog and typed input of `clicker-spike` with made-up devices, each
// case in a terminal of its own. It cannot open a device, and it proves nothing about one: `runs/` is
// never touched, so it unlocks nothing.
import Foundation

private func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data("\(text)\n".utf8))
    exit(2)
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    if arguments.isEmpty {
        setvbuf(stdout, nil, _IOLBF, 0)
        var failed = 0
        for test in cases where try !run(test) { failed += 1 }
        print(failed == 0 ? "all \(cases.count) cases as expected" : "\(failed) of \(cases.count) cases FAILED")
        exit(failed == 0 ? 0 : 1)
    }
    // Only for the harness itself.
    guard arguments.count == 3, let test = cases.first(where: { $0.name == arguments[1] }),
        let id = UUID(uuidString: arguments[2])
    else { fail("usage: exit-harness (no arguments)") }
    switch arguments[0] {
    case "--terminal": try runTerminal(test.name, Workspace(id: id))
    case "--tool": try runChild(test, Workspace(id: id))
    default: fail("usage: exit-harness (no arguments)")
    }
} catch {
    fail("\(error)")
}
