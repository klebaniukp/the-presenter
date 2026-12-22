import Foundation
import ShowSetup

let context = SetupContext.real()
let signals = context.trapInterrupts([SIGINT, SIGTERM]) {
    try? FileHandle.standardOutput.write(contentsOf: Data("interrupted\n".utf8))
    _exit(130) // at once: the main thread may be waiting at the prompt
}
exit(await runPresenterFonts(Array(CommandLine.arguments.dropFirst()), context))
