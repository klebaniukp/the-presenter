import Foundation
import KeynoteSpikeKit

// Top-level code runs on the main thread, which keeps the focus readings true.
let arguments = Array(CommandLine.arguments.dropFirst())
let directory = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
exit(run(arguments: arguments, directory: directory, environment: liveEnvironment(arguments: arguments)))
