# U4 report: following the library

2026-12-22, worktree `m1`, branch `feat/m9-follow-library`. Built, not committed. `CLAUDE.md` not edited.

## What changed

| File | Change |
|---|---|
| `PresenterSession/.../ShowSession+Library.swift` (new) | Opening (moved from `ShowSession.swift`) with the `inUse` retry, `openLibrary`, late attach, change stream, `remove`, `close`, `RemovalError` |
| `PresenterSession/.../ShowSession.swift` | Saving held while another copy may have the file, moving a bad file aside before the first save, refresh of the decks to go back to, `ResumeOffer.isMissing`. The injected open is now `openRoot`, so the public method has the name `openLibrary` |
| `PresenterSession/.../SessionOutput.swift` | Keeps the newest state that found no saver; a new saver begins with it |
| `PresenterCore`: `ShowEvent`, `ShowReducer`, `ShowDraft+Edits` | `showEdited(Show, resumable: [Item] = [])` |
| Tests | `FollowTests.swift` (new), `LaunchTests.swift`, `LaunchFixtures.swift`; core `ShowEditTests.swift` (`resumePointsRefreshed`, 8 rows on 3 columns) |

**Why the core change is on `showEdited`:** a library change stays one event, one save and one log line. A second event would give two edits for one change. The default value leaves every existing call as it was. The copies only replace the item of `interruption` and `lastPresented` with the same id. `ShowSnapshot.swift` and `PersistenceTests.swift` are untouched: version 1, golden files unchanged.

## Decisions

1. **`inUse`** is asked again every 0.25 s until the 5 s are up, at launch and for "Try again". Then the status is `failed(.inUse)` and nothing is saved.
2. **Open stalls, then says `inUse`:** until the library answers, nobody knows whose show file it is. So it is only read, never moved or written, and `isSaving` is false. Any answer other than `inUse` turns saving on, beginning with the newest missed state. A bad file left in place is moved aside first. **The cost:** if the library never answers, that run is not saved. The spec saved in this case.
3. **Badge:** only for a path known to have no entry: named by the show when the library opened, or removed since. An unknown path is left alone until the change stream speaks of it.
4. **Interrupted deck without an entry:** `offer.isMissing` is true and `.returnTo` for it is ignored and logged. `.goItem` still tries it, since the spec says such an item may play. Without an open library `isMissing` is false, as nobody knows.
5. **`remove`** asks the library itself for the entry, so an import the session has not heard of is found too. An entry used only by the offer can be removed; the offer then says so.
6. **`close`** ends commands and edits, waits at most 2 s for the save, drops the saver, then closes the library (which has its own 2 s limit). The stage is left as it is.

## Commands and results

| Command | Result |
|---|---|
| `swift build --build-tests`, both packages, `.build` removed | `Build complete!`, 0 warnings each |
| `swift test`, `PresenterSession`, three times | exit 0 each, `Test run with 65 tests in 2 suites passed` (50 before) |
| `swift test`, `PresenterCore`, three times | exit 0 each, `Test run with 136 tests in 0 suites passed` (135 before) |
| `scripts/test.sh` | exit 0, `All 7 packages passed`, 0 lines with "warning:" |
| `scripts/check-app.sh --no-launch` | exit 0, `OK (launch check skipped)` |
| grep for `import AppKit`, `import IOKit`, `try!`, `fatalError`, `as!` in both packages' sources | empty |
| `~/Library/Application Support/Presenter` | absent before and after |

Mutations; sources restored, `shasum -c` OK:

| Mutation | Caught by |
|---|---|
| (i) library change not reaching the show | `aCheckThatEndsGivesOneEditAndItsProgressNone` and two more |
| (ii) two edits for one change | the same, `anEntryRemovedBehindOurBack…` |
| (iii) `remove` allowed on stage | `anEntryInUseIsNotRemoved` |
| (iv) `inUse` not retried | `aLibraryInUseAtLaunchIsAskedForAgain` and four more |
| (v) saving not turned on after a late open | `tryAgainAttachesOnceAndTurnsSavingOn` and two more |
| (vi) interruption not refreshed, in the session | `anInterruptedDeckOutsideTheShowIsRefreshed`. **It survived at first**, because `lastPresented` was the same deck; a row with a deck that was only starting now catches it |
| (vi) the same, in the core | `resumePointsRefreshed`, `anInterruptedDeckOutsideTheShowIsRefreshed` |
| (vii) `close` waits for a hung flush | `aHungSaveHoldsTheEndForTwoSecondsOnly` |
| extra: unknown entry gets the badge; saves while the library is silent; missing offer started; library after `close` kept; bad file overwritten; missed state not written | one or more tests each |

U3 tests changed: the always-`inUse` ones now let the 5 s pass; the stalled-open ones expect no saving until the answer; the "taken" offer test runs without a library, as its deck has no entry.

## Notes for U5

- `Rig.places(in:)`, `importDeck` and `checked` in `LaunchFixtures.swift` give a real library with real PDFs.
- A crash copy must not share the lock: a copy of the folder has its own lock file, so opening it while the first session runs works.
- Copy when the save is on disk: compare `show.json` with the session's state first, as saving is asynchronous.
- `savedAt` is the time of the write. `returnTo` needs the entry in the copied library, else the offer is missing.
- Close each session in the end; otherwise its library is released only when the session is freed.

## Not verified

- A real second process, a real kill, a volume that really hangs, macOS 14 and 15.
- A write that hangs past `close` can still land later, when another copy may have the file. Nothing can recall it.
- A deck that is on stage but no longer in the show is not refreshed while it plays, only once it is the last presented one.
- If the library closes or the session ends while a removal is under way, the library's own answer is passed on; no test does this.
