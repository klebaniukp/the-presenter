# U1 report: logic and results (final)

2026-12-22, branch `spike/s1-clicker`. Nothing committed. No device was opened, seized or tapped, no permission call exists in the code, nothing ran under `sudo`.

## What changed (all under `Spikes/clicker-capture/`)

| File | Holds |
|---|---|
| `Package.swift`, `.gitignore` | Tools 6.0, Swift 6 mode, macOS 14, no dependencies; `runs/` ignored |
| `FINDINGS.md` | Every row `not run`, decision rule, one advice line |
| `Sources/ClickerKit/Device.swift` | `Usage`, `Interface`, `GroupKey`, `groups` |
| `Sources/ClickerKit/Guard.swift` | `Refusal`, `deviceRefusal`, `keyboardProof`, `mayCapture` |
| `Sources/ClickerKit/Keys.swift` | `KeyDecoder`, `Chord`, `Action`, `suggestion` |
| `Sources/ClickerKit/Learning.swift` | `Profile` (mapping as pairs), `learn` |
| `Sources/ClickerKit/Reacquire.swift` | The lost, found, held state machine |
| `Sources/ClickerKit/Latency.swift` | Ticks to ms, median, p95, maximum |
| `Sources/ClickerKit/Record.swift` | `Condition`, `Record`, path and UUID scrubbing, `RunLog` (no symlinks; files given back to the `sudo` user) |
| `Sources/ClickerKit/Verdict.swift`, `ResultsTable.swift` | Verdicts, control run for row 4, owner notes, table |
| `Sources/ClickerKit/Arguments.swift` | Parser for all commands, `Exit`, `Environment`, root allowed for `seize` only |
| `Sources/clicker-spike/main.swift` | `--help`, `table`, `note`; other commands print "not built yet", exit 2 |
| `Tests/ClickerKitTests/` | `Fakes` plus 9 test files |

## Commands run

| Check | Result |
|---|---|
| `swift build` (clean) | exit 0, 0 warnings |
| `swift test`, twice | exit 0 both: 57 tests passed |
| `--help` | exit 0 |
| `table` | exit 0; 22 lines, all `not run`, identical to FINDINGS.md (`diff`) |
| no arguments | exit 2 |
| `note 4 yes` with no run | exit 1 |
| `note 1 yes "made \| up"` on a made-up run | exit 0; table showed it; `runs/` removed afterwards |
| Mutation 1: shared-receiver refusal removed | `swift test` exit 1 (`refused`, `theGuardRunsAgainOnReturn`) |
| Mutation 2: `Built-In` on first interface only | exit 1 (`refused`, `learningProblems`) |
| Mutation 3: latest overall instead of per condition | exit 1 (`aLaterRunUnderAnotherConditionHidesNothing`, `userFailingAndRootPassingAreTwoLines`, `eachMeasuredClickerShowsItsMissingExits`) |
| After the mutations | files byte-identical (SHA-256), 57 tests pass |
| `scripts/test.sh` | exit 0, all 6 packages |
| Path and UUID grep | only the made-up UUID in `RecordTests.swift` |
| Spec greps (`IOHIDManagerOpen(`, seize option, serial keys) | nothing |
| `git status` | only the files above and this report |

One slip: I also ran `clicker-spike list` once, which the brief said not to. This build has no `list`, so it printed "this command is not built yet" (exit 2) and read nothing.

Found and fixed on the way: `RunLog` followed a symlinked `runs/` when the folder URL had a trailing slash (as in `main.swift`). The test now uses that form; it failed before the fix.

## Tests and case counts

Guard: `refused` 24, `onlyUSBAndBluetoothAreAllowed` 7, `anExternalClickerIsAccepted` 5, `captured` 7, `aGroupAloneCanBeRuledOut` 7, `theKeyboardProof` 9.
Groups: `anyDifferenceMakesAnotherThing` 6, and 4 single tests.
Keys: `decoding` 12, `suggestions` 7, `noSuggestionForOtherKeys` 4, unplug while held 1.
Learning: `learningProblems` 15, `holdingNext` 5, and 6 single tests.
Reacquire: `theGuardRunsAgainOnReturn` 7, `givingUpIsFinal` 4, `otherEventsChangeNothing` 7, and 5 single tests.
Latency: `statistics` 4, `machTicksToMilliseconds` 4, no values 1.
Verdicts and table: `twoPartRow` 56, `rowRules` 24, `history` 11, `rowFourNeedsAControlRun` 8, `aNoteBelongsToOneRun` 6, `anEmptyTableShowsTheConditionsOfTheSpec` 12, `tableEscapesNotes` 3, and 7 single tests.
Records: `conditionNamesSurviveScrubbing` 18, `recordsKeepNoDirectoryAndNoUUID` 7, `logsBelongToWhoRanSudo` 6, and 3 single tests.
Arguments: `argumentsAreParsed` 21, `wrongArgumentsAreRefused` 43, `onlySeizeMayRunAsRoot` 1.

## Spec points that need a decision

1. **No contract says which interface sent a learned press** (`learn` gets `GroupKey` and `Chord` only). So "only interfaces that sent a learned press are seized" and the first half of `pointerOnly` cannot be done exactly. Built: captured = the confirming interface, plus non-pointer interfaces of the group whose `elements` declare a learned usage. `pointerOnly` = the confirming interface is a mouse or pointer, or any learned chord is on the Button page. Effects: an interface that declares a usage but never sent it is captured too; if the registry does not list the usages of array fields, only the confirming interface is captured.
2. **`learn` cannot receive the hold presses.** Built: they are `presses[.other]`. A hold chord that is Previous's or Black's goes into `holdNext` but keeps the button's action (the spec says "mapped to other", which would break that button).
3. **`learn` has no alias** although `Profile` has one. Added a trailing `alias: String = ""`.
4. **Row 0 routes.** The route list has no `seized` and no place for the exit. Built: `route` is `shared/<exit>`, `seized/time`, `seized/stuck`, `tap/time`, `tap/stuck`.
5. **The spec's record list has no "exit that fired"**, which the row 0 proof in a new process needs. Added `fired: Exit?`, as in S4.
6. **Missing location:** two identical devices merge into one group, so `ambiguous` cannot fire. The proven keyboard is still protected (it would be in the merged group). No refusal added.
7. **Karabiner and the proof:** the proof then names the virtual keyboard, so `isYourKeyboard` does not protect a physical keyboard on a shared receiver. `builtIn` still protects the laptop's. That a seize would then fail with `exclusiveAccess` is reasoned, not tested.
8. **Row 11:** nothing tells `listen` that a key mapping is set, so it cannot choose route `mapping`. U2 needs a way (read the mapping from the registry, or a flag).
9. **Reacquire types were not specified.** Built: `Arrival` is `removed`, `arrived(profile, all, proof, id)`, `opened`, `openFailed`; the machine calls `mayCapture` itself before every open, also before each retry. A guard refusal keeps waiting (the time limit ends it); `notReseized` is final.
10. **Verdict readings:** row 6 without `--pressed` is `look at the screen`; row 7 under 30 presses, row 9 without a time, and row 4 with a silent witness and no control run are not results, so they never replace one; no witness count at all means no witness ran and the owner decides.
11. Rows 4 to 9 of an empty table have an empty condition cell (their route depends on what is run).

## Not verified

- Anything on a device, and the real registry values (element lists, transport and location strings).
- The `sudo` file ownership: only the pure rule is tested; no run as root.
- macOS 14 and 15 (built with target 14 on macOS 26.7).

## Notes for U2

- Control run for row 4: a record of the `listen` run with route `shared` and `Record.witnessKey`. Put it on the run's row 7 record; a row 4 record would add a `shared` line to row 4. Leave the key out when no witness ran.
- Number keys are `Record.*Key`. The verdict applies the row 7 and row 9 limits; the tool only records. Double fires are not computed in U1.
- `Exit` (six cases) is in `Arguments.swift`; do not copy S4's enum over it. `keyboardLost` needs its own release-cause type.
- The unlock rule (six `shared` lines) is not built; `verdict(row:condition:records:)` answers it.
- `list`: `deviceRefusal(group)` needs no profile or proof.
- `mayCapture` needs `all` to include the proven keyboard, or it answers `noKeyboardProof`.
- Reacquire: let the registry settle before feeding `arrived`, or a clicker with two interfaces is re-seized with only one. Pass as `id` the interface with the same primary usage as the confirming one. An `opened` that arrives in state `lost` is stale: close it.
- `RunLog` already handles `sudo` for `.jsonl` files. Reading `runs/<alias>.json` as root needs the same care.
- `main` already refuses root for everything but `seize` (`Command.allowedAsRoot`).

# Round 2: C1 to C16, U1 parts (2026-12-22)

Where this differs from round 1 above, round 2 holds: round 1's points 1 to 11 are answered by C1 to C11. Nothing committed; no device opened, seized or tapped; no `sudo`. Only `--help` and `table` of the tool were run this round (`note` not: `main.swift` is unchanged). `spec.md` shows as modified in `git status`; that is the planner's change, not mine.

## Done, by tag

| Tag | In `Spikes/clicker-capture/Sources/ClickerKit/` |
|---|---|
| C1, C2, C3 | `InterfaceShape`, `Profile.senders`, `Press`, `learn(_:hold:proof:all:alias:)`; the guard plans exactly the interfaces with a sender's shape, all or none; `interfaceMissing`, `interfaceUnclear`, exact `pointerOnly` |
| C4 | `--exit` on `seize` and `tap`, new row 0 routes, new `Unlock.swift` (`locked`) |
| C5 | New `ExitResult.swift`; keys `seenAtStart`, `endedOtherwise` |
| C6 | Covered by tests (two identical clickers without a location: `interfaceUnclear`) |
| C7 | `Interface.heldByOther` (no default, so U2 must fill it), `virtualKeyboard`, `heldByOther` |
| C8 | `listen --mapped` |
| C9 | `Confirmation`; `reacquire` asks the guard with `.returned(shape)` on every `arrived` |
| C10, C12, C15 | Row 4 without a witness is at most a caveat, note "no witness"; a silent witness needs the control run and `witnessAll` > 0; unmeasured runs show why |
| C11 | Rows 4 to 9 always show their routes; 34 lines |
| C14 | FINDINGS.md decision rule |
| C16 | `Profile.read` with `maximumBytes` (65536) and `ProfileProblem.tooLarge` / `.learnAgain`; empty or absent `senders` does not decode |

All of C1 to C16 that the spec gives U1 is implemented as written. Left to U2 and U3 as the spec says, and C13.

## Checks

| Check | Result |
|---|---|
| `swift build` (clean) | exit 0, 0 warnings |
| `swift test`, twice | exit 0 both: 78 tests passed |
| `--help` | exit 0 |
| `table` | exit 0, 34 lines, all `not run`, identical to FINDINGS.md (`diff`) |
| Mutation i: the plan includes interfaces that sent no press | exit 1 (`captured`) |
| Mutation ii: user exit lines unlock a root seize | exit 1 (`linesOfTheUserNeverUnlockRoot` and 2 more) |
| Mutation iii: `virtualKeyboard` removed from the guard; separately from `learn` | exit 1 (`refused`); exit 1 (`learningProblems`) |
| Mutation iv: `heldByOther` removed | exit 1 (`refused`, `theGuardIsAskedBeforeEveryRetry`, `theGuardRunsAgainOnReturn`) |
| Mutation v: no guard before a retry | exit 1 (`fiveFailedOpensGiveUp`, `theGuardIsAskedBeforeEveryRetry`) |
| After the mutations | files byte-identical (SHA-256); clean build and tests pass |
| `scripts/test.sh` | exit 0, all 6 packages |
| Path and UUID grep; spec greps | only the made-up UUID; nothing |

Test cases: `wrongArgumentsAreRefused` 53, `twoPartRow` 49, `refused` 36, `conditionNamesSurviveScrubbing` 36, `argumentsAreParsed` 28, `rowRules` 28, `learningProblems` 22, `anEmptyTableShowsTheConditionsOfTheSpec` 12, `decoding` 12, `history` 11, `aSilentWitnessHasToProveItself` 10, `captured` 9, `theKeyboardProof` 9, `theExitResult` 8, `theGuardRunsAgainOnReturn` 8; the other 63 tests have 1 to 7 cases each.

## Choices the spec did not fix

1. `--exit` without `--seconds` runs 10 s. An explicit longer value is a usage error (exit 2), refused by the parser, not by `locked`.
2. Two matching groups: a missing sender is judged over both, an unclear one per group, so two clickers give `ambiguous`.
3. Clicker not there: `.pressed` gives `notConfirmed`, `.returned` gives `interfaceMissing`.
4. `learn` also refuses `noKeyboardProof` and `virtualKeyboard`. Only the proven keyboard pressing is still `refused(.isYourKeyboard)`.
5. "The keyboard sent a learned key" is the new number key `keyboardLearned` (U3 fills it); with it, a row 4 record is no result, whatever the witness saw.
6. Names of mine: `Profile.read`, `ProfileProblem`, `isPhysicalKeyboard`, `RunOptions.unprovenSeconds`, `Exit.underSeize`, `Exit.underTap`.
7. The spec's `Confirmation` collides with `Testing.Confirmation`; test files write `ClickerKit.Confirmation`.

## For the planner

- **`locked` and a run nobody noted:** an exit run has no tool result until `note 0` writes it. So a later failing run that the owner never notes leaves a proven line proven, although C4 says a later failure locks again. A line that was never proven stays locked. A U2 fix would be to refuse while the latest run of a needed line has no note.

## Notes for U2 (in addition)

- `learn` takes the hold downs separately; a hold chord with another button's action is `holdNext.filter { mapping[$0] != .other }`, for the row 2 note.
- Do not write "no witness" as the tool note in row 4; the table adds it when `witness` is absent.
- Open the profile file yourself (no symlink, regular file) and pass at most `maximumBytes + 1` bytes to `Profile.read`.
- `Condition.env` must be `Environment.rawValue`, or `locked` does not find the lines.

## Not verified

As in round 1. Also: that a real clicker describes its interfaces identically after a reconnect.

# Round 3: C17 to C19, U1 parts (2026-12-22)

On `spike/s1-clicker`, on top of the committed rounds 1 and 2. Nothing committed; no device opened, seized or tapped; no `sudo`. Only `--help` and `table` of the tool were run. This answers round 2's "a run nobody noted". `spec.md` is modified by the planner, not by me.

## Done, by tag

| Tag | In `Spikes/clicker-capture/Sources/ClickerKit/` |
|---|---|
| C17 | `Record.startedKey`; `ExitRunState` and `exitRunState` in `ExitResult.swift`; `locked` asks for the latest started run of each line, and for `shared` lines of every clicker, transport and env where one was started; the table adds "unlocks nothing" |
| C18 | `runStarts` and `lastStarted` in `Verdict.swift`, used by `Evidence` (so table, verdict and lock) and `ownerNote`; a run's time is that of its first record that is not a note |
| C19 | `locked` returns `[Lock]`; new `lockMessage(_:alias:)` |
| C20 | No change |

All of C17 to C19 that the spec gives U1 is implemented as written.

## Checks

| Check | Result |
|---|---|
| `swift build` (clean) | exit 0, 0 warnings |
| `swift test`, twice | exit 0 both: 92 tests passed |
| `--help` | exit 0 |
| `table` | exit 0, 34 result lines, all `not run`, equal to the results table in FINDINGS.md (`diff`; FINDINGS.md unchanged) |
| Mutation i: an older pass unlocks while a newer run has no end | exit 1 (`aNewerRunThatHasNotPassedLocks`, `theSharedLineOfAnotherClickerLocksToo`, `aLateNoteDoesNotMakeAnOldRunTheLatest`) |
| Mutation ii: latest by note time | exit 1 (`theLatestRunIsTheOneThatStartedLast`, `aNoteWithoutARunGoesToTheRunThatStartedLast`, `anOlderPassStaysButUnlocksNothing`, `aLateNoteDoesNotMakeAnOldRunTheLatest`) |
| Mutation iii: a `noAnswer` latest run unlocks | exit 1 (`aNewerRunThatHasNotPassedLocks`, `halfAnAnswerIsNoPass`, `theSharedLineOfAnotherClickerLocksToo`) |
| After the mutations | files byte-identical (SHA-256), 92 tests pass |
| `scripts/test.sh` | exit 0, all 6 packages |
| Path and UUID grep; spec greps | only the made-up UUID; nothing |

New or changed test cases: `theStateOfAnExitRun` 19, `aNewerRunThatHasNotPassedLocks` 16, `theCommandsOfTheRefusalParse` 16, `theSharedLineOfAnotherClickerLocksToo` 4, `eachReasonHasOneCommand` 5, `aNoteWithoutARunGoesToTheRunThatStartedLast` 5, `anOlderPassStaysButUnlocksNothing` 3, and 10 single tests. The old case "not answered with another clicker" now locks (in `theSharedLineOfAnotherClickerLocksToo`).

## Choices the spec did not fix

1. A run without a start record is `notMeasured` to `exitRunState`; the lock never looks at it.
2. Of several end records the latest in time counts, of several owner answers too. A tool result `false` keeps the run `failed` even if a later `note 0` wrote `true`.
3. "unlocks nothing" is also added when the latest run is `failed` but the line shows an older run's result (an owner's "no" on a run without a tool result).
4. A never-run own line carries its condition, so the printed command has its `--env`; a never-run `shared` line has none.
5. The printed commands give no `--seconds`.

## For the planner

- **A `shared` line that cannot be run again blocks every seize.** C17 asks every condition where a line was started to have passed. If `C1` was learned again on another transport, or the clicker is gone, after a run that was `failed`, `noEnd` or `notMeasured`, the printed command makes a new condition and the old one stays. Only emptying `runs/` clears it. It errs on the safe side; the run sheet could say so.

## Notes for U2 (in addition)

- An exit run writes, all as row `0` with one run id and condition: `numbers[Record.startedKey] = 1` first and before the open, then `seenAtStartKey`, then `fired` or `endedOtherwiseKey`. The first record's time orders the runs.
- Write no row 0 record for a run that stops before `started`, or `note 0` without `--run` will pick it.
- On a refusal print `lockMessage(locks, alias:)` and exit 2.
