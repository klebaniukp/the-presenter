import ClickerKit
import Foundation

/// What the parent does to the child, and when.
enum Trigger: Sendable {
    case none
    /// A byte or text typed in the terminal.
    case type(String)
    case terminate
    case closeTerminal
}

/// When the trigger comes, and from when the time is measured.
enum Moment: Sendable {
    /// The keyboards are open, nothing is typed yet.
    case proof
    /// The clicker is open for the run.
    case running
    /// The child did it to itself, and noted it.
    case struck
}

enum Ending: Sendable {
    case exit(Int32)
    case signal(Int32)
    /// Swift's crash reporter asks for a key; the parent then ends it.
    case crashPrompt
}

/// What the made-up devices do in the child besides the usual.
enum Fault: Sendable {
    case none, blockMain, blockTap, blockClose, trap, goAway
    case raise(Int32)
}

struct Case: Sendable {
    let name: String
    let command: Command
    var trigger = Trigger.none
    var moment = Moment.running
    var fault = Fault.none
    var keepsCrashReporter = false
    let ending: Ending
    /// Seconds from the moment to the end.
    let within: ClosedRange<Double>
    /// The last exit logged.
    var fired: Exit?
    /// Every device that was opened has to be closed.
    var closesAll = true
    /// Typed one after the other, each as soon as the text before it has appeared.
    var typed: [(after: String, text: String)] = []
}

private func shared(_ exit: Exit, _ seconds: Int = 10) -> Command {
    .exits(alias: "C1", exit, RunOptions(seconds: seconds))
}
private func seized(_ exit: Exit, _ seconds: Int = 10) -> Command {
    .seize(alias: "C1", exit: exit, RunOptions(seconds: seconds))
}
private func swallowing(_ exit: Exit, _ seconds: Int = 10) -> Command {
    .tap(alias: "C1", swallow: true, exit: exit, RunOptions(seconds: seconds))
}

private func soon(_ seconds: Double) -> ClosedRange<Double> { 0...seconds }

let cases: [Case] = [
    Case(name: "time, shared", command: shared(.time, 5), ending: .exit(0), within: 5...6, fired: .time),
    Case(name: "time, seize", command: seized(.time, 5), ending: .exit(0), within: 5...6, fired: .time),
    Case(name: "time, tap", command: swallowing(.time, 5), ending: .exit(0), within: 5...6, fired: .time),
    Case(
        name: "control-c, shared", command: shared(.controlC), trigger: .type("\u{03}"), ending: .exit(0),
        within: soon(1), fired: .controlC),
    Case(
        name: "control-c, seize", command: seized(.controlC), trigger: .type("\u{03}"), ending: .exit(0),
        within: soon(1), fired: .controlC),
    Case(
        name: "terminate", command: shared(.terminate), trigger: .terminate, ending: .exit(0), within: soon(1),
        fired: .terminate),
    Case(
        name: "hangup", command: shared(.hangup), trigger: .closeTerminal, ending: .exit(0), within: soon(1),
        fired: .hangup),
    Case(
        name: "control-c, during the proof", command: shared(.controlC), trigger: .type("\u{03}"), moment: .proof,
        ending: .exit(1), within: soon(1)),
    Case(
        name: "terminate, during the proof", command: shared(.terminate), trigger: .terminate, moment: .proof,
        ending: .exit(1), within: soon(1)),
    Case(
        name: "hangup, during the proof", command: shared(.hangup), trigger: .closeTerminal, moment: .proof,
        ending: .exit(1), within: soon(1)),
    // `--exit stuck` blocks the thread a second after the open. The watchdog counts from the last beat, up to
    // 0.25 s before that.
    Case(
        name: "stuck-capture, shared", command: shared(.stuck), ending: .exit(1), within: 2.7...5, fired: .stuck,
        closesAll: false),
    Case(
        name: "stuck-capture, seize", command: seized(.stuck), ending: .exit(1), within: 2.7...5, fired: .stuck,
        closesAll: false),
    Case(
        name: "stuck-main", command: shared(.time), moment: .struck, fault: .blockMain, ending: .exit(1),
        within: 1.7...4, fired: .stuck, closesAll: false),
    Case(
        name: "stuck-tap", command: swallowing(.time), moment: .struck, fault: .blockTap, ending: .exit(1),
        within: 1.7...4, fired: .stuck, closesAll: false),
    Case(
        name: "stuck-close", command: seized(.controlC), trigger: .type("\u{03}"), fault: .blockClose,
        ending: .exit(1), within: 1...2, fired: .stuck, closesAll: false),
    // `--exit crash` aborts a second after the open.
    Case(
        name: "crash", command: shared(.crash), ending: .signal(SIGABRT), within: 1...2, fired: .crash,
        closesAll: false),
    Case(
        name: "trap", command: seized(.time), moment: .struck, fault: .trap, ending: .signal(SIGTRAP),
        within: soon(1), closesAll: false),
    Case(
        name: "control-backslash", command: shared(.time), trigger: .type("\u{1C}"), ending: .signal(SIGQUIT),
        within: soon(1), closesAll: false),
] + [(SIGILL, "SIGILL"), (SIGSEGV, "SIGSEGV"), (SIGBUS, "SIGBUS"), (SIGFPE, "SIGFPE")].map { number, name in
    // The crash signals that no other case brings about.
    Case(
        name: name, command: shared(.time), moment: .struck, fault: .raise(number), ending: .signal(number),
        within: soon(1), closesAll: false)
} + [
    Case(
        name: "control-z", command: shared(.time, 5), trigger: .type("\u{1A}"), ending: .exit(0), within: 4...6,
        fired: .time),
    // The last text has no Return: it would stay in the terminal's input.
    Case(
        name: "typed-proof", command: shared(.time, 5), ending: .exit(0), within: 5...6, fired: .time,
        typed: [("You have 60 s", "go\n"), ("Open shared", "more")]),
    Case(
        name: "typed-skip", command: .learn(alias: "C1", RunOptions(seconds: 10)), ending: .exit(0), within: soon(5),
        typed: [("Press Black", "skip\n"), ("Hold Next", "skip\n")]),
    Case(
        name: "return, shared", command: shared(.time, 5), fault: .goAway, ending: .exit(0), within: 5...6,
        fired: .time),
    Case(
        name: "return, seize", command: seized(.time, 5), fault: .goAway, ending: .exit(0), within: 5...6,
        fired: .time),
    // The control: as `trap`, with the crash signals as Swift had them.
    Case(
        name: "reporter (control)", command: seized(.time), moment: .struck, fault: .trap, keepsCrashReporter: true,
        ending: .crashPrompt, within: soon(15), closesAll: false),
]
