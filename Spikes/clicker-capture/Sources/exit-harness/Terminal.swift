import Foundation

// Stands between the harness and the tool, as a shell does: it owns the terminal and gives the tool a
// process group of its own in the foreground. If the tool led the session itself, its group would be
// an orphan, the kernel would drop Control-Z, and the case would prove nothing.

struct SpawnFailed: Error { let code: Int32 }

/// Starts this program again. `inSession`: in a session of its own, otherwise in a process group of its
/// own. `terminal` becomes its input and output; nothing else is passed on.
func startAgain(_ arguments: [String], terminal: Int32, inSession: Bool) throws -> pid_t {
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_init(&attributes)
    defer {
        posix_spawn_file_actions_destroy(&actions)
        posix_spawnattr_destroy(&attributes)
    }
    for stream in 0...2 { posix_spawn_file_actions_adddup2(&actions, terminal, Int32(stream)) }
    // Nothing ignored or blocked is inherited.
    var every = sigset_t()
    var none = sigset_t()
    sigfillset(&every)
    sigemptyset(&none)
    posix_spawnattr_setsigdefault(&attributes, &every)
    posix_spawnattr_setsigmask(&attributes, &none)
    posix_spawnattr_setpgroup(&attributes, 0)
    let group = inSession ? POSIX_SPAWN_SETSID : POSIX_SPAWN_SETPGROUP
    let flags = group | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT
    posix_spawnattr_setflags(&attributes, Int16(flags))

    let path = Bundle.main.executablePath ?? CommandLine.arguments[0]
    var texts = ([path] + arguments).map { strdup($0) } + [nil]
    defer { for text in texts { free(text) } }
    var pid: pid_t = 0
    let code = posix_spawn(&pid, path, &actions, &attributes, &texts, environ)
    guard code == 0 else { throw SpawnFailed(code: code) }
    return pid
}

/// The group of the tool, for the signal handler.
private nonisolated(unsafe) var toolGroup: pid_t = 0

func runTerminal(_ name: String, _ workspace: Workspace) throws -> Never {
    alarm(40)
    // TIOCSCTTY, which Swift does not import.
    guard ioctl(STDIN_FILENO, UInt(0x2000_7461), 0) == 0 else { throw SpawnFailed(code: errno) }
    signal(SIGTTOU, SIG_IGN)
    let tool = try startAgain(["--tool", name, workspace.id.uuidString], terminal: STDIN_FILENO, inSession: false)
    toolGroup = tool
    // A shell passes the hang-up on to its jobs.
    signal(SIGHUP) { _ in kill(-toolGroup, SIGHUP) }
    workspace.note("tool \(tool)")
    guard tcsetpgrp(STDIN_FILENO, tool) == 0 else { throw SpawnFailed(code: errno) }

    var status: Int32 = 0
    while waitpid(tool, &status, 0) < 0, errno == EINTR {}
    workspace.note("ended \(status)")
    tcsetpgrp(STDIN_FILENO, getpgrp())
    // What a shell would now read as its next command, also without a Return.
    var mode = termios()
    if tcgetattr(STDIN_FILENO, &mode) == 0 {
        mode.c_lflag &= ~tcflag_t(ICANON)
        withUnsafeMutableBytes(of: &mode.c_cc) { characters in
            characters[Int(VMIN)] = 0
            characters[Int(VTIME)] = 0
        }
        tcsetattr(STDIN_FILENO, TCSANOW, &mode)
        var buffer = [UInt8](repeating: 0, count: 256)
        workspace.note("left \(max(0, read(STDIN_FILENO, &buffer, buffer.count)))")
    }
    workspace.note("over")
    _exit(0)
}
