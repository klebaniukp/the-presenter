# Review: engine spikes S2 (Keynote) and S3 (PowerPoint)

Scope: `git diff fix/p0.0-review..HEAD -- Spikes`, branch `spike/s3-powerpoint-tool`, 2026-12-22. Only two questions: is the live run safe, and are the numbers true.

**Verdict: Ready after fixes.**

- **Safety: no blocking finding.** No code path quits an app, closes a document, deletes the owner's files or resends a timed-out command.
- **Truth: fix 1 to 9 before the live run.** Each can put a wrong verdict or number into the results table. Finding 2 is triggered by the run sheet as written.

"verified" means: run in a temporary copy of the packages against their own fake apps (waits shortened, so "30 ms" below stands for the real 2 s). It proves what the tool concludes from given app behaviour, **not** that the real apps behave that way. Each finding says which behaviour is assumed.

## Blocking

None.

## Should fix

### 1. Keynote `end-test` says the show ended when `playing` was never true

`Spikes/keynote-engine/Sources/KeynoteSpikeKit/EndCommands.swift:67` and `:134`

```swift
guard show != nil || playing == true else {          // 67: a window alone is enough to go on
if state == nil, now.playing == false { state = elapsed }   // 134: "false" counts as "turned false"
```

Scenario: the owner types `keynote-spike end-test`. The show window appears, but `playing` reads false throughout. This is plausible: the dictionary marks `playing` hidden, in a suite of "Deprecated Keynote application properties", and the spec lists it as unproven. The first press is then reported as the end of the show, while the show is still running.

verified, fake with `playing` stuck at false and a show that never ends:
```
exit 0 showStillOnScreen true
from slide 3, ended after press 1: `playing` false after 0.0 ms, show window still on screen.
ROW 9 [works]
```
Row 9 decides how the real engine detects the end of a deck.
Smallest fix: use `playing == false` as a signal only if it read true after this start.

### 2. Keynote `next` keeps pressing after the show has ended

`Spikes/keynote-engine/Sources/KeynoteSpikeKit/ShowCommands.swift:58-63`: `press` calls `requireDocument()` but never checks that a show is running, before or between presses (`burst`, line 111, has no check either). The PowerPoint tool does both.

```swift
func press(_ event: AppleEvent, _ presses: Presses) throws -> Int32 {
    try requireDocument()
```

Scenario: run sheet step 5, `T next --count 12 --every 1500` on K1. K1 needs 10 presses to end (1 + 3 builds + 1 + 1 + 1 + 2 builds + 1; slide 5 is skipped), so presses 11 and 12 go to Keynote with no show. The same happens if the owner presses Escape during the series.

verified, K1 shape in the fake, assuming the editor shows slide 4 after the show:
- Keynote ignores the extra presses: `presses sent 12`, and `Press 10: ... slide 6 to 4 after 0.0 ms` is recorded as a position lag in row 5, although it is the show closing.
- Keynote rejects them: `Press 11: Apple Event error -1708`, and row 4 becomes `[doesn't]` although all 10 real presses worked.

Smallest fix: `requireShow()` first, and stop the series when `playing` changes from true to false.

### 3. Keynote `goto` gives `works` from a property that may describe the editor

`Spikes/keynote-engine/Sources/KeynoteSpikeKit/ShowCommands.swift:164-169`

```swift
if let lag = waitUntil(since: jump.sentAt, ..., { slideNumber() == target }) {
    record("show", row: "6", verdict: .works, ...
```

`slideNumber()` reads `current slide` of the document. Keynote's dictionary describes it as "The currently selected slide, or the slide that would display if the presentation was started."

Scenario: `T goto 4`. The hidden `show` command selects slide 4 in the editor and the audience still sees slide 1. The tool prints "Worked" and row 6 says `works`. Whether the core can jump during a show is one of the main questions of this spike.

The description is verified with `sdef`; the scenario is reasoned, not run (only the live app can tell).
Smallest fix: verdict `look at the screen` instead of `works`.

### 4. PowerPoint `next` can measure the previous press

`Spikes/powerpoint-engine/Sources/powerpoint-spike/SteppingCommands.swift:24-31`

```swift
let before = last                       // state seen just after the previous press, not re-read
...
now = try showState()                   // window count, state, position, slide: four separate events
return now.changed(from: before)        // any one field differing counts as the effect
```

The position and the slide index are read one after the other, and polling stops at the first difference. If the show moves on between the two reads, or changes later than the wait, the stored state is stale. The next press then sees "a change" at once that is not its own, and the error passes on to every later press.

Scenario: `T next --count 12 --every 1500`. The pause does not help, because the state is not read again after it.

verified, fake where every press really takes 10 ms and the show position follows 5 ms after the slide index, `--every 100`:
```
press 1: slide 1 -> 2, position 1 -> 1, changed after 10.8 ms
press 2: slide 2 -> 2, position 1 -> 2, changed after 0.9 ms, same slide
press 3: slide 2 -> 3, changed after 0.7 ms
5 of 5 presses, slide 1 -> 5        (it was on slide 6)
ROW 5 effect lag: median 0.9 ms     (truth: 10 ms)
```
Smallest fix: read `before` again just before each press, as the Keynote tool does.

### 5. PowerPoint `export` says `works` for any file that appears

`Spikes/powerpoint-engine/Sources/powerpoint-spike/OutputCommands.swift:29` and `:56`

```swift
let now = files(in: directory).filter { before[$0.key] != $0.value }   // the whole --out folder, hidden files too
verdict(RowID.export, name, failure == nil ? .works : .caveat, note, ...)
```

Neither the type nor the number of files is checked. The spec lists it as open whether `save ... as` accepts the PNG value at all.

verified, `export --as png`:
- The app ignores the format and writes one non-image file: `files: 1, size unknown`, `ROW 10 [works]`, exit 0.
- The app writes nothing and Finder writes `.DS_Store` into the folder (step 2 keeps Finder in front): `ROW 10 [works]`, exit 0.
- The existing test `exportCountsTheNewFilesAndReadsTheirSize` accepts 2 images for a 6-slide deck as `works`.

Smallest fix: look only at the export's own target, count readable images or PDF pages, and give `works` only when the count equals the slide count (the Keynote tool compares it).

### 6. PowerPoint row 11 says `works` when the command did nothing

`Spikes/powerpoint-engine/Sources/powerpoint-spike/Session.swift:182-184`

```swift
} else {
    print("focus: PowerPoint stayed behind")
    verdict(RowID.focus, command, .works, "PowerPoint stayed behind")
```

Row 11 is "Works while not frontmost; focus not stolen". `recordFocus` never learns whether the command had an effect.

verified:
```
goto, no candidate reached the slide, exit 1:  ROW 6 [doesn't]   ROW 11 [works]
next, timed out, no change, exit 1:            ROW 4 [works with caveat]   ROW 11 [works]
```
If PowerPoint ignores commands while in the background, the table would claim the opposite.
Smallest fix: pass "effect seen" as the Keynote tool does, and give `look at the screen` without it.

### 7. A PowerPoint Next that timed out with no effect is `works with caveat`

`Spikes/powerpoint-engine/Sources/powerpoint-spike/SteppingCommands.swift:73` (same rule at `:106`, `:184`, `:238`)

```swift
verdict(RowID.stepping, command, failure.kind == .timeout ? .caveat : .no, note)
```

verified: one press, no reply, slide 1 -> 1, exit 1, and row 4 reads `[works with caveat]`.
Smallest fix: `look at the screen`, as in the Keynote tool.

### 8. In PowerPoint's table an old success hides a newer failed run

`Spikes/powerpoint-engine/Sources/powerpoint-spike/StartCommands.swift:104-110` stops without a verdict and logs the failed event without a row:

```swift
guard let failure = try measure(event).sample.failure else { continue }
if failure.kind == .timeout || failure.kind == .notRunning {
    throw .failed("\(event.name): \(describe(failure)); not repeated")
```

Scenario: `start` works. Later, with a dialog open, `start` times out in its set-up and exits 1. `T table` still shows the old success, with no failure count.

verified: exit 0, then exit 1 with `set range type: timeout (-1712)`, then `ROW 2 [works] reply: n=1 ... start: from 1: window 0.4 ms, position 0.5 ms`.
`open` has the same gap at `StartCommands.swift:50` ("could not open" records no verdict; reasoned, not run).
Smallest fix: record a verdict before each of these exits.

### 9. PowerPoint `goto` tries the second way after the first timed out

`Spikes/powerpoint-engine/Sources/powerpoint-spike/SteppingCommands.swift:132-135`

```swift
guard let effect = done.value.lag else {
    print("\(label): reply \(reply), did not reach slide \(target)")
    continue
}
```

There is no check for a timeout. The app may still carry out the first jump, and the second way gets the credit. Both jumps name the same slide, so this misleads but does not skip a slide.

verified, the first way times out but runs late, the second way always returns an error:
```
go to slide on the document window view: reply other (-1708) ..., slide 4 after 5.9 ms: worked
ROW 6 [works with caveat] goto: only go to slide on the document window view worked
```
Smallest fix: stop after a timeout, as the Keynote tool does, and do not credit a candidate whose own event failed.

## Minor

### 10. PowerPoint's table mixes different measurements in one median

`Spikes/powerpoint-engine/Sources/powerpoint-spike/Results.swift:44-47` collects all times of a row, whatever the command.

verified: a start lag of 1800 ms and a next lag of 40 ms give `ROW 5 effect lag: n=2, ... median 920.0`, a value nothing had. PNG and PDF export times are merged in row 10 in the same way, and next, previous and burst in row 4. The run logs keep the separate values. Smallest fix: group by command, as the Keynote table does.

### 11. PowerPoint `start` waits only 2 s after the reply, then says `doesn't`

`Spikes/powerpoint-engine/Sources/powerpoint-spike/StartCommands.swift:125` uses the general 2 s effect wait; the Keynote tool allows 10 s for a start.

verified: a show that appears after twice the wait gives exit 1 and `ROW 2 [doesn't] ... window not seen, position not confirmed`. Whether PowerPoint is ever that slow is not known.

### 12. PowerPoint `end-test` accepts an end screen that was already there

`Spikes/powerpoint-engine/Sources/powerpoint-spike/SteppingCommands.swift:189` reads the state before pressing, but does not check it for "done"; `:206` then counts it.

verified, state already "done" and still "done" after the jump to the last slide: `ended by state after press 1 (0.5 ms)`, `ROW 9 [works]`. It needs `end-test` straight after a series that reached the end screen; the run sheet starts a new show in between. Smallest fix: refuse if the state is already "done".

### 13. The click counter misses animations on layouts and masters

`Spikes/powerpoint-engine/Sources/powerpoint-spike/ClickCounter.swift:63-66` reads only the slide part. With this in `slideLayout1.xml`, used by all slides:

```xml
<p:timing>...<p:cTn nodeType="mainSeq">...<p:cTn presetClass="entr" nodeType="clickEffect"/>...</p:timing>
```

verified: the counts are the same with and without it (3, 0, 0, 2, 1). That PowerPoint waits for a click on such an effect is reasoned, not run. Speaker templates with animated layouts are rare; state it as a known limit in FINDINGS.

Checked and right on the fixture: slide order from `presentation.xml`, hidden slides, "with previous" and "after previous" not counted, `AlternateContent` counted once. Shape triggers are excluded by the code (read, not run).

### 14. App error texts go into the pasted table and can name a deck

`Spikes/keynote-engine/Sources/KeynoteSpikeKit/ShowCommands.swift:104` (`note: "press \(press): \(failure.message)"`); PowerPoint does the same through `describe(failure)`. The kit removes directories, not document names.

verified with a made-up error text: `ROW 4 ... show next: press 1: Can't get document "Client Deck.key".` Whether the real apps put names into error texts is not known. Run sheet step 12 already asks the owner to check for client names. Smallest fix: put only the error code into notes.

### 15. `make-dialog-decks.py` overwrites same-named files in the output folder

`Spikes/powerpoint-engine/make-dialog-decks.py:137`: `truncated.write_bytes(...)`, no check for an existing file.

verified: an existing `P1-truncated.pptx` was replaced without a message. Only `<name>-truncated`, `-missing-font` and `-missing-video` are affected, and the source stayed byte-identical even with the output folder set to its own folder.

### 16. Keynote row 11 can pair an old verdict with a newer, contradicting note

`Spikes/keynote-engine/Sources/KeynoteSpikeKit/Table.swift:37` and `:47` pick the last verdict and the last note separately.

verified: one `next` in the background, then one with Keynote in front, gives `ROW 11 [works] ... Keynote was frontmost, so this run says nothing about focus`.

## Safety questions, answered

| Question | Answer |
|---|---|
| Quit, close, delete, move | No such event or call (read). `clicks` deletes only its own temporary folder |
| Save | The only `save` event is PowerPoint's export, always to a new time-stamped name. **Not verified:** whether PowerPoint then treats the open presentation as the exported file. After `export`, look at the window title before saving anything by hand |
| Changes to the deck | PowerPoint `start` sets five show settings in the open presentation and does not restore them. They are not saved, but PowerPoint may ask on closing: answer "Don't Save". **Not verified:** whether "show with presenter" is kept per deck or for the whole app |
| Export target | Keynote: `<out>/png` or `<out>/deck.pdf`, refused if it exists. PowerPoint: `<out>/export-<time>`. Both create `--out` if missing |
| Notes, window titles, deck names in logs | Notes: only the length is logged. Window titles: never read. Deck file name: in the local run log, not in the table (verified with `clicks`), apart from finding 14 |
| Consent prompt | Only `probe --ask` uses a sender that may prompt (read). Without consent the other subcommands exit 3. `open` with the app closed still launches it and opens the deck first; that is its documented job |
| Timeouts | A timed-out command is never sent again. Finding 9 sends a different one |
| Loops | `end-test` stops at 30 presses, the slide switcher at the slide distance, `watch` at its time. `--count` has no upper limit in PowerPoint (500 in Keynote), but any failed press ends the series |
| Control-C | Nothing persistent is left (reasoned). During Keynote `goto` the slide switcher may stay visible, and after `freeze on` the output stays frozen until `freeze off` |

Latency: reply time includes the queue hop and looking up the app's process, the same way for every command. The lookup measured 0.07 ms median, 0.55 ms at most over 200 calls (with Finder, no event sent), so it does not distort the results.

## What was run

| Check | Result |
|---|---|
| `pgrep -x Keynote`, `pgrep -x "Microsoft PowerPoint"` before, during and after | no process |
| `swift test`, `engine-kit` / `keynote-engine` / `powerpoint-engine` | 32 / 60 / 56 tests passed |
| `python3 -m unittest discover Spikes/powerpoint-engine` | 7 tests, OK |
| 12 extra tests and `clicks`, `table`, `make-dialog-decks.py` in a temporary copy | outputs quoted above; copy deleted |
| `sdef` for both apps, read statically | `current slide`, `playing`, `go to slide`, show settings, `save` |

No Apple Event was sent to either app and no tool subcommand other than `clicks` and `table` was run. The existing tests were read for the main commands, not in full; apart from the export test in finding 5, no test that cannot fail was found.

Not checked: anything only the live apps can show, the opening of files through macOS, macOS 14 and 15.
