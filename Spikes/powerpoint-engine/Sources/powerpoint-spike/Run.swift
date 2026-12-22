import EngineKit
import Foundation

let permissionHelp = """
    Permission missing. System Settings > Privacy & Security > Automation: allow the terminal app to \
    control Microsoft PowerPoint, or run probe --ask.
    """

extension Session {
    /// Runs a parsed subcommand and returns the exit code: 0 done, 1 failed, 3 permission missing.
    func run(_ command: Command, runs: URL) -> Int32 {
        var session = self
        session.subcommand = command.name
        return session.perform(command, runs: runs)
    }

    private func perform(_ command: Command, runs: URL) -> Int32 {
        do throws(CommandError) {
            switch command {
            case .help: print(usage)
            case .probe(let ask): try probe(ask: ask)
            case .open(let deck): try open(deck)
            case .start(let from, let type, let moveTo): try start(from: from, type: type, moveTo: moveTo)
            case .status: try status()
            case .next(let count, let every): try step("next", PPT.goToNextSlide, count: count, every: every)
            case .previous(let count, let every):
                try step("previous", PPT.goToPreviousSlide, count: count, every: every)
            case .burst(let count): try burst(count: count)
            case .goto(let slide): try goto(slide)
            case .notes(let slide): try notes(slide)
            case .endTest: try endTest()
            case .export(let format, let out): try export(format, to: out)
            case .watch(let seconds): try watch(seconds: seconds)
            case .stop: try stop()
            case .table: try table(runs: runs)
            case .clicks(let deck): try clicks(deck)
            }
            return 0
        } catch {
            switch error {
            case .failed(let message):
                print("error: \(message)")
                return 1
            case .event(let name, let failure):
                print("error: \(name): \(describe(failure))")
                return 1
            case .permission(let failure):
                print("error: \(describe(failure))")
                print(permissionHelp)
                return 3
            }
        }
    }

    private func table(runs: URL) throws(CommandError) {
        let log: (records: [LogRecord], unreadableLines: Int)
        do {
            log = try RunLog.read(directory: runs)
        } catch {
            throw .failed("cannot read the run logs: \(error.localizedDescription)")
        }
        print(markdownTable(resultRows(from: log.records)).trimmingCharacters(in: .newlines))
        if log.unreadableLines > 0 { print("\(log.unreadableLines) unreadable line(s) in the logs") }
    }
}
