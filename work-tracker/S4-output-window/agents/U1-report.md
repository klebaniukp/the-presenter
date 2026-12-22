# S4 U1 report: logic and results

Status: done (2026-12-22). Not committed. No window shown, no engine launched, no Apple Event, no permission call.

## What changed (all under `Spikes/output-window/`)

- `Package.swift`, `.gitignore` (`runs/`), `FINDINGS.md` (every row `not run`; its table equals the tool's output).
- `Sources/OutputWindowKit/`: `Geometry` (Display, Window, coverage), `Placement` (placement, Refusal, safetyCheck), `Stacking` (stacking, showWindow, ladder), `FrameTiming`, `Record` (Record, scrubbing, RunLog), `Verdict` (Verdict, evidence rules), `ResultsTable` (rows, table), `Arguments` (four commands).
- `Sources/output-spike/main.swift`: `--help`, `displays`, `note`, `table`.
- `Tests/OutputWindowKitTests/`: `LogicTests`, `VerdictTests`, `RecordAndArgumentTests`.

## Added beyond the spec's contracts

Public initialisers; `resultRows`, `resultsTable`, `RunLog`, `Command`, `parseArguments`, `usage`; `Record.medianMsKey`, `Record.othersAboveKey`. `placement` also hides when the target is the only display (spec's edge table, "Lid closed"). `runs/` is next to `Package.swift` wherever the tool is started from.

## Checks

| Check | Result |
|---|---|
| `swift build` after deleting `.build` | exit 0, 0 lines containing "warning" |
| `swift test`, twice | exit 0 both; 19 tests |
| `output-spike --help` / `displays` / `table` | exit 0 / 0 / 0; 2 displays, main is D1 (the external one); 23 rows `not run` |
| `output-spike` with no arguments, `self-check` | exit 2 |
| `note 1 yes "<made-up path and UUID>"`, run from another folder | exit 0; path and UUID scrubbed in the log; `\|` escaped in the table; `runs/` removed afterwards |
| Mutation: Terminal overlap `> 0` changed to `> 0.5` | exit 1, 3 cases of `safety` fail; restored byte-identical, green |
| `scripts/test.sh` | exit 0, all 6 packages |
| grep for home paths and UUIDs (with `--exclude-dir=.build`) | only the made-up UUID in `RecordAndArgumentTests.swift` |
| `git status` | only the new spike files and this report |

The spec's grep has no `--exclude-dir=.build`; run it with one, or generated files under `.build/` may match.

`swift test` cases: placement 7, safety 12, stacking 10, show window 10, ladder 5, empty log 23, two-part rows 168 (21 rows x 8), row 14 16, run history 15, table escaping 3, flicker note 4, scrubbing 7, argument parsing 5, refused arguments 14, and 5 single tests (row ids, empty table, table numbers, log line, log read-back).

`swift-format` (line length 120) was run on `LogicTests.swift` and `VerdictTests.swift` only; the project has no formatter configuration.

## Spec points that need a decision (implemented as written, not worked around)

1. **One row, several policies or methods.** 9K/9P is measured with `accessory` and again with `regular` (run sheet step 7), and 10K/10P with three reveal methods, but the table has one row each and "the latest run counts". The last run therefore decides the row: accessory passes, then regular fails, gives `doesn't`, although the decision rule calls this "curtain works, accessory only". U2 needs separate rows, or a rule per policy and method.
2. **Ladder above shielding.** "Nothing below the engine's layer" and "clamped to shielding + 1" conflict when the engine is above shielding + 1. I filter first, then clamp: engine at shielding + 2 gives `[shielding + 1]`, so one level is tried and fails.
3. **Row 0** follows the general rule: the latest passing `safety` run plus one `yes` is `works`. The kit does not require all five exits to have been observed.
4. **Row 8's** owner question ("own Space or not") has no clear meaning for `yes` and `no`; the run sheet should define it.

## Choices where the spec was silent

- The run's result: one `tool: false` anywhere fails it; otherwise its last record decides, so a run ending "not measured" is never a pass.
- Row 14 needs `tool == true` and `medianMs` of 50 or less; no passing measurement is `not run`; the owner's answer is ignored.
- An owner's note counts only if strictly newer than the latest measurement.
- `safetyCheck` refuses on any overlap of the frontmost visible layer-0 window with the target; with no such window it accepts.

## Not verified

- Anything live. No window behaviour has been observed.
- The display filter (active, or in a mirror set) with a mirrored or sleeping display: reasoned, not tested.
- `safetyCheck` assumes the frontmost visible layer-0 window is Terminal. A small helper window of another app, in front on the other display, would hide a Terminal on the target (reasoned). U2 should consider a minimum size.

## Notes for U2

- Put `tool: true/false` only on a record that states the row's result. Per-step details (failed ladder levels, single samples) must have `tool: nil`, or one `false` fails the run.
- For a caveat, set `numbers[Record.othersAboveKey]` above 0. Each run needs `run: log.id`.
- The spec says a ladder level passes only if every sample is `top`, and also that other apps above are only a caveat. Decide how `below(engine: [], others: …)` counts in the ladder.
- `stacking` looks at order only; check our own frame and alpha separately.
- `ladder`'s `named` must contain the shielding level; its maximum is taken as shielding.
- `connectedDisplays()` is in `main.swift`; move it to its own file. Aliases are its order and can change after a replug. UUIDs are compared exactly (upper case).
- The parser knows the four U1 commands only; `--display`, `--seconds` (5 to 300) and `--policy` are not parsed yet.

## Round 2 (2026-12-22): spec "Changes after U1", C1 to C6

Status: done. Not committed. Nothing shown or launched, no prompt. Where this section and round 1 differ, this one holds: round 1's four spec points and its `safetyCheck` risk are resolved by C1 to C6, and its "Choices where the spec was silent" and "Notes for U2" are replaced below.

### What changed

- C1: `Condition`; `Record.condition`; `verdict(row:condition:records:)`; table with a `Condition` column, one line per row and condition, placeholders from `resultRows`; `ownerNote` with `NoteRefusal`; `note --run`.
- C2: ladder cases for shielding + 1 and shielding + 2 (no code change needed).
- C3: `Exit`, `safetyResult`, the eight row 0 lines. The row is now "Each exit works".
- C4: `Space`, `Record.space`, `note --space` (required on 8K/8P, refused elsewhere).
- C5: `LevelResult`, `levelResult`, `ladderResult`.
- C6: `safetyCheck(..., terminalPID:)`, `Refusal.terminalNotFound`.
- `main.swift` (`note`), `FINDINGS.md` and the three test files follow.

Every rule assigned to U1 could be implemented as written. `spec.md` shows as modified in `git status`; that change is not mine.

### Checks

| Check | Result |
|---|---|
| `swift build` after deleting `.build` | exit 0, 0 lines containing "warning" |
| `swift test`, twice | exit 0 both; 27 tests |
| `--help` / `displays` / `table` | exit 0 / 0 / 0; 49 lines, all `not run`; equal to the table in `FINDINGS.md` |
| `note 1 yes` with no run | exit 1, nothing written |
| `note 8K yes --space own` on a hand-written made-up run log | filed under `accessory @1000`; unknown `--run` exit 1; missing `--space` exit 2; `runs/` removed |
| Mutation C1: condition filter removed from the evidence | exit 1, 5 cases of `oneLinePerCondition` fail; restored identical |
| Mutation C3: `windowListed` ignored | exit 1, 6 cases of `anExitIsProvenOnlyByItself` fail; restored identical |
| Mutation C5: ladder takes the lowest level as it comes | exit 1, `others at 25, clean at 1000` fails; restored identical |
| `scripts/test.sh` | exit 0, all 6 packages |
| grep (with `--exclude-dir=.build`) | only the made-up UUID in the tests |

Cases per test: two-part rows 147; row 14 14; history 16; conditions table 6; empty-table conditions 16; note filing 6; space 3; scrubbing 7; condition names 49; placement 7; safety 14; stacking 10; show window 10; ladder levels 6; level result 6; ladder result 5; exits 6; table escaping 3; flicker note 4; parsing 9; refused arguments 22; 6 single tests.

### Choices where the spec was silent

- Should a run have two result records for one row and condition (the spec says exactly one), a failed one wins.
- A refused `note` (no run, unknown `--run`) exits 1.
- A level-less line that has records of its own is never hidden.
- `below` with no engine and no other window counts as `top`.

### One consequence worth a look

`note` without `--run` files under the row's latest run, as specified, also when that run gave no result. Such an answer never counts: an older measured line stays `look at the screen`. The printed run id is the only hint. U2 could warn when the judged run has no result.

### Notes for U2

- Condition names must be those of `resultRows` (`accessory/key`, `accessory/still`, `accessory/order`, `accessory`, ...). Give `level` only for `--level`, row 10, row 11 and `cover`, as the spec's condition table says; the full ladder has none, its level goes into `numbers`.
- One record with `tool` per run and row; verdict, numbers (`othersAbove`, `medianMs`) and tool note come from it alone. Steps and samples have `tool: nil`.
- A run that ends "not measured" must still write a record for its row and condition, or it leaves no trace and `note` files under the older run.
- `note 0`: write the result record under the judged run and its condition; `ownerNote` finds the run.
- Row 0 gate for measuring commands: `verdict(row: "0", condition: Condition(name: "accessory/key"), records:)` and so on. Not built here.
- A sample with a wrong frame or alpha of our own window goes into `levelResult` as `.notListed`.
- `connectedDisplays()` is still in `main.swift`; `--display`, `--seconds`, `--policy` and `--level` are not parsed yet.
