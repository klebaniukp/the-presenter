import Testing

@testable import ClickerKit

private func note(_ row: String, _ yes: Bool, _ text: String = "", run: String? = nil, pressed: Int? = nil) -> Command {
    .note(row: row, yes: yes, run: run, pressed: pressed, text: text)
}

@Test(arguments: [
    (["--help"], Command.help),
    (["table"], .table),
    (["self-check"], .selfCheck),
    (["list"], .list(elements: false)),
    (["list", "--elements"], .list(elements: true)),
    (["access"], .access(ask: false)),
    (["access", "--ask"], .access(ask: true)),
    (["learn", "C1"], .learn(alias: "C1", RunOptions())),
    (
        ["exits", "C2", "--exit", "control-c", "--seconds", "5"],
        .exits(alias: "C2", .controlC, RunOptions(seconds: 5))
    ),
    (["exits", "C1", "--exit", "crash"], .exits(alias: "C1", .crash, RunOptions())),
    (
        ["listen", "C1", "--seconds", "300", "--env", "karabiner"],
        .listen(alias: "C1", mapped: false, RunOptions(seconds: 300, env: .karabiner))
    ),
    (["listen", "C10", "--env", "none"], .listen(alias: "C10", mapped: false, RunOptions())),
    (["listen", "C1", "--mapped"], .listen(alias: "C1", mapped: true, RunOptions())),
    (["seize", "C1"], .seize(alias: "C1", exit: nil, RunOptions())),
    (["seize", "C1", "--exit", "time"], .seize(alias: "C1", exit: .time, RunOptions(seconds: 10))),
    (
        ["seize", "C1", "--exit", "stuck", "--seconds", "10", "--env", "options"],
        .seize(alias: "C1", exit: .stuck, RunOptions(seconds: 10, env: .options))
    ),
    (
        ["seize", "C1", "--exit", "control-c", "--seconds", "5"],
        .seize(alias: "C1", exit: .controlC, RunOptions(seconds: 5))
    ),
    (["seize", "C1", "--exit", "hangup"], .seize(alias: "C1", exit: .hangup, RunOptions(seconds: 10))),
    (["seize", "C1", "--seconds", "11"], .seize(alias: "C1", exit: nil, RunOptions(seconds: 11))),
    (["tap", "C1"], .tap(alias: "C1", swallow: false, exit: nil, RunOptions())),
    (["tap", "C1", "--swallow"], .tap(alias: "C1", swallow: true, exit: nil, RunOptions())),
    (
        ["tap", "C1", "--swallow", "--exit", "time"],
        .tap(alias: "C1", swallow: true, exit: .time, RunOptions(seconds: 10))
    ),
    (
        ["tap", "C1", "--exit", "stuck", "--swallow", "--seconds", "7"],
        .tap(alias: "C1", swallow: true, exit: .stuck, RunOptions(seconds: 7))
    ),
    (["note", "0", "yes"], note("0", true)),
    (["note", "11", "no", "a flash | twice"], note("11", false, "a flash | twice")),
    (["note", "3", "--run", "r1", "yes"], note("3", true, run: "r1")),
    (["note", "6", "yes", "fine", "--pressed", "40", "--run", "r1"], note("6", true, "fine", run: "r1", pressed: 40)),
    (["note", "8", "--pressed", "0", "no"], note("8", false, pressed: 0)),
])
func argumentsAreParsed(arguments: [String], expected: Command) throws {
    #expect(try parseArguments(arguments) == expected)
}

@Test(arguments: [
    [], ["help"], ["latency"], ["table", "x"], ["--help", "x"], ["self-check", "x"],
    ["list", "x"], ["list", "--elements", "--elements"], ["list", "--seconds", "5"], ["access", "yes"],
    ["learn"], ["learn", "c1"], ["learn", "C0"], ["learn", "C"], ["learn", "../C1"], ["learn", "C1/x"],
    ["learn", "--seconds", "5", "C1"], ["learn", "C1", "x"], ["learn", "C1", "--stuck"],
    ["exits", "C1"], ["exits", "C1", "--exit"], ["exits", "C1", "--exit", "key"],
    ["listen", "C1", "--seconds", "0"], ["listen", "C1", "--seconds", "4"], ["listen", "C1", "--seconds", "301"],
    ["listen", "C1", "--seconds", "never"], ["listen", "C1", "--seconds"], ["listen", "C1", "--env", "plain"],
    ["listen", "C1", "--seconds", "5", "--seconds", "6"],
    ["seize", "C1", "--swallow"], ["seize", "C1", "--stuck"], ["tap"], ["tap", "C1", "--mapped"],
    ["seize", "C1", "--exit"], ["seize", "C1", "--exit", "crash"], ["seize", "C1", "--exit", "terminate"],
    ["seize", "C1", "--exit", "time", "--seconds", "11"], ["seize", "C1", "--exit", "stuck", "--seconds", "60"],
    ["tap", "C1", "--exit", "time"], ["tap", "C1", "--swallow", "--exit", "control-c"],
    ["tap", "C1", "--swallow", "--exit", "time", "--seconds", "11"], ["listen", "C1", "--exit", "time"],
    ["note"], ["note", "1"], ["note", "12", "yes"], ["note", "8K", "yes"], ["note", "1", "maybe"],
    ["note", "1", "yes", "two", "texts"], ["note", "1", "yes", "--run"],
    ["note", "1", "--run", "a", "--run", "b", "yes"], ["note", "6", "yes", "--pressed"],
    ["note", "6", "yes", "--pressed", "-1"], ["note", "6", "yes", "--pressed", "many"],
])
func wrongArgumentsAreRefused(arguments: [String]) {
    #expect(throws: UsageError.self) { try parseArguments(arguments) }
}

@Test func onlySeizeMayRunAsRoot() throws {
    #expect(try parseArguments(["seize", "C1"]).allowedAsRoot)
    #expect(try parseArguments(["seize", "C1", "--exit", "time"]).allowedAsRoot)
    let others = [
        ["--help"], ["list"], ["self-check"], ["access", "--ask"], ["learn", "C1"], ["exits", "C1", "--exit", "time"],
        ["listen", "C1"], ["tap", "C1", "--swallow"], ["note", "3", "yes"], ["table"],
    ]
    for arguments in others {
        #expect(try !parseArguments(arguments).allowedAsRoot, "\(arguments)")
    }
}
