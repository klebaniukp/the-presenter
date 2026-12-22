# Review: paged player, PDF, images, safe mode (M4)

Reviewer: Opus, 2026-12-22, commit `fc79949`. Read-only; probes ran in a copy of the two packages outside the repository.

**Verdict: Ready after fixes.** Blocking: none. Should fix: 1. Minor: none.

## Should fix

### 1. A slide that is itself fast enough fails the whole deck when the renderer was still finishing something else

`Packages/PresenterPlayers/Sources/PresenterPlayers/PagedPlayer.swift:395-396` and `:355-359`

```swift
            // The renderer is alive but was busy with a slide nobody wants any more: the new slide gets its full time.
            if let deadline, deadline.slide != wanted { startDeadline() }
```
```swift
            render(request.slide, size: request.size) { player, result in
                player.currentThumbnail = nil
                request.reply.resume(returning: try? result.get())
                player.renderNext()
            }
```

Spec C2: the deadline "restarts only when the renderer finishes another slide meanwhile, so a slide fails at the latest just under 10 s after its press."

**What is wrong.** Only one render runs at a time, and one already running is not interrupted. When the speaker asks for an unprepared slide, its 5 s start at once, although its render may first wait for another one. When that other one finishes, the code restarts the 5 s only if the wanted slide changed since the clock started. If the speaker pressed once and waits, it did not change, so there is no restart. After a thumbnail there is never a restart. The comment and C2 promise the full time in these cases.

**Scenario.** A deck with heavy vector pages, about 2.8 s each. The speaker presses Next (the player begins preparing a later neighbour), and the operator then jumps to slide 15. The neighbour takes 2.8 s, slide 15 would take 2.8 s, and at 5 s the player sends `failed`: the deck leaves the stage. The same jump without the Next before it works. Next, Back, Back does the same, and so does a thumbnail being drawn when the jump comes.

**Evidence: verified** by running the real player with its real 5 s deadline.

| Run | Result |
|---|---|
| Generated PDF, 7,500 curves a page, 3840 x 2160; one page takes 2.7 to 2.8 s | |
| jump to 15 with nothing else running | shown after 2.86 s |
| Next, then jump to 15 | `failed`, "slide not ready in time", at 5.33 s |
| Fake source, 3 s a slide | |
| jump to 15 only | shown after 3.08 s |
| Next, Back, Back | `failed` at 5.2 s |
| Next, then jump to 15 | `failed` at 5.0 s |
| jump to 15 while a thumbnail is drawn | `failed` at 5.0 s |

**How likely.** It needs the two renders to add up to more than 5 s, and a move to a slide that is not prepared. The coder's test deck takes 6 to 51 ms a slide, so ordinary decks are far from it. No existing test covers it: `aSlideAskedForDuringASlowRenderGetsItsFullTime` changes the wanted slide twice, the one case that works.

**Smallest fix.** At line 396 restart whenever a deadline is running (this point is reached only if the finished slide is not the wanted one), and do the same when a thumbnail finishes, before `renderNext()`. The wanted slide is always rendered next, so the limit of just under 10 s in C2 holds. Tried in the copy: the three failing fake-source cases now show their slide after 6.3 to 6.4 s and the existing 100 tests pass. Add tests for one press during a neighbour's render and during a thumbnail.

## Checked and found sound

Run:
- `swift test` for the package: 100 tests pass.
- Memory, 30 PNGs of 3840 x 2160 rendered three times over: steady at 13 MB between renders. PDF with 60 full-page 4K photos (183 MB), two passes: levels off at 437 MB, of which 381 MB was there before opening (the test's own fixtures).
- PDF boxes: crop box larger than the page, reversed corners, no box at all, a page 1e12 points wide, a page 1e-31 points wide, with and without a notes half: right size, no trap. A crop box fully outside the page or a zero-size page is reported as unreadable.
- Images 20000 x 1 and 1 x 20000: no trap. 14000 x 14000 (196 megapixels): 0.88 s, peak memory of the process 827 MB, which includes making the test file.
- Safe mode's "is any image readable" check at 1 x 1 pixel: right for ten shapes from 7680 x 1080 to 1080 x 3840.

Read, not run separately:
- Event order: every event is the last thing its method does; `finish` drops the sink first; commands before `started` and after `ended`, `failed` or `stop` are ignored. A deadline that ends just as its slide arrives is cancelled and does nothing.
- Presses count from the wanted slide, so none is lost or doubled while a slide is pending. An answer for a slide no longer near is thrown away and never reaches the view.
- Pictures alive: at most 4 prepared, plus the visible one if it has left that range, plus one being drawn. One render at a time.
- Waiting callers (preload, notes, thumbnails) are each answered once, also on `stop` and on a failed opening.
- Opening, listing, sorting and decoding run on each source's own queue, not the main thread. Nothing in the sources depends on state that changes across an `await`.
- Hiding comments changes only a display flag in memory; notes do not read it. Thumbnails hide comments too.
- Rotation, crop and all four notes sides are covered by tests that would fail if the maths were wrong.
- Manifest: names cannot leave the folder, absurd rectangles are skipped, missing images keep the numbering, JSON cannot carry NaN.

## Not checked

- A real display, real speaker decks, macOS 14 and 15.
- Files changing on disk during a PDF render; a decoder that hangs or crashes inside PDFKit or ImageIO.
- `VideoOverlays.swift`, `VideoPlayer.swift`, `VideoView.swift`, `OwnPlayerFactory.swift` (another reviewer).
- The coders' mutation runs.
