# Review fixes

2026-12-22, worktree `m1`, branch `test/m9-restart`. Built, not committed. `CLAUDE.md` not edited.

## What changed

| # | Fix | Where | Tests |
|---|---|---|---|
| 1 | Before saving starts, a show file that another copy may have had is read again | `ShowSession.swift` (`takeFile`), `SessionStatus.otherShow`, `ShowFile.keepAside` | `aSecondCopyNeverLosesTheShowOfTheFirst` (4 rows), `aShowThatCannotBeKeptAsideIsNotWrittenOver`, `aFileLostToAnotherCopyIsKeptAsideToo` |
| 2 | `close` is bounded as a whole: save and library together at most 2 s | `ShowSession+Library.swift` | `aHungLibraryDoesNotHoldTheEnd`, `aHungSaveHoldsTheEndForTwoSecondsOnly` |
| 3 | The saver is taken away before anything is awaited; a second `close` returns with the first | the same | `nothingIsWrittenAfterClose` and the 20 rounds, unmarked; `aSecondCloseReturnsWithTheFirst` |
| 4 | A deck on stage that has left the show is refreshed | `ShowSession.swift` (`copies`), core `ShowDraft+Edits.swift` | `aDeckRemovedWhileOnStageIsRefreshed` (live, restart); core: 3 tests |
| 5 | Two versions of one deck: the newest copy counts for both | `ShowSession.swift` (`staleCopies`), core `refreshResumePoints` (first with the id) | `theOfferKeepsTheNewerSettingsOfTheDeck`; two rows in the core's `resumePointsRefreshed` |
| 6 | Comment corrected; two lines in the spec's Risks | `ShowSession.swift`, `spec.md` | none |
| 7 | Leftover `show.json.new-<UUID>` files removed | `ShowFile.removeLeftovers`, `spec.md` | `leftoversOfASaveAreRemovedByWhoeverHasTheLibraryOnly`, `aWriteCutShortLeavesAFileThatIsRemoved` (renamed, unmarked) |
| 8 | Test folders removed | `Fixtures.swift`, `LaunchFixtures.swift` (`CleanUp`, `.cleansUp`) | each cleaned folder is checked to be gone |

## The rule for a second copy (1)

| The file, compared with what was read | Edited here? | Result | Told as data |
|---|---|---|---|
| Unchanged, or gone | either | Save | nothing |
| Another show | no | It becomes the show here. The stage goes on | `status.otherShow == .taken` |
| Another show | yes | A copy of it is kept as `show.json.replaced-<time>-<UUID>`, then save | `.keptAside(url)` |
| Another show that cannot be copied | yes | **Not saved**; tried again every 5 s | `isSaving` false |
| Damaged or newer version | either | Moved aside, then save | `status.show == .unreadable(…, movedTo:)` |

- "Edited" means a change by `edit`, not by the library. An edit that was undone counts.
- A copy, not a move: a crash in between must not leave no show file.
- If this copy had saved before and then lost the file to another one, it always keeps the other show aside.
- **Only the show is taken, not the rest of the other copy's state.** Its pending offer, last presented deck and place in the queue are not. The core has no way in for them, and this copy's stage goes on.
- After "Try again", `isSaving` turns true a moment later than the library opens, as the file is read first.

## The approvers' questions

- **Can the next launch open the library after `close` gave up?** While the call still hangs: no. It finds `inUse`, plays, and does not save. Once the call ends, the closing left behind releases the lock, and "Try again" or the next launch opens it and saves. Tested. At a real quit the end of the process releases the lock (read in `LibraryStore`, not run).
- **Is the player on stage untouched (4)?** Yes: same playback id, no new player, no effect but save and log, and it is marked outdated. A deck that is only starting starts again from the new copy, as one in the show does.
- **Is the stale copy corrected by a restart?** Yes, tested.
- **Is the saved `lastPresented` right (7)?** Yes: it gets the newest version and keeps its own slide, also after the offer is dismissed. Leaving it out, as the review proposed, would have left it stale once the offer was dismissed, so both are updated from the newest copy.

## Test folders (8)

Cause: tests ended without closing their session. A save still under way then made the removed folder again. Also, the last tests' `deinit` could come after the end of the process. Now a suite trait closes every session of a test and then removes its folders, also when the test fails (0 left after the mutation runs, most of which failed).

**A flaky test of mine, found on the way:** `aHungSaveHoldsTheEndForTwoSecondsOnly` failed in 2 of 40 runs because the save it leaves behind landed during the clean-up. It now waits for that save.

## Commands and results

| Command | Result |
|---|---|
| `swift build --build-tests`, both packages, `.build` removed | `Build complete!`, 0 warnings each |
| `swift test`, `PresenterSession`, five times | exit 0 each, `Test run with 89 tests in 3 suites passed`, 0 known issues (81 with 4 before) |
| The same, 50 more times (`--skip-build`) | 0 failed |
| `swift test`, `PresenterCore`, three times | exit 0 each, `Test run with 139 tests in 0 suites passed` (136 before) |
| `scripts/test.sh` | exit 0, `All 7 packages passed`, 0 lines with "warning:" |
| `scripts/check-app.sh --no-launch` | exit 0, `OK (launch check skipped)` |
| grep for `import AppKit`, `import IOKit`, `try!`, `fatalError`, `as!` in both packages' sources | empty |
| `PresenterSessionTests-*` and `PresenterRestartTests-*` in the temporary directory | 0 before, 0 after each of the five runs, 0 at the end |
| `~/Library/Application Support/Presenter` | absent before and after |

## Mutations

Sources restored, `shasum -c` OK after all of them.

| Mutation | Caught by |
|---|---|
| (i) no second read before saving | `aSecondCopyNeverLosesTheShowOfTheFirst` and three more |
| (i) variants: change not noticed; not kept aside; lost file; saved though not kept | one or more tests each |
| (ii) library close unbounded | `aHungLibraryDoesNotHoldTheEnd` |
| (iii) saver taken away after the flush | `nothingIsWrittenAfterClose` |
| second `close` does not wait | `aSecondCloseReturnsWithTheFirst` |
| (iv) on-stage removed deck not refreshed, session and core | `aDeckRemovedWhileOnStageIsRefreshed`; `deckOnStageOutsideTheShowIsRefreshed` and one more |
| (v) one copy for each place instead of the newest for each deck, session | `theOfferKeepsTheNewerSettingsOfTheDeck` |
| (v) last one with the id counts, core | `resumePointsRefreshed`. No session test, as the session sends one copy for each deck |
| (vi) clean-up under `inUse`; with a damaged library; any name with the prefix | `leftoversOfASaveAreRemovedByWhoeverHasTheLibraryOnly` |

These ran before the last change to `aHungSaveHoldsTheEndForTwoSecondsOnly`, which touched only that test.

## Not verified

- A real second process, a real quit with a hung volume, macOS 14 and 15.
- A quit in the moment between "Try again" and the end of the second read: what was changed until then is not saved (reasoned). The log says `saved=false`.
- Leftovers are not removed when the library opens only after saving has begun (after a damaged library, say); the next launch does it.
