# M7 U10: wiring and end to end (2026-12-22)

Branch `feat/m7-10-wiring`. Nothing committed.

## Changed (under `Packages/PresenterLibrary` unless named)
- `Sources/PresenterLibrary/EntryProcessor.swift` (new): PDF, images, video to `AssetWriter`; PowerPoint to `PPTXCheck` (no copy, no thumbnails, no `assets.missing`); Keynote a package with something in it or a file beginning `PK\x03\x04`, else `file.damaged`, and always `keynote.unchecked`; HTML an unchecked empty outcome.
- `Sources/PresenterLibrary/Library.swift`: `open(root:)` uses `EntryProcessor`; `NoProcessing` removed; a duplicate needs the same checksum and kind.
- `Tests/.../EntryProcessorTests.swift`, `LibraryRunTests.swift` (new): the spec's list. `LibraryTests.swift`: one new row for the kind rule.
- Test helpers reused instead of copied, which touched files outside the unit's list: `LibraryFixtures.swift` (`open(processor:)`, `reaches(within:)`), `ImportFixtures.swift` (`eventually(within:)`), `AssetWriterTests.swift` (`Bench`, `Colour`, `Pixels`, `picture(at:)` no longer private), `PPTXCheckTests.swift` (`deck()` no longer private). Defaults unchanged.
- `docs/WORK_PLAN.md`: M7 lines "import" and "badge" ticked with notes; the others have notes and stay open, with a paragraph on the acceptance line.

## Checks
| Check | Result |
|---|---|
| Clean `swift build --build-tests`, PresenterLibrary and PresenterPlayers | exit 0, `warnings 0 errors 0` for both |
| `swift test --package-path Packages/PresenterLibrary`, five in a row, final sources | five times exit 0, `269 tests in 6 suites passed` after 100.4, 112.0, 44.3, 24.0, 22.4 s (load average 65 down to 30) |
| `scripts/test.sh` | exit 0, `All 6 packages passed` |
| Forbidden-pattern grep over `Sources` | empty |
| Temporary files | none left from this work; one folder from 10:49 (before this unit) is in the temporary directory |
| `Application Support/Presenter` | not created (also asserted by every run test) |

Mutations, each restored and identical byte for byte (`shasum -c` OK):

| Mutation | Failed |
|---|---|
| (i) `commit` does not compare the kind | `theSameBytesUnderAnotherKindAreANewEntry` |
| (ii) PowerPoint entry given `assets.missing` | `aPowerPointDeckIsCheckedAndGetsNoCopy`, `eachKindIsImportedCheckedAndPlayed` |
| (iii) work folder kept after a cancelled check | `aRealCheckThatIsCancelledLeavesNothingBehind` |
| (iv) `open(root:)` uses a processor that does nothing | `eachKindIsImportedCheckedAndPlayed`, `wrongFilesAreBadged` |
| (v) a Keynote file that is not a ZIP accepted | `aKeynoteDeckIsOnlyLookedAt` |

## Failure seen, not from this unit
`aCheckStoppedByCloseIsNotCountedAsACrash` (`LibraryTests.swift:375` and `:378`, `staged` not empty and `attempts` not 0) failed in run 2 of the first series of five, then, in an alternating comparison, in 1 of 8 runs with the new suites and in 1 of 8 runs with them skipped. Cause (reasoned): the test relies on the app's 2 s close limit, and the check's utility-priority work can take longer on a loaded Mac. Another worktree's test run was loading the machine for part of this time. **Fix made:** that test sets `closeSeconds = 60`. The five runs above are after it. The new tests likewise wait for the staging folder to empty instead of asserting it at once: a check is `done` before its work folder is removed.

## Timings, generated 50 MB PPTX (50,020,728 bytes, 2 embedded videos of 15 MB, 10 stored pictures, 20 slides)
| Build | Copy | Check |
|---|---|---|
| Debug, in the test run, moderate load | 0.04 s | 0.04 s |
| Debug, load average about 60 to 100 | 0.2 to 1.5 s | 1.0 to 1.4 s |
| Release, throwaway package outside the repository (removed), first run of the process | 0.08 s | 0.51 s |
| Release, runs 2 and 3 | 0.07 to 0.08 s | 0.05 s |

The release figures were taken at load average 15, so not on a quiet Mac. The first run includes the one-time font reading. All are far under 30 s and the 5 s goal. It is a generated deck: little XML, small video pictures.

## Differences from the spec and judgement calls
- "a file must start as a ZIP ... else `file.damaged`, then `keynote.unchecked`": read as `keynote.unchecked` always (the catalogue says "Always"), so a bad Keynote file has both.
- Unchanged from U6 and worth knowing: if the staging folder for a check cannot be made (disk full), `Library.outcomeWithoutCheck` still gives a PowerPoint or Keynote entry `assets.missing`. The "no `assets.missing`" rule is applied to the processor only.
- The two-entries-or-duplicate test is in `LibraryTests.swift` with the fake processor (it is library logic), not repeated with the real one.

## Follow-up issues to open
1. **Offer to install missing fonts (user scope)**
   M7 reports missing fonts (`pptx.font-missing`) but cannot install them.
   Installing changes the user's system fonts, so it needs UI and a clear consent step.
   Decide the sources (the deck's embedded fonts, files beside the deck) and how to undo it.
2. **Transcode videos that the Mac cannot play smoothly or at all to H.264**
   `video.unplayable`, `video.heavy` and `pptx.video-format` only tell the operator to convert.
   A transcode makes a second video file, so it needs UI, progress, cancel and disk-space rules.
   The original entry must stay untouched.
3. **Run the file checks in a separate helper process (before M10)**
   A file that crashes PDFKit, ImageIO or AVFoundation takes the app down, possibly during a show.
   The two-attempt rule stops a crash loop, not the first crash, and in-process deadlines cannot free hung threads or memory.
   Move checking and asset drawing into a helper (XPC) that can be killed.
4. **Detect video and scripts inside PDF files**
   Preflight does not see them, and the PDF player shows only the pages.
   A speaker would find out on stage that the video does not play.
   Detect them and add an issue to the catalogue.
5. **Archives that lie about their unpacked size (M6, before PowerPoint opens a deck)**
   Our ZIP reader stops at the declared size, and the declared total is limited.
   PowerPoint may unpack much more from an archive that declares too little; only unpacking everything would show it.
   Decide in M6 whether to verify every entry's real size before handing a deck to the engine.

## Not verified
- Real speaker decks, real Keynote files, and a real stick.
- macOS 14 and 15.
- A quiet-machine release timing.
- Under extreme load, the video player's own 5 s first-frame deadline could make a video test fail (`video.unplayable` or `tooSlow`). Not seen in any run here, including at load average about 100 for the new suites.
- A write still running when a cancelled check's work folder is removed could leave it until the next open (the window is very small; not seen).
