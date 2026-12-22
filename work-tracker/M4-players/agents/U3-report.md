# U3 report: paged player

Status: done, not committed. 2026-12-22.

## What changed (all under `Packages/PresenterPlayers`)

- `Sources/PresenterPlayers/StagePlayer.swift`: the hosting protocol, as in the spec.
- `PageSource.swift`: `PixelSize`, `PageSource`, `PageDecoration`.
- `PagedPlayer.swift`: `PagedOptions` and the shared player (navigation, cache, deadline, auto-advance, preload, thumbnails).
- `PageView.swift`: layer-hosting view, picture aspect-fit on black, no implicit animations.
- `PlayerLog.swift`: the `players` logger.
- `Tests/PresenterPlayersTests/PagedPlayerTests.swift`, `TestImages.swift`.
- `Package.swift` and the scaffold placeholder are untouched: the manifest already had what is needed, and the spec does not ask for the placeholder's removal.

## Checks run

| Check | Result |
|---|---|
| `swift build --package-path Packages/PresenterPlayers` | `Build complete!`, no warnings |
| Clean build with tests into a separate folder | exit 0; no compiler warnings. SwiftPM itself printed 58 "Stale file ... outside of the allowed root paths" lines about that separate folder |
| `swift test --package-path Packages/PresenterPlayers`, three times | exit 0 each: `Test run with 30 tests in 1 suite passed after 0.120 / 0.132 / 0.129 seconds` |
| Same suite 15 more times with ten CPU-bound processes running | all passed, 0.13 to 0.29 s |
| `grep -rn "try!\|fatalError\|as!" Packages/PresenterPlayers/Sources` | empty |

30 test functions; the command table alone is 56 cases (7 commands x 4 positions x loops). The placeholder test is included in the 30.

Mutations of `PagedPlayer.swift`, each restored; SHA-256 is the same before and after:

| Mutation | Failing test |
|---|---|
| (i) `ended` sent twice | `nothingFollowsEnded`, `command`, `aBadLastSlideStillEndsTheDeck` |
| (ii) Next accepted while the last slide is pending | `nextIsIgnoredWhileTheLastSlideIsPending` |
| (iii) cache limit removed | `theCacheHoldsAtMostFourSlides` |
| (iv) bad slide sends `failed` | `aBadSlideIsBlackAndTheDeckGoesOn` and two more |
| (iv) bad slide traps | the test process dies, exit 1 |
| (v) `stop` emits | `stopIsSilentAndIdempotent` |
| extra: each press restarts the deadline | `pressingAgainDoesNotExtendTheDeadlineOfAHungRender` |
| extra: resize clears the picture | `resizeKeepsTheOldPictureUntilTheNewOneIsReady` |

`scripts/test.sh` was not run, as instructed (another coder is in `PresenterCore`).

## Differences from the spec and choices it leaves open

1. **Deadline under repeated presses.** The spec says a requested slide not shown within 5 s fails. Restarting the clock on every press would hide a hung render for as long as someone keeps pressing, so a press does not restart it. If the renderer finishes another slide meanwhile, the clock restarts for the newly wanted slide. So a hang fails 5 s after the first unanswered request, and a later request can fail sooner than 5 s after its own press; in the slowest case a slide can take just under 10 s before `failed`.
2. **`init` has one more parameter**, `sleep:`, with a default, the same shape as in `PlayerCoordinator`, for the injected clock.
3. `PixelSize` has `let` fields, so the clamp cannot be bypassed.
4. Commands between `start` and `started` are ignored.
5. With `loops`, Next on a last slide still being prepared is ignored too; it does not wrap.
6. `preload()` throws if slide 1 is unreadable (unless `toleratesBadStartSlide`); a bad slide 2 does not. If `start` arrives during a preload, the preload returns normally once the file is open. After a failed open the file is not tried again: `start` fails with the same reason.
7. After a resize, prepared slides of the old size stay usable until replaced, so Next stays immediate. If the new render fails, the old-size picture stays rather than turning black.
8. `currentFrame()` is the slide picture without the black bars. A black slide gives a 1 x 1 black image, not nil; nil means nothing was shown yet.
9. Beside the 4 cached images, the view holds its picture while a far slide is prepared, and one render may be in flight.
10. The log's "kind" is the page source's type name.

## Notes for the units that implement `PageSource`

- Conform with an `actor` (own serial queue). The player calls `open` once and first, and never two `render` calls at once. `notes(for:)` can arrive while a render runs and waits its turn on the actor.
- Any error from `render` makes that slide black; the error's reason is shown only for the start slide. Thumbnails use the same `render` with a small square `fitting`, after the stage's own slides.
- Keep the page's proportions and fill `fitting` as far as possible. A smaller image is scaled up by the view.
- `render` is not interrupted on `stop`, only its task is cancelled; check `Task.isCancelled` between steps if a page has several.
- The factories need `import PresenterCore`, and pass `url`-based sources to the internal `init`. Set `toleratesBadStartSlide: true` for safe mode. "Fails only if no image at all is readable" must be decided in the safe-mode source's `open`: the player does not know it.
- `PageDecoration`: rectangles are in the view's root layer, origin bottom left (the manifest's is top left). `show` is called once per visit to a page and must remove the previous page's overlays; `layout` on view or picture resize. It starts unmuted. On a black slide the rectangle is the whole view. `currentFrame()` does not include overlays: safe mode must add that if stills should show them.
- The player holds the decoration strongly.

## Not verified

- Anything on a real display or in a window, real decks, 4K timing and memory in use.
- The default clock (`Task.sleep`) is not exercised; every test uses the manual one.
- Log output was not read back.
- macOS 14 and 15.
