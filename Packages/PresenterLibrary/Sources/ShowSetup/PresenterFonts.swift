/// The exit codes of `presenter-fonts`.
enum ExitCode {
    static let success: Int32 = 0
    static let missing: Int32 = 1
    static let unusable: Int32 = 2 // a usage error, or a list or a deck that cannot be read
}

/// Runs `presenter-fonts` with the arguments after the program's name and returns its exit code.
public func runPresenterFonts(_ arguments: [String], _ context: SetupContext) async -> Int32 {
    guard arguments.first == "check" else {
        context.print(CheckOptions.usage)
        return ExitCode.unusable
    }
    do {
        return runCheck(try CheckOptions(parsing: arguments.dropFirst()), context)
    } catch {
        context.print("error: \(error.message)")
        context.print(CheckOptions.usage)
        return ExitCode.unusable
    }
}
