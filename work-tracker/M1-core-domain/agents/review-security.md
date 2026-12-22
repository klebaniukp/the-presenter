# M1 security review: `PresenterCore`

Commit reviewed: `47286ec` (diff against `chore/p0.0-core-package`). Read-only; the only file written is this one.

**Verdict: no Blocking finding. Two Should fix, two Minor.** One crafted file crashes the app on every launch until the file is removed; everything else tried on the restore path held.

How it was run: the package was copied to a temporary folder outside the worktree, with a small executable (`probe`, debug build) that calls the real `ShowSnapshot`, `ShowReducer` and `ShowStateStore`. The copy was deleted afterwards. In the worktree, `swift test --package-path Packages/PresenterCore`: 72 tests passed.

## Findings

### S1. Should fix: a state file with a token near `UInt64.max` crashes the app, and every relaunch crashes again

`ShowSnapshot.swift:37` accepts any value:

    state.lastToken = saved.lastToken

`ShowDraft+Transitions.swift:3` then adds to it with trapping arithmetic, on every start of content and every end guard:

    state.lastToken += 1

Input: an otherwise valid version 1 file with `"lastToken":18446744073709551615` (the maximum), or `...614` (one less).

Result, **verified** (probe: decode, then `goLoop`, `goNextInQueue`; exit 133 is SIGTRAP):

    lastToken 18446744073709551615:  restored lastToken 18446744073709551615        -> exit 133 at the first start
    lastToken 18446744073709551614:  restored; start 1 ok, lastToken ...551615      -> exit 133 at the second start

The second case is worse: the show comes up and the crash happens at the next item.

Why it repeats: the file decodes, so `load` returns `.restored` and does not move it aside. The next launch restores the same token and the first start traps again (the combination is reasoned from the two runs; a relaunch loop was not run, as there is no app yet).

Likelihood: low. The app cannot count that far, and random damage is unlikely to hit those exact digits. It takes a crafted or hand-edited file, written by someone who can already write to the user's files. It is rated Should fix because the harm is a crash during a show that a restart does not cure, and the fix is small.

Fix: in `decode`, throw `.corrupt` when `lastToken` is above a bound no show can reach (for example `UInt64.max / 2`). The file is then moved aside like any other bad file. Add the case to the `errors` table.

Siblings: none found. This is the only arithmetic on stored values that can overflow (see "Checked and sound").

### S2. Should fix: `normalized()` lets finite but absurd durations through to the timers

`Show.swift:39-41` checks only for finite and positive:

    if let seconds = settings.endGuardSeconds, !(seconds.isFinite && seconds > 0) { copy.settings.endGuardSeconds = nil }
    let timeout = settings.transitionTimeoutSeconds
    if !(timeout.isFinite && timeout > 0) { copy.settings.transitionTimeoutSeconds = ShowSettings().transitionTimeoutSeconds }

Input: `"transitionTimeoutSeconds":1e300` or `1e-300` in the file. `showEdited(Show)` uses the same function, so a mistyped setting or a later remote reaches it too.

Result, **verified** (probe: decode, `goLoop`, print the `startTimer` seconds):

    1e300  -> [1e+300]     1e-300 -> [1e-300]     -1 -> [10.0]     0 -> [10.0]     1e400 -> corrupt

What follows:
- Very large: the timeout never fires. `ShowDraft+Transitions.swift:7` promises "Always arms a timeout, so a transition cannot stick"; with this value, a player that never answers leaves the curtain up until the operator acts. (Reasoned from the effect value.)
- `Duration.seconds(1e300)`, the obvious conversion for whoever writes the timer in M4, traps. **Verified**: "Double value cannot be converted to _Int128 because it is outside the representable range", exit 133. `1e19` does not trap there. The core itself does not trap; M4 does not exist yet.
- Very small: every start times out at once, so each item falls down the ladder to black. (Reasoned.)

Fix: limit both durations to a sensible range in `normalized()`, which already exists to "replace unusable durations".

### S3. Minor: the promise that the next save cannot destroy an unreadable file does not always hold

`ShowStateStore.swift:18`:

    /// Never throws: an unreadable file is moved aside, so the next save cannot destroy it.

`ShowStateStore.swift:26-27` returns `movedTo: nil` when the move fails, and `save` (line 14) does not look at that:

    let moved = (try? FileManager.default.moveItem(at: fileURL, to: aside)) != nil
    return .unreadable(error, movedTo: moved ? aside : nil)

Input: two unreadable files within the same second (the name has one-second resolution), or a clock set back to a second already used; then a save.

Result, **verified** (both loads with `now` = 100, second file containing `bad2-only-copy`):

    second load: corrupt movedTo nil
    after save:  show.json = {"savedAt":100,"state":...    show.json.unreadable-100 = bad1

`bad2-only-copy` is gone. The coder's U9 report had this as reasoned; it is now run. Likelihood is low and the loss is a file the app could not read anyway, though a file from a newer version takes the same path and is a good file.

Fix: on a name collision try another name (a counter or a UUID), and correct the comment for the case where the move still fails.

### S4. Minor: the log effect carries titles and source paths, and nothing in the code says not to log them

`ShowEffect.swift:29-30`:

    public struct LogEntry: Equatable, Sendable {
        public let event: ShowEvent

The spec says (contract 11): "`log` carries the whole event. The backend logs ids, not titles or paths". That rule is not in the source, and printing the entry prints everything.

Input: `showEdited(show)` with an item titled `Secret Title` from `/orig/client.pdf`.

Result, **verified** (`print(entry)`, shortened):

    LogEntry(event: ...showEdited(...Show(loop: Optional(...Item(id: ..., title: "Secret Title", ... originalPath: "/orig/client.pdf" ...

In the real app `originalPath` would normally contain the user name and client folder names, and `WORK_PLAN.md` M9 plans an "export logs" button. No log backend exists yet, so nothing leaks today. The free-text `reason` in `failed` and `preloadFailed` is carried too and may contain a path, depending on the player.

Fix: put the rule in a doc comment on `LogEntry`, or give `LogEntry` a description that prints only the event name and ids.

## Checked and sound

| Check | Result |
|---|---|
| Saved slide and count of `Int.min`, -1, 0, `Int.max`; `safeMode.slideCount` -5 | Verified: no trap. Start slide is clamped to at least 1, safe mode to 1. `Int.max` is passed to a primary player as is, so players must clamp to their own count (M4 to M6) |
| Is the restored show normalised? | Yes: `restore` builds `ShowState(show:)`, which calls `normalized()`. Zero and negative timeouts became 10 (verified); `1e400` is `corrupt` (verified) |
| Negative or too large `lastToken` | A `UInt64` cannot decode them (reasoned) |
| Queues of 10,000, 20,000 and 40,000 items | Verified, debug build: linear. At 40,000 (10 MB): encode 0.21 s, decode 0.24 s, reversing edit 0.02 s, 40,000 repeated ids 0.006 s, `goItem` 0.007 s |
| One million nested `[` | Verified: `corrupt`, no stack overflow |
| Endless failure loop after restore | Reasoned: `recover` only moves down the ladder |
| Moved-aside path | Reasoned: a suffix from an integer on the given URL, so it stays in the same folder. Existing files there are not overwritten (existing test `asideNameTaken`) |
| Symlink at the file URL | Verified: `save` replaces the link and leaves its target untouched |

## For later modules (not findings)

- **`libraryPath` and `SafeModeAssets.directory`.** The core checks nothing: `../../etc` and `/abs` were accepted (verified). It never opens them, so this is correct here. `PresenterLibrary` (M7) must own the check, in the one place that turns a stored path into a URL: reject absolute paths, `..` and links leading out of the root. That covers restored files as well as new imports. The LAN remote (v1.1) should send ids, not whole `Item` values with paths.
- **Who can read the state file.** A new file gets mode 644 (verified, with this Mac's umask), and it holds titles and `originalPath`. An existing file set to 600 stays 600 (verified). The core does not choose the location: the app (M9) should keep it under the user's `Library` folder, which is 700 on this Mac (verified), and not in a shared folder.
