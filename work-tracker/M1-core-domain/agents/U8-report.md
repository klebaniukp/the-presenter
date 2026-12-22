# U8 report: `ShowController` and invariant test

Status: done, not committed. Branch `feat/m1-8-controller`.

## Changed
Under `Packages/PresenterCore/`, three new files; no existing source or test touched:
- `Sources/PresenterCore/ShowController.swift`: the spec's block, extracted by script, unchanged.
- `Tests/PresenterCoreTests/ShowControllerTests.swift`: `effectsInOrder`, `reentrantSend`.
- `Tests/PresenterCoreTests/InvariantTests.swift`: `invariants`, with its SplitMix64.

The spec's code needed no fix. The walk found no invariant violation in the reducer.

## The walk
- 8 cases (4 policies x guard on, off) x 150 seeds (0..<150) x 80 events = 96,000 events. Read the spec's
  "150 walks x 80 events" as per case. Takes about 0.9 s in the parallel run; the whole suite with `--no-parallel`
  and coverage takes 5.7 s.
- It drives `ShowReducer.reduce` and keeps a model of the handler built from effects only (players, timers, preload,
  curtain, cover). Every effect is checked as it is applied and the model is checked after every event.
- After every event two probes on copies: firing the start timer leaves `transitioning` within 6 steps; failing the
  player empties the stage or holds an ended deck within 6 failures. Both run through the same checks.
- Each case also fails if no walk reached one of a list of phases and events (guard ones only with the guard on).
- A failure prints policy, guard, seed, step and event. Item UUIDs differ per process; nothing depends on them.
- Events: the three inputs, all seven commands (known and unknown ids), the four player events (current and stale
  ids), live and stale timers, `showEdited` (queue reorder, removal, repeats, empty, loop or situational or safe mode
  missing, changed path, per-item policy, zero, negative and infinite durations; no NaN), `preloadFailed`.
- An edit keeps the case's default policy and guard setting; per-item overrides and unusable durations vary them.
- "No more than 6 starts in a row" counts since the last handled operator input, command, edit or `started`.

## Tests (cases)
`effectsInOrder` 1, `reentrantSend` 1, `invariants` 8. Before (HEAD exported to a temporary folder): 59 tests,
1052 cases. After: 62 tests, 1062 cases.

## Checks
- `swift test --package-path Packages/PresenterCore` with a fresh `--scratch-path`: exit 0, 0 `warning:` lines,
  "Test run with 62 tests in 0 suites passed after 0.894 seconds."
- `scripts/test.sh`: exit 0, "All 1 packages passed", 0 `warning:` lines (import guard is part of the run).
- `swift test --enable-code-coverage --no-parallel`: exit 0. `llvm-cov report`: TOTAL regions 297, 0 missed; lines
  392, 0 missed; `ShowController.swift` 11 regions, 17 lines; every source file 100% of both.
- Mutations in `releaseContent`, each run twice (`--filter invariants`), exit 1 with all 8 cases failing, same seed
  and step both times; restored byte-identical (`cmp`, no diff to HEAD), then exit 0, 62 passed.
  - (i) transition `cancelTimer` removed: seed 0, step 4 (guard off), step 7 (guard on), "running timers [...],
    needed [...]".
  - (ii) both `.stop` lines removed: seed 0, step 4 "live players [1], empty" (guard off), step 7 "start 2 while [1]
    still runs" (guard on).
  - (ii) only the `.showing` arm's `.stop` removed: seed 0, step 5 (guard off), step 8 (guard on), same messages.

## Not verified
- Behaviour with real players and a real handler.
- Behaviour on macOS 14 and 15 (run on the development Mac only).
- That the random sequences are the same on another Swift toolchain (`shuffled(using:)`, `Int.random(in:using:)`).

## For U9 and M4
- U9: `ShowController(state:handler:)` takes any `ShowState`, so a restored one goes straight in. The walk does not
  cover restore; `preload` still has to be cleared there (U7 note).
- M4: the controller holds the handler strongly, so a handler that keeps the controller must do so `weak`. Effects of
  an event sent from inside `handle` run after all effects of the current one.
- M4: the walk's handler model consumes the preload on `start` by item id (contract 8), so it does not see the
  changed-`libraryPath` gap described in the U7 report.
