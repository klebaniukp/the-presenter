import EngineKit
import Foundation

/// The whole tool: parses, runs one subcommand and returns the exit code.
/// `directory` is where relative paths on the command line start.
public func run(arguments: [String], directory: URL, environment env: Environment) -> Int32 {
    let parsed: ParsedArguments
    do {
        parsed = try parseArguments(arguments, directory: directory)
    } catch {
        env.output("Usage error: \(error.message). See `keynote-spike --help`.")
        return ExitCode.usage
    }
    guard case .run(let command, let timeout) = parsed else {
        env.output(usage)
        return ExitCode.done
    }
    let session = Session(environment: env, timeout: timeout)
    do {
        return try session.perform(command)
    } catch let halt as Halt {
        env.output(halt.message)
        return halt.code
    } catch {
        env.output("Failed: \(error.localizedDescription)")
        return ExitCode.failed
    }
}

extension Session {
    func perform(_ command: Subcommand) throws -> Int32 {
        switch command {
        case .probe(let ask): try probe(ask: ask)
        case .open(let deck): try open(deck: deck)
        case .start(let slide): try start(from: slide)
        case .status: try status()
        case .next(let presses): try press(Keynote.showNext(via: presses.via), presses)
        case .previous(let presses): try press(Keynote.showPrevious(via: presses.via), presses)
        case .burst(let count, let via): try burst(count: count, via: via)
        case .goTo(let slide): try goTo(slide: slide)
        case .notes(let slide): try notes(slide: slide)
        case .endTest(let via): try endTest(via: via)
        case .export(let format, let out, let allStages):
            try export(format: format, out: out, allStages: allStages)
        case .watch(let seconds): try watch(seconds: seconds)
        case .stop(let via): try stop(via: via)
        case .freeze(let on): try freeze(on: on)
        case .table: try table()
        }
    }

    /// Reads the logs only; sends nothing.
    func table() throws -> Int32 {
        let log = try env.readLog()
        say(markdownTable(resultRows(from: log.records)))
        if log.unreadableLines > 0 { say("\(log.unreadableLines) unreadable line(s) in the run logs.") }
        return ExitCode.done
    }
}
