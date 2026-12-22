# U1 report: what was interrupted

2026-12-22, worktree `m4-video`, branch `feat/m9-core-interruption`. Built as specified, with one wording difference (below). Not committed.

## Changed (`Packages/PresenterCore`)

| File | Change |
|---|---|
| `ShowState.swift` | `Interruption`; `ShowState.interruption` (optional key) |
| `ShowSnapshot.swift` | `RestoredShow` with `savedAt`, `source`, `wasStarting`, `cover`; `interrupted` is computed. Restore makes a new interruption from a saved deck, else carries the saved one over. Version stays 1 |
| `ShowEvent.swift`, `ShowDraft+Commands.swift` | `dismissResume`; an id is also looked up in the interruption, before `lastPresented` |
| `ShowDraft+Transitions.swift` | `begin` clears the interruption for a deck |

## Tests (128 to 135 functions)

- **Existing rows changed, `PersistenceTests` only:** all 13 `RestoreCase` rows (now also check source, start flag, cover, date, and the interruption in the state) and the two golden files' expected `RestoredShow`. The golden JSON text is untouched, and the old state still encodes to the same bytes. No expected behaviour changed.
- **Added, `PersistenceTests`:** `interruptionSurvivesMoreRestarts` (2 rows), `newerInterruptionReplacesTheOldOne`, `returnToADeckThatWasRemovedWhileStarting`, `interruptionIsFoundBeforeLastPresented`, `fileWithAnInterruptionReadsInTheOldShape`, golden row "a pending resume".
- **Added, `TransitionTests`:** `interruption` (15 rows), `dismissResume` (4 rows), a `dismissResume` table row (13 cells), `dismissResume` in `allEvents`.
- **`InvariantTests`:** half the walks begin with a pending deck, and `dismissResume` is among the random commands (so the seeds give other walks than before). New invariants: none pending while a deck is on; it goes only by a deck start or a dismissal, and never appears or changes. Four new "reached" tags.
- Removed: none.

## Run

| Check | Result |
|---|---|
| `swift build --build-tests`, empty build folder | `Build complete! (7,51 secs)`, 0 warnings |
| `swift test` core, three times | exit 0 each, `Test run with 135 tests in 0 suites passed` |
| Coverage command of the M1-repreload spec | 100 % of lines in the four changed files with executable lines; `ShowEvent.swift` has none and is not listed |
| `swift test` players, once | exit 0, `Test run with 121 tests in 8 suites passed` |
| `import AppKit\|import IOKit` in core sources | empty |

Mutations. Each failed tests; each file was restored byte-identical (compared, and `shasum`), and the suite passed afterwards.

| Mutation | Caught by |
|---|---|
| (i) not written to the snapshot | `golden`, `interruptionSurvivesMoreRestarts` |
| (ii) any start clears it | `interruption`, `invariants`, `interruptionSurvivesMoreRestarts`, `returnToADeckThatWasRemovedWhileStarting` |
| (iii) `dismissResume` keeps it | `dismissResume`, `interruption`, `interruptionSurvivesMoreRestarts` |
| (iv) absent key read as interrupted (from `lastPresented`) | `restore`, `interruptionSurvivesMoreRestarts` |
| extra: not carried over by restore | `golden`, `interruptionSurvivesMoreRestarts` |
| extra: a deck start keeps it | `interruption`, `invariants`, `interruptionSurvivesMoreRestarts` |
| extra: id lookup ignores it | `interruptionIsFoundBeforeLastPresented`, `returnToADeckThatWasRemovedWhileStarting` |

## Differences and notes for U3

1. **`wasStarting` does not mean "the audience had not seen it".** The spec's comment says so, but a deck that failed on stage and is retrying in safe mode is also starting. The flag is true whenever the deck was behind the curtain; the code comment says that. M8's prompt must not claim "never shown" from it alone.
2. `RestoredShow.cover` is the operator's cover, not the black of an empty stage, so a first launch does not come up under black.
3. As specified, the offer ends when any deck starts, also if that deck then fails. The interrupted deck can still be started by the operator if it is queued or was last presented.
4. `dismissResume` with nothing pending is ignored without a notice.

## Not verified

- A real process kill. Reading a new file with an actual older build: the test decodes it with a copy of the old field list instead.
- `scripts/test.sh` and the app build were not run. A search found no other user of `RestoredShow` in `Packages`, `App` or `Spikes`.
