# M1 review: reducer and policies

Verdict: **Ready after fixes.** No crash, no leaked player or timer, and no stuck transition found. Four event sequences put the wrong thing on stage or skip a speaker.

Paths are under `Packages/PresenterCore/Sources/PresenterCore/` unless stated. A, B, C are the queue, L the loop. "Scratch run" means the events were sent through the real `ShowReducer.reduce` in a temporary copy of the package, now deleted; the output quoted is what it printed.

## Blocking

None.

## Should fix

### 1. After Previous or a jump on the last slide, the next Next can end the deck

`ShowDraft+Inputs.swift:14` and `:20-21`, `ShowDraft+Commands.swift:50-51`

```swift
if playback.hasEnded || playback.position.isAtEnd { reachEnd(playback, byPress: true) } else {
...
disarmEndGuard()
effects.append(.send(playback.id, .previous))
...
disarmEndGuard()
effects.append(.send(current.id, .goTo(slide: slide)))
```

`isAtEnd` stays true after the deck was told to move off the last slide, until the player reports its new position. CLAUDE.md says PowerPoint and Keynote are driven by Apple Events that "are slow and can hang", so a press can arrive before that report.

- Guard off: A on its last slide, Previous, Next. Expected: A moves back, then forward. Actual, scratch run: `previous -> send(previous)`, then `next -> stop, start(B primary slide 1)`. The next speaker's deck starts.
- Guard off: A on its last slide, operator `returnTo(A,3)`, Next: also `start(B)`.
- Guard on (the default): Previous, Next, Next gives `send(previous)`, guard opened, `start(B)`. The first Next is not sent to the player either.

Fix: set `position.isAtEnd = false` when sending `previous` or `goTo`. Spec contract 3 already says "If unknown, leave it false and send `ended`". Tried in the scratch copy: the only tests that failed were the four table cells that expect the old state (Previous and `returnTo(A,7)`, columns E and G).

`verified` (scratch run). How often a press beats the report depends on the real players: `reasoned, not run`.

### 2. Removing the deck on stage and putting it back makes it play again instead of the next one

`ShowDraft+Edits.swift:8-12`

```swift
if let anchor = state.queueAnchor, !kept.contains(anchor) {
    // The anchor was removed: step back to the nearest earlier item that is still queued.
```

The anchor steps back on removal but never returns when the item does. Example: remove by mistake, then undo; or a reorder sent as remove plus insert.

Sequence: B on stage; edit to queue A, C; edit back to A, B, C. Scratch run:

- `goNextInQueue` -> `ignored(alreadyThere)`, every time. The operator's Next button does nothing.
- B at its end, Next, Next -> `start(B primary slide 1)`. Expected: C.
- The undo itself emits `cancelPreload, preload(B)`: B is preloaded while B is on stage.

Fix: in `replaceShow`, when the content (showing or starting) has source `.item` and its id is in the new queue, set `queueAnchor` to that id. Tried in the scratch copy: no existing test failed because of it.

`verified` (scratch run).

### 3. A position report during a start overwrites the requested slide, so recovery opens the wrong slide

`ShowDraft+Player.swift:9-11` and `ShowDraft+Transitions.swift:60`

```swift
case (.transitioning(var transition), .positionChanged(let position)):
    transition.to.position = position
...
begin(failed.source, failed.item, slide: failed.position.slide, mode: .safeMode)
```

Contract 1 allows position reports before `started`. A player that opens on slide 1 and then jumps reports slide 1 first; if it then fails or times out, the requested slide is lost.

Sequence: `returnTo(A,7)`, `positionChanged(1)`, start timeout. Scratch run: `start(A safeMode slide 1)`. Expected: slide 7. This is the path for returning to a speaker and for resuming after a crash. The same field is what is saved for "resume", so a crash at that moment also resumes at slide 1 (`reasoned, not run`).
A second effect: pressing `returnTo(A,7)` again at that moment restarts the start (`stop, start(A primary slide 7)`) instead of answering `alreadyThere`.

Fix: keep the requested slide until `started`, that is, do not copy the slide from position reports while starting. This changes the `positionChanged(5)` cells in columns T, TL and BT of the approved table, which currently expect "to A5".

`verified` (scratch run). That a real engine reports slide 1 first is `reasoned, not run`.

### 4. A start the operator cancels counts as presented, so that speaker is skipped

`ShowDraft+Transitions.swift:17`

```swift
if source == .item, state.show.queue.contains(where: { $0.id == item.id }) { state.queueAnchor = item.id }
```

The anchor moves when a start begins, not when the deck is seen, and cancelling does not move it back.

- Loop on, `goNextInQueue` (A starting), `goLoop` before A is visible, `goNextInQueue`. Scratch run: `start(B)`. A was never shown.
- A ends and B starts automatically, the operator presses `goLoop` before B is visible, later `goNextInQueue`: `start(C)`. B is skipped, with no notice.

The code follows the spec's wording ("last queue item started"), but the spec does not discuss this case and owner question 9 covers only going back to an earlier speaker. A start that *fails* deliberately keeps the anchor (test `anchor`, "failed start keeps it"); this finding is only about a start the operator cancels.

Fix: remember the previous anchor in the transition and restore it when a go command to a fallback replaces a queue item that is still starting. The transition is a stored type, so do it before files are saved in the field. Fix not tried.

`verified` (scratch run).

### 5. Known candidate (a), confirmed: an edited file path during a start leaves the old preload to be used

`ShowDraft+Transitions.swift:18`

```swift
if state.preload?.itemID == item.id { state.preload = nil }
```

Sequence: A on stage with B preloaded from `items/B`; `goLoop`; while the loop starts, an edit changes B's `libraryPath` to `items/B2`; `goNextInQueue`. Scratch run: the edit emits no preload effect; the last step emits `stop, start(B primary slide 1 path items/B2)` and no `cancelPreload`. Spec contract 8 says "`start` uses the preloaded player when the item id matches", so a handler built to it shows the old file. The operator who replaced a speaker's deck at the last moment gets the old version.

Fix: in `begin`, when the held slot has the same id but another `libraryPath`, emit `cancelPreload` before dropping it. Tried in the scratch copy: no existing test failed because of it.

`verified` for the reducer's effects; the handler does not exist yet, so the old file on stage is `reasoned, not run`.

## Minor

### 6. `returnTo` on a deck that ended in safe mode goes back to the player that failed

`ShowDraft+Commands.swift:44-45`

```swift
guard let current = state.playback, current.source == source, current.item.id == item.id, !current.hasEnded else {
    return begin(source, item, slide: slide ?? 1)
```

Sequence: A fails, safe mode shows, the deck ends, `returnTo(A,3)`. Scratch run: `start(A primary slide 3)`. Previous from the same state gives `start(A safeMode slide 4)`, and `returnTo` while a safe-mode start is in progress also keeps safe mode. If the first player hangs again, the stage holds a still picture for the start timeout (10 s by default) before safe mode returns.

Fix: when the ended content is the same source and item and a slide was given, pass `mode: current.mode`. Fix not tried.

`verified` (scratch run).

### 7. Four behaviours can be broken without any test failing

Each line below was changed in the scratch copy and the full suite (72 tests, random walk included) still passed.

| Line | Change that no test notices | Effect if it broke |
|---|---|---|
| `ShowDraft+Transitions.swift:20` `seconds: state.show.settings.transitionTimeoutSeconds` | replaced by `10` | the operator's timeout setting is ignored; every test uses the default 10 |
| `ShowDraft+Inputs.swift:18` `mode: playback.mode` | removed | Previous after a safe-mode deck ended starts the failed player again |
| `ShowDraft+Commands.swift:20` `slide: max(1, slide)` | `slide: slide` | `goTo(slide: 0)` or a negative slide is sent to a live player; the "slide below 1" test starts from an empty stage, where `begin` clamps as well |
| `ShowDraft+Commands.swift:35` `return (playback.source, playback.item)` | `(.item, playback.item)` | a command for a loop that was removed from the show while on stage treats it as a speaker's deck |

The M1 acceptance asks for tests of "every transition and policy". Fix: one table row each.

`verified` (35 single-line changes run; 27 caught, 8 not). The other four not caught: removing the clamp in `begin` alone (callers mostly clamp too), the `current.source == source` check and the lookup order in `refreshed` (both matter only when one id is both queued and the loop or situational), and preloading for the `fallback` policy (not specified).

## Known candidate (b): not a defect worth fixing

`lastPresented` is indeed not refreshed by edits. It is only read when the id is no longer in the show and not on stage, so the old copy matters only for: deck left, then edited, then removed, then returned to. Scratch run of exactly that: `start(A primary slide 4 path items/A)`, the path from before the edit. No other command reads it.

## Checked, nothing found

- **Stuck states:** every start has a timer, and the ladder ends within 6 failures. Contents that wait for the operator (empty stage, a loop or situational that ended, `hold`) are described in the spec.
- **Players and timers:** the walk's model (one live player, only the needed timers, ids never reused) is built from effects, not from the state it checks. It caught several of the changes above.
- **Stale events:** late `started`, `ended`, `failed` and old timers are ignored; current ones are not.
- **Traps:** no force-unwrap; the only index is bounds-checked; slide numbers are never added to. The one arithmetic trap is `lastToken += 1`, reachable only through a crafted saved file (already known, belongs to the persistence review).
- **Work per event:** linear in the queue length n, which the operator controls. Debug build, position report / edit: n=500, 0.05 ms / 0.4 ms; n=5,000, 0.4 ms / 4 ms; n=50,000, 4 ms / 39 ms.
- **Tests that filter:** `step` hides preload effects from the older tests, but `PreloadTests` and the walk read them unfiltered. The walk's check "slot equals `preloadCandidate`" uses the code's own rule; the literal expectations are in `PreloadTests`.
- **Why the walk missed 1 to 6:** it checks resources (players, timers, curtain), not whether the right item or slide is on stage.

## Ran

- `swift test --package-path Packages/PresenterCore` in the worktree: 72 tests passed.
- Scratch event sequences for findings 1 to 6 and candidate (b), and the timings.
- 35 single-line changes, each with the full suite, sources compared identical afterwards.
- The fixes for 1, 2 and 5 together, with the full suite: only the four cells named in finding 1 failed.

Not checked: real players or a real effect handler, macOS 14 and 15, `ShowController`, models and persistence (other reviewers).
