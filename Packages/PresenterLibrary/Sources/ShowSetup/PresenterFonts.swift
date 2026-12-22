/// The exit codes of `presenter-fonts`.
enum ExitCode {
    static let success: Int32 = 0
    static let missing: Int32 = 1 // of `check`
    static let incomplete: Int32 = 1 // of `install`: a font was kept as it was, or could not be written
    static let unusable: Int32 = 2 // a usage error, or something that cannot be read, fetched or accepted as it is
    static let notAccepted: Int32 = 3 // the licence
    static let interrupted: Int32 = 130
}

/// Runs `presenter-fonts` with the arguments after the program's name and returns its exit code.
public func runPresenterFonts(_ arguments: [String], _ context: SetupContext) async -> Int32 {
    switch arguments.first {
    case "check":
        do {
            return runCheck(try CheckOptions(parsing: arguments.dropFirst()), context)
        } catch {
            context.print("error: \(error.message)")
            context.print(CheckOptions.usage)
            return ExitCode.unusable
        }
    case "install":
        return await runInstall(arguments.dropFirst(), context)
    default:
        context.print(CheckOptions.usage)
        context.print(InstallOptions.usage)
        return ExitCode.unusable
    }
}
