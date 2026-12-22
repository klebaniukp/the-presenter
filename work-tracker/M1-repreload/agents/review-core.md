# Review: reload of a held item (c66d5c1 and 9db302c), PresenterCore

2026-12-22, fresh context. Verdict: **Ready**. Blocking: none. Should fix: none. Minor: one.

## Findings

### Minor 1. The end-of-deck rule asks the edited item, not the player on stage, whether it is a video

`Packages/PresenterCore/Sources/PresenterCore/ShowDraft+EndOfDeck.swift:21-23`:

```swift
let isVideo = playback.item.kind == .video
if playback.endGuard != nil, !isVideo { return } // only a press or the operator confirms the guard
reachEnd(playback, byPress: !isVideo)
```

`playback.item` follows edits; the running player does not. So an edit of `kind` on stage changes how the running player's end is handled. Guard 3 s and policy next in queue:

| On stage | Edit | Player sends `ended` | Without the edit |
|---|---|---|---|
| PowerPoint deck A | A becomes a video (new path) | B starts at once, no end guard | the end guard opens, A stays |
| Video A | A becomes PowerPoint (new path) | the end guard opens and runs out; A's last frame stays until somebody acts | B starts at once |

- **Evidence:** verified. Probe through the reducer: "deck->video edited, ended: transitioning B"; "video->pptx edited, ended: presenting A", still presenting A with `hasEnded` after the guard timer.
- **Reach:** the lines are older than this change (aa6396d). A library entry's `kind` is a constant and `refresh` does not change it, so this needs the app to replace an item's content under the same id. The spec allows that, and this change is what first records the real kind.
- **Smallest fix:** `let isVideo = (playback.loaded?.kind ?? playback.item.kind) == .video`, plus the two rows above as tests. Tried in the copy: both cases then behave as without the edit, and all existing tests pass. In safe mode `loaded.kind` is nil, so the rule there stays as today.

## Probed and sound (verified, in a scratch copy)

- **Coordinator walk** (1,500 seeds, 60 steps, real controller and coordinator, fake players; about 15,500 edits on stage, 2,900 restarts). Players failed or started synchronously, failed to preload, spoke while being stopped and after it. Edits changed path, kind, notes, safe folder, order and membership. Never seen: an edit reaching the player on stage (same player, same id, no command, no stop); more than one player on stage and one waiting; a player started or stopped twice; a lost start slide; a primary start from an old version; a waiting player that differs from the slot; `isOutdated` differing from the player really on stage.
- **Snapshot:** a build of `dd64bba` decodes files written by the new code (deck on stage and outdated, starting, safe mode). The golden old file still restores. Version is 1. A restored show has nothing on stage, so it reports no mark, with or without the key.
- **Mutants I ran again:** `goTo` sent on an on-stage edit, slide lost on restart, stale preload kept by `begin`: each caught by `invariants` and by a table test. Coordinator identity check removed: caught by `editedItemStartsAgainWhileStarting` and `lateEventsAreDropped`. So the walk invariant does catch an edit that reaches the stage.

## Read and sound (reasoned from the code)

- **`PlayerInputs`** matches what `OwnPlayerFactory` reads: `libraryPath`, `kind`, `pdfNotes` for a PDF, `safeMode.directory`. `outputPixelSize` belongs to the factory, not the item. No engine exists yet.
- **Stale answers:** a restart takes a new `PlaybackID`. An answer already queued when the edit is applied is dropped by the reducer (`stale`); later ones also by the coordinator. The old start timer is cancelled and its id is stale.
- **No loop:** a restart stores the new inputs, so the same edit again only logs. Each real change restarts once and resets the timeout.
- **Failure rule:** as in the spec. The old player goes first, one notice, no retry until the inputs change, then a cold start.
- **Logging:** every edit, restart included, ends in exactly one log entry (also a walk invariant).
- **Removed `stageItemRefreshed` rows** (T, TL, BT): replaced by "a deck", "the loop" and "under black" in `editRestartsAnUnseenStart`, which pin the whole state and effect list. Stronger than before.

## Not checked

- Real players, files, curtain or engines; `showCurtain(.asSeen)` while the curtain is up (listed for M2).
- `PresenterPlayers` and `PresenterLibrary` test suites, `scripts/test.sh`, coverage.
- The coders' other mutations.
