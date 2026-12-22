# M1 spec: a held player follows its item

Planner, 2026-12-22, base `dd64bba`. Fixes M4 finding K1 (M4 spec C13). Labels: **verified** = read in the deciding code or run; **reasoned** = inferred; **not verified** = open. The core changes below were compiled and run in a scratch copy of `PresenterCore` outside the repository: all 112 tests pass after the test changes listed in U1 and U2.

## Goal and non-goals

Goal: an edit that changes what a player is made from never leaves a stale player waiting, never disturbs what the audience sees, and is visible to the operator when the stage still shows the old version.

Non-goals: a "Reload" command (question 1), any UI, two players for one item, engines (M5, M6), restore flow (M9).

## Current behaviour (verified)

- The preload slot is `{itemID, libraryPath}` (`ShowDraft+Preload.swift`). A change of `pdfNotes` or `kind` asks for nothing; the coordinator drops the held player only at start (`takePreloaded`), so the deck opens cold.
- `replaceShow` copies the edited item into `Playback` and sends no player effect. The player on stage, or starting, keeps the old file or notes half, and nothing records that.
- Players are made from the current show item at every start, and released when they leave the stage. So the new version is used by itself at the next start.
- A player reads of an item only: `libraryPath`, `kind`, `pdfNotes` (PDF only) and, in safe mode, `safeMode.directory` (`OwnPlayerFactory`).
- `LibraryEntry.refresh` changes only `safeMode`, `preflight` and `pdfNotes`, and refuses another `libraryPath`. It does **not** give new content paths; the safe-mode directory is the only path it changes. `libraryPath` or `kind` change only if the app replaces an item's content itself.
- `setPDFNotes` sends two states: first the new `pdfNotes` with no safe mode, later the new safe-mode directory.

**Old files.** Assumption, verified in the library code: nothing a held player reads is deleted while the library stays open. Old asset folders are removed only in `recover`, called by `Library.open`; content copies never change. Two exceptions the app must prevent: `Library.remove` deletes at once, and a second `open` in one run (after `close`) deletes old folders.

## Design

`PlayerInputs` is everything a player is made from. The core compares values of it; a title, badge, end policy, source or safe-mode slide count never reloads anything.

| Mode | `PlayerInputs` |
|---|---|
| primary | `libraryPath`, `kind`, `pdfNotes` if `kind == .pdf` |
| safe mode | `safeMode.directory`; none if the item has no safe mode |

| Where the item is | Behaviour | Operator sees | Why |
|---|---|---|---|
| Queued, no player | Nothing | Nothing | The start reads the current item |
| Preloaded and waiting (next deck, or loop or situational) | Old player stopped, new one prepared at once. While a start is in progress or the stage is empty, this happens when something shows again, or the start itself cancels the old one | Nothing; "preload failed" if the new version will not open | Invisible to the audience |
| Starting, primary (behind the curtain) | The start begins again from the new version, same source and slide, new timeout | Nothing; the curtain stays a little longer | Nobody has seen the old one, and it would otherwise go on stage |
| Starting, safe mode | Left alone | `isOutdated` | The old folder still exists; a restart with no safe mode would drop down the ladder |
| **On stage** (also under black or freeze) | **Nothing happens to the player.** `Playback.isOutdated` turns true, and false again if the edit is reverted | M8: "Changed. The new version shows the next time this item is started." | The only choice that cannot blank or disturb a live stage unasked |

How the new version gets on stage, with no new command: leave the item and come back (`goLoop` or `goSituational`, then `returnTo(id, slide:)`). A loop or situational item: go to something else, then back. A go command naming the item already on stage still does nothing (M1 default 8). It also gets in wherever a player is restarted anyway: Previous on an ended deck, and the safe-mode fallback after a failure (made from the new assets). Players clamp the slide to the new count.

**New version fails to preload:** the old preloaded player is already gone; one notice, no retry until the inputs change again; the real start tries cold, then safe mode, then fallback, as today. Rejected: keeping the old player as a backup. It shows what the operator has just corrected (for a Beamer deck, notes to the audience), and needs a second held player and core state for which version it is.

**Coordinator.** No new behaviour. A preloaded player has no view in use, so `preload` keeps dropping the old one before making the new one (at most two players alive, as now). A restart arrives as `stop` before `start`, so the old player is detached before the new one is attached; the curtain still covers. Only its comparison in `takePreloaded` changes, to the shared value.

Rejected: comparing old and new show items inside `replaceShow` without storing anything (misses an item removed and put back during a start, and cannot tell the operator about the stage); passing `PlayerInputs` to the factory instead of `Item` (enforces the list by type, but changes `PresenterPlayers` for no behaviour).

## Contracts

```swift
// Item.swift
/// What a player is made from. Items with equal values give players that show the same.
public struct PlayerInputs: Codable, Equatable, Sendable {
    public var path: String // relative to the library root
    public var kind: ItemKind? // nil in safe mode
    public var pdfNotes: PDFNotesPlacement? // nil unless a PDF
}

public extension Item {
    /// Everything a `PlayerFactory` may read of an item. Nil: nothing can be made (safe mode without assets).
    func playerInputs(for mode: PlaybackMode) -> PlayerInputs? {
        switch mode {
        case .primary: PlayerInputs(path: libraryPath, kind: kind, pdfNotes: kind == .pdf ? pdfNotes : nil)
        case .safeMode: safeMode.map { PlayerInputs(path: $0.directory) }
        }
    }
}
```

`PlayerFactory`'s doc comment gains: "Reads of the item only what `playerInputs(for:)` holds; a player that needs more adds it there."

U1:

```swift
// ShowState.swift
public struct PreloadSlot: Codable, Equatable, Sendable {
    public var itemID: ItemID
    public var libraryPath: String // kept for the saved file's format
    var inputs: PlayerInputs?
}
// ShowDraft+Preload.swift, updatePreload
let slot = wanted.map { PreloadSlot(itemID: $0.id, libraryPath: $0.libraryPath, inputs: $0.playerInputs(for: .primary)) }
// ShowDraft+Transitions.swift, begin
// Prepared from something the item no longer is: `start` must not use it.
if held.inputs != item.playerInputs(for: .primary) { effects.append(.cancelPreload(held.itemID)) }
// PlayerCoordinator.swift, takePreloaded
guard request.mode == .primary, held.item.playerInputs(for: .primary) == item.playerInputs(for: .primary) else {
```

U2:

```swift
// ShowState.swift, in Playback after `endGuard`
var loaded: PlayerInputs? // what the player was made from; edits change `item`, never this
/// The item has been edited since, so the player does not show what it now says.
public var isOutdated: Bool { loaded.map { $0 != item.playerInputs(for: mode) } ?? false }
// ShowDraft+Transitions.swift, begin
let playback = Playback(id: id, source: source, item: item, mode: mode, position: Position(slide: start),
                        loaded: item.playerInputs(for: mode))
// ShowDraft+Edits.swift, last in replaceShow (after the anchor is settled)
// Nobody has seen a starting player, so it starts again from the new version, behind the same curtain.
if case .transitioning(let transition) = state.content, transition.to.mode == .primary, transition.to.isOutdated {
    begin(transition.to.source, transition.to.item, slide: transition.to.position.slide)
}
```

The comment on `replaceShow` stays true ("Editing never changes what the audience sees"). No new event, effect or command. `begin` keeps `anchorBefore` for a restart of the same item, so a cancelled, unseen start still does not count.

**Saved file.** Version stays 1. Two optional keys are added (`preload.inputs`, `playback.loaded`), written only when set; restore rebuilds the state and reads neither. Old files decode, the golden file is unchanged (verified). They are persisted, not left out of the coding, because `restore` tests that `ShowState` survives a round trip unchanged. An older build ignores unknown keys (reasoned).

## Test rows

Columns and fixtures of `StateFixtures.swift` (C is the only PDF; A PowerPoint, B Keynote). `moved(X)`: `libraryPath` + "-2". `noted(C)`: `pdfNotes = .right`. `newSafe(X)`: safe directory "items/X/2/safe". `noSafe(X)`: `safeMode = nil`. `cosmetic(X)`: title, preflight, end policy, source checksum, safe slide count. "quiet" = `[persist, log]`. Every edit is `showEdited`.

### U1, waiting player (`PreloadTests`)

| Before | Input | Slot after | Effects |
|---|---|---|---|
| L (holds A) | `moved(A)` | A moved | cancelPreload(A), preload(A moved), persist, log |
| L | `cosmetic(A)`, `newSafe(A)`, `moved(B)` (each) | unchanged | quiet |
| presenting(B) (holds C) | `noted(C)` | C noted | cancelPreload(C), preload(C noted), persist, log |
| the row above's result | also `newSafe(C)` (the library's second edit) | C noted | quiet |
| presenting(B) | C's kind to `.images` | C images | cancelPreload, preload |
| presenting(C) (holds S) / disarmed (holds L) | `moved(S)` / `moved(L)` | moved | cancelPreload, preload |
| BP (holds B) | `moved(B)` | B moved | cancelPreload, preload |
| L after two failures (empty, holds A) | `moved(A)`, then `goItem(A)` | unchanged, then nil | quiet; then cancelPreload(A) before start |
| TL (holds B) | B's kind to `.pdf`, then `goNextInQueue` | unchanged, then nil | quiet; then cancelPreload(B) before start |
| P, then `preloadFailed(B)` | `moved(B)` | B moved | cancelPreload, preload (tried again) |

`PlayerInputs` table: title, source, preflight, end policy, slide count: equal in both modes. `libraryPath`, `kind`, PDF `pdfNotes`: primary differs. `pdfNotes` of a non-PDF: equal. Safe directory: safe mode differs, primary equal. No safe mode: safe inputs nil.

Coordinator (real controller, the K1 sequence): C preloaded, `noted(C)` gives "stop C1", "make C primary", "preload C2"; going to C then attaches C2 with no third "make". Add `safeAssets` to `Harmless`.

### U2, starting and on stage (`ShowEditTests`)

"restart(n, m, X)" = showCurtain(.asSeen), cancelTimer(transition n), stop(n), start(m, X), startTimer(transition m, 10), persist, log. No `setCover`.

| Before | Input | After | Effects |
|---|---|---|---|
| T (A starting, id 2) | `moved(A)` | A moved starting, id 3, anchor A, `anchorBefore` nil | restart(2, 3, A moved) |
| BT | `moved(A)` | same, cover black | restart(2, 3) |
| TL (loop starting, id 3) | `moved(L)` | id 4, source loop, loops | restart(3, 4) |
| `returnTo(A, 7)` starting | `moved(A)` | slide 7 kept | restart |
| T restarted | the same edit again | unchanged | log |
| T restarted | `goLoop` | anchor nil (A still counts as unseen) | as for any unseen start |
| T | `cosmetic(A)`, `newSafe(A)` | same start | quiet |
| T | A removed from the show | same start | quiet |
| T failed once (safe mode starting) | `newSafe(A)`, `noSafe(A)` | same start, `isOutdated` | quiet |
| P | `moved(A)` | same playback id and position, `isOutdated` | quiet |
| the row above's result | A back | not outdated | quiet |
| P | `cosmetic(A)`, `newSafe(A)` | not outdated | quiet |
| A on stage in safe mode | `newSafe(A)`; `noSafe(A)` | outdated | quiet |
| FP, G, X | `moved(A)` | outdated, guard and cover untouched | quiet |
| presenting(C) | `noted(C)` | outdated | quiet |
| L | `moved(L)`, then `goLoop` | outdated, nothing restarts | quiet; then log only (`alreadyThere`) |
| L outdated | `goSituational`, started, `goLoop` | loop from the new item, not outdated | start(L moved) |
| P outdated | `failed` | safe mode of the new item | ladder as today |
| P outdated, deck ended and held | `input(.previous)` | new item, same slide, not outdated | start(A moved) |

Change `stageItemRefreshed`: it replaces `libraryPath` in every column, so for T, TL and BT it must now expect the restart (these three rows fail against the change, verified). `TransitionTests` and `FailureLadderTests` build expected `Playback` values by hand: add `loaded: item.playerInputs(for: mode)` (verified enough to pass).

Invariant walk (both units): `variant` also toggles `pdfNotes` (10 %) and sometimes changes `kind` to `.pdf` or `.images` (5 %); the slot equals the candidate's inputs; a start never leaves a held preload with other inputs; a `showEdited` on a showing or empty stage emits only preload, cancelPreload, persist, log; a primary start is never outdated; tags "outdated on stage" and "restart by edit" are reached. With the wider `variant`, "confirmEnd" was not reached in "hold, guard on" at 150 seeds and everything passed at 300 (verified): raise `seeds` to 300.

Coordinator, U2: restart of a starting deck gives "stop A1", "detach", "make", "attach A2", "start A2", and A1's late events are not sent.

## Edge cases and failure modes

| Case | Result |
|---|---|
| Several edits during one start | One restart per change of inputs; each resets the start timeout. Edits are check results and operator clicks, so bounded (reasoned) |
| Restarted version fails | Ladder as today: safe mode, then fallback. A broken replacement during a start degrades at once |
| Notes marked on the deck now on stage | Audience keeps the old picture until the operator leaves and returns (question 1) |
| Same, and the primary player then fails before the new safe copy exists | Goes to fallback, not the old safe copy: the library has given it up. Already so today (verified by reading) |
| Recheck finishes while a deck plays in safe mode | Marked outdated although the content is the same. Harmless |
| Item removed from the show while on stage | Keeps its copy, never outdated |

## Risks

1. **Old content stays on stage until the operator acts.** For notes visible to the audience the fix is two commands and a visible switch to the loop.
2. **A later player reads a field that is not in `PlayerInputs`** (engines): stale preload again, silently. Guard: the factory comment and the table test.
3. **M8 removes a library entry whose item is still on stage** after being removed from the show: the files go at once. M7's note ("no item of the show") does not cover it.

## Units of work

Two stacked pull requests. Accepted when `scripts/test.sh` exits 0 with no new warnings, the import guard passes, and line coverage of the changed core files stays at 100 % (`Player.swift` already misses one line, `MediaTime.init`, verified):

```
swift test --package-path Packages/PresenterCore --enable-code-coverage --no-parallel
P=$(dirname "$(swift test --package-path Packages/PresenterCore --show-codecov-path)")
BIN=$(swift build --package-path Packages/PresenterCore --show-bin-path)
xcrun llvm-cov report "$BIN"/*.xctest/Contents/MacOS/* -instr-profile "$P/default.profdata" -ignore-filename-regex='Tests|\.build'
```

**U1, waiting player** [opus/low], branch `feat/m1-repreload`, no dependency. Owns `Item.swift`, `PreloadSlot` in `ShowState.swift`, `ShowDraft+Preload.swift`, the preload check in `ShowDraft+Transitions.swift`, `PlayerCoordinator.swift`; `PreloadTests` (also its `slot` helper), `PlayerCoordinatorTests`, `InvariantTests` (slot comparisons at its three `PreloadSlot`/`libraryPath` sites, `variant`), a `PlayerInputs` table in `PlayerTests`. Updates contract 8 in `work-tracker/M1-core-domain/spec.md` ("`libraryPath`" becomes "player inputs").

**U2, starting and on stage** [opus/medium], branch `feat/m1-repreload-stage` on U1. Owns `Playback` in `ShowState.swift`, `ShowDraft+Edits.swift`, the `Playback` construction in `begin`; `ShowEditTests`, the two hand-built `Playback` helpers, `InvariantTests`, `PlayerCoordinatorTests`. Adds one line under C13 in the M4 spec pointing here.

## Not covered, and where it goes

- **M8:** on `.changed(entry)`, map every show item through `refresh` and send one `showEdited`. Show the "changed" mark from `state.playback?.isOutdated`. Before `Library.remove`, check the show **and** `state.playback?.item.libraryPath`. Consider a confirmation before marking notes on the deck on stage.
- **M9:** open, restore, refresh every item and send `showEdited` while the stage is still empty (no player effects). Edits do not touch `lastPresented` or `interrupted`, whose copies may name a deleted safe folder: return by id, so the refreshed show item is used.
- **M5, M6:** add to `PlayerInputs` whatever an engine reads; check that `stop` then `start` of one application is ordered when a start is restarted.
- **M2:** `showCurtain(.asSeen)` can arrive while the curtain is already up (also today, when a go command replaces a start).

## Questions

Work continues on the defaults.

1. **A changed item is on stage: is "mark it, use the new version at its next start" enough?** Default: yes. Alternative, built with M8's button: a `reload` command that restarts it behind the curtain at the same slide (about ten lines). It stops the working player before the new one is proven, so a broken new version ends in safe mode or the loop. Also covers: should clicking the changed item on stage reload it? Default no (M1 default 8).
2. **A changed item is still starting: restart it unseen?** Default: yes. Alternative: treat it as on stage.
3. **The new version of the next deck will not open: keep the old prepared copy as a backup?** Default: no.

## Not verified

The test rows above are specified, not written; only the existing tests (with the helper changes) and the wider invariant walk ran, plus a throwaway probe of the preload, restart, mark and revert sequences. No M8 flow, engine or curtain exists to try this against. `PresenterPlayers` and `PresenterLibrary` were not run against the change (they use none of the changed types' initialisers, verified by search).
