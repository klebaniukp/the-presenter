# Fix round: seven findings in the checks (K1, K2, K3, K4, K5, K7, S5)

2026-12-22, branch `fix/m7-review-checks`, nothing committed. Apple M4 Max, macOS 26.7.

## Per finding

- **K1, sound that cannot be decoded** (`VideoCheck.swift`). `isDecodable` is read for each enabled sound track. New row `video.sound-unplayable` when there are sound tracks and **none** decodes; a track that does not decode also no longer counts for `video.sound-first`. With one good track beside a bad one there is no issue, because the text "the sound cannot be played" would then be untrue.
  - Measured, silently (asset reader to PCM, nothing sent to a device), on `ffmpeg` files: WMA in `.mov` and TrueHD in `.mp4` give `isDecodable=false`, `startReading` fails (`AVFoundationErrorDomain -11800`), **0 samples**. AAC control: 88,200 samples. DTS and MP2 in `.mp4`: no sound track is listed at all; added to "Not detected".
  - A video inside a PPTX is covered by the same function and has its own test.
  - Test fixture: a generated clip whose `lpcm` sound tag is overwritten; `TestMovie.clip` got a `soundTracks` parameter.
- **K2, native font names** (`FontCatalogue.swift`). Family and full names (ids 1, 4, 16) in every language of each face's `name` table are added, bounds-checked. No full-width folding: not needed, the table holds the names as decks write them.
  - Real fonts, release build: all of the reviewer's names are now found (ＭＳ Ｐゴシック, 宋体, 等线, 微软雅黑, 맑은 고딕, 游ゴシック, メイリオ, 新細明體, 굴림 and others). 標楷體 stays missing; I saw no font file for it on this Mac.
  - Test fixture: Geneva from macOS copied to a temporary folder with a name table of its own (English, Japanese and Chinese Windows records, one Macintosh Japanese record, one record pointing past the table).
  - Cost, once per run, release build: read time 0.4 s before, 0.5 s after; peak memory 44 MB before, 80 MB after.
- **K3, other video formats** (`PPTXCheck.swift`). New row `pptx.video-unchecked` with slide numbers, amber, `isComplete` false. `.3gp` and `.3g2` joined the checkable set after `checkVideo` gave no issue for four such files on their own (H.264, H.263, MPEG-4 with AAC).
- **K4, cut `.mpg`**. Spec only: added to "Not detected". Confirmed that a half-length MPEG-2 `.mpg` checks green.
- **K5, missing sound or picture** (`PPTXInspector.swift`, `PPTXCheck.swift`). Told apart by use: only a relationship that a shape on a slide points to counts (`blip` and `snd` inside the shape tree; a sound picture's `audioFile`, `wavAudioFile` and `media`), and only when its internal target is not in the archive. A sound with one of its two names present is not reported. Relationships that no shape points to, and `r:embed=""`, give nothing. Amber.
- **K7, hidden slides**. An issue that concerns hidden slides alone is amber at most and says so: "On hidden slide N: …", or "The slide is hidden." after the text. For the merged `pptx.media-linked`, red now needs a video or sound on a shown slide (or one that no slide can be named for).
- **S5, abandoned checks**. The video loop ends after the first late check, and after a stalled extraction; the videos left are `pptx.partly-checked`. One deck can now leave at most one thread behind from this loop.

## Catalogue rows (`spec.md`)

| Change | Row |
|---|---|
| New | `video.sound-unplayable`, amber, "The sound of this video cannot be played on this Mac." |
| New | `pptx.video-unchecked`, amber, "On slide N: this video's format cannot be checked here and may not play; convert it to MP4." |
| New text, same id | `pptx.media-linked`, amber, "Some sounds or pictures are missing from the file. Ask for the deck with media included." |
| Changed | `pptx.partly-checked`: also a late or stalled video check |
| Added note | hidden-slide rule under the table |

Also updated: "Not detected", the "Font present" paragraph, U9 step 5.

## What was run

- `swift build --build-tests`, also from an empty build folder: no warnings.
- `swift test --package-path Packages/PresenterLibrary`: exit 0 five times in a row on the final tree, **281 tests** (269 before).
- Mutations, each failing a test and restored byte-identical: K1 (row not added); K2 (table names not read); K3 (old "too large" answer; `.3gp` taken out); K5 (missing parts ignored); K7 (video text not capped; other issues not capped); S5 (loop goes on after a late check; after a stall).
- Forbidden-pattern search over added lines (`try!`, `as!`, `fatalError`, `precondition`, force unwrap): empty. No home paths in changed files.
- `git status --short`: 4 sources, 4 test files, `spec.md`, this report.
- Theme fonts in PowerPoint's `.thmx` files: **39 names, 11 missing**, the same 11 as before (Aptos Display, Arial Nova Light, Felix Titling, JasmineUPC, Neue Haas Grotesk Text Pro, Oswald SemiBold, Raleway, Trade Gothic Next Light, Univers Condensed, Univers Condensed Light, Walbaum Display), in 25 of 58 files. The old catalogue under the same script also gives 39 and 11. The earlier report said 35 names; two of the extra four are placeholders, the other two I cannot reconstruct.
- Merge with `origin/feat/m7-cloud-fonts`, tried in a scratch copy: source and tests merge without conflict, 287 tests pass. My new font test sits above the older ones for that reason.

## For the orchestrator

1. Fixed after review, see "Follow-up" below: the videos left after a hung check no longer get the "too large" text.
2. As ordered, a missing embedded sound is amber, while a linked sound and a missing video are red. The reviewer proposed red for sound.
3. A video that hangs, hidden or not, stops the check of the videos after it.
4. The font catalogue is read inside the watched deck read and reports no progress. Read time was 0.5 s at utility, 1.2 s in a debug build, 2.7 s at background priority; the limit is 30 s. A test with a 2 s limit did trip on it.

## Not verified

- Nothing was played or listened to. `VideoPlayer` was not run on the sound files in this round.
- No real speaker decks: whether healthy ones have shapes pointing at dead targets (a target written `NULL`, for instance) is not known. Such a shape would be reported.
- What PowerPoint does with a missing sound or picture, and whether it plays `.3gp` inside a deck. `.3gp` with AMR sound (no encoder here).
- macOS 14 and 15: which formats decode may differ.

## Follow-up: own text for the videos left after a hung check

- New row under the id `pptx.partly-checked`, amber: "A video in this deck could not be checked in time, so the videos after it were not checked." Its slides are those of the videos not started; of hidden slides alone it also says so (the K7 rule). Added to `spec.md`.
- Used after a late check and after a stalled extraction. When instead the 300 s for all videos of a deck run short during a check, the "too large" text stays.
- The three-video test now asserts the text and slides 2 and 3, with one check started. Mutation (the old text): that test and the stall test fail; restored byte-identical.
- Build with tests: no warnings. `swift test --package-path Packages/PresenterLibrary`: exit 0 three times, 281 tests. Forbidden-pattern search: empty.
