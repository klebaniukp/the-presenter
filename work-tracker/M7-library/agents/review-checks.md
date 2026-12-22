# M7 review: are the checks and the generated assets correct?

Reviewer in a fresh context, 2026-12-22, `main` at f2330c4. Probes ran in a copy of `Packages/`, now removed (Apple M4 Max, macOS 26.7, debug build, PowerPoint 16.114.1 installed but not launched). `lib` = `Packages/PresenterLibrary/Sources/PresenterLibrary`.

**Verdict: Ready after fixes.** Blocking 0, Should fix 3, Minor 5.

## Should fix

### 1. A video whose sound cannot be decoded is green
`lib/VideoCheck.swift:78-79` and `:96`. All the check asks of a sound track is when it starts:

    if track.mediaType == .audio {
        if let start { soundStart = min(start, soundStart ?? start) }
    ...
    guard isPlayable, let pictureStart, duration.isNumeric, duration > .zero else { return [.videoUnplayable] }

- **Input:** H.264 picture with WMA sound in a `.mov`, or with TrueHD sound in an `.mp4` (made with ffmpeg).
- **Happens:** `checkVideo` returns no issue, so the badge is green. **Should:** say that the sound will not be heard.
- **Proof (verified):** for both files `checkVideo` gave `[]`, `VideoPlayer.preload()` succeeded, and AVFoundation said `isPlayable=false, isDecodable=false` for the sound track. That it then plays silently is reasoned from those answers; I did not listen. The same check runs on videos inside a PPTX.
- **How often:** not known. AC-3, FLAC, Opus, ADPCM and mu-law sound were decodable, so common files are fine.
- **Smallest fix:** load `.isDecodable` for each enabled sound track; if it is false, add a new amber row such as "The sound of this video cannot be played on this Mac."
- **What the fix leaves:** with DTS or MP2 sound in an `.mp4`, AVFoundation listed no sound track at all (also green, verified). Record that under "Not detected".

### 2. Fonts that PowerPoint brings are reported missing when the deck uses their Japanese, Chinese or Korean name
`lib/FontCatalogue.swift:51-53`:

    for attribute in [kCTFontFamilyNameAttribute, kCTFontDisplayNameAttribute] {
        guard let name = CTFontDescriptorCopyAttribute(descriptor, attribute) as? String else { continue }
        names.insert(key(name))

- **Input:** a slide master with `<a:latin typeface="Calibri"/><a:ea typeface="ＭＳ Ｐゴシック"/>`, no Japanese text.
- **Happens:** amber, "These fonts are missing and text may shift: ＭＳ Ｐゴシック." **Should:** no issue; the font is in PowerPoint's folder.
- **Proof (verified):** the deck above gave that badge. `MS PGothic` is found, `ＭＳ Ｐゴシック` is not, and the name table of PowerPoint's own `msgothic.ttc` holds both names for that one font. Also not found while the English name is: 宋体 (SimSun), 等线 (DengXian), 微软雅黑, 맑은 고딕, 游ゴシック, メイリオ, 新細明體, 굴림.
- **Already known:** U9's report and `progress.md` note the gap. The spec does not record it as accepted, and the spec's Risk 2 is that false alarms make the badge worthless.
- **How often:** from memory, not checked against real decks: many Western decks saved by older PowerPoint versions carry `ＭＳ Ｐゴシック` in the master.
- **Smallest fix:** also add the family and full names (ids 1, 4 and 16) in every language from each font's `name` table (`CTFontCopyTable`). Not tried. Test with a font whose table has two languages.

### 3. A deck with an `.mkv`, `.webm` or `.3gp` video is called "too large"
`lib/PPTXCheck.swift:207-210`, with the allowed list at `:17`:

    guard let fileExtension = Self.videoExtensions.first(where: { $0 == Self.fileExtension(part) }),
          let entry = deck.reader.entry(named: part) else {
        add(Self.partlyChecked)

- **Input:** a two-slide deck of under 1 MB with `ppt/media/m.mkv`.
- **Happens:** amber, "The deck is too large to be checked fully. Test it before the show.", without a slide number. **Should:** name the slide and the real reason.
- **Proof (verified):** that text for `.mkv`, `.webm` and `.3gp`. The same `.3gp` file imported on its own is green and plays.
- **Why it matters:** the text is false and hides the cause. The importer refuses the same `.mkv` and `.webm` with "Convert the video to H.264 (MP4)." (`SourceInspector.kind`).
- **Already known:** unit U9 step 5 of the spec asks for this id. The catalogue row lists only size, time and number, so the spec disagrees with itself.
- **Smallest fix:** `mkv`, `webm`, `flv` give `pptx.video-format` with their slides; `3gp` joins `videoExtensions`; any other extension gets its own amber text ("A video on this slide could not be checked"). Whether PowerPoint for Mac plays any `.mkv` or `.webm` is not verified; if it may, use the amber text for them too.

## Minor

### 4. A cut MPEG video (`.mpg`, `.mpeg`) is green
`lib/BoxWalker.swift:110`: `if offset == 0, !firstBoxTypes.contains(type) { return .unknown }`, and `.unknown` adds no issue.
- **Input:** a 10 s MPEG-2 `.mpg` cut to half its bytes. **Happens:** green, length 4.8 s, on its own and inside a PPTX. **Should:** at least be listed as not detected. Verified; the player preloads it.
- The spec accepts this for "a cut MPEG-TS video" only. Cut AVI files came out red.
- **Smallest fix:** add `.mpg` to "Not detected".

### 5. A sound or picture part that is missing from the deck gives green
`lib/PPTXInspector.swift:359-360`: `case .part, .absent: break`. Only videos have a check for this (`brokenVideoSlides`).
- **Input:** a slide with a sound whose `../media/gone.m4a` is not in the archive; the same with an image `gone.png`. **Happens:** green, no issue. **Should:** `pptx.media-linked`, red for the sound, amber for the picture. Verified, both.
- U7's report says so (difference 11); C14 fixed only the video case. How PowerPoint reacts is not verified.
- **Smallest fix:** for `.absent` with a sound or image type, add the slide to the same issue. Dead targets in healthy decks are possible, so try it on real decks first.

### 6. Media that are in the deck and also linked are reported as "not in the file"
`lib/PPTXInspector.swift:351-352`: `case .external: kinds.insert(Self.kind(of: relationship.type))`. It looks at the relationship, not at the picture that uses it.
- **Input A:** a slide with an internal and an external image relationship, as a picture with both `r:embed` and `r:link` has. **Happens:** amber, "Some media are not in the file and will not play."
- **Input B:** a video whose `p14:media` part is embedded and plays, while its `videoFile` relationship is external. **Happens:** red with the same text, although the outline finds the part and the video check passes.
- Both badges verified. That real decks contain A ("Insert and Link") or B is from memory; two web searches did not confirm B.
- **Smallest fix:** in `readSlide`, note the external ids whose shape also has an embedded part, and leave them out of the media kinds.

### 7. A broken video on a hidden slide makes the whole deck red
`lib/PPTXCheck.swift:185-190` collects videos from all slides without looking at `slide.isHidden`.
- **Input:** a deck whose hidden slide 2 has a cut MP4. **Happens:** red, "On slide 2: The video is incomplete and will stop early.", next to the note "1 hidden slide is skipped." Verified. **Should:** not be red ("will probably not play") for a slide that is not shown.
- **Smallest fix:** if every slide using the part is hidden, lower its severity to amber.

### 8. Two tests assert less than their names say
- `AssetWriterTests.theLimitOfAnEntryEndsTheCopyAndKeepsWhatIsWhole` only compares `thumbnailCount` with the number of files, so 0 and 0 pass. **Verified by mutation:** with all thumbnails dropped when the safe copy fails, it still passes. The real code keeps 3. Fix: `#expect(outcome.thumbnailCount == 3)`.
- `ImageCheckTests.onlyTheFirstOfSeveralPicturesIsShown` only checks the issue id, and its two pictures are identical (same random seed), so it could not see which one is shown. Reasoned from the code. Fix: rename it, or draw two colours through the player.
- I found no third.

## Known and in work, not counted
`Aptos Display`, the heading font of PowerPoint's default theme, is reported missing, so a default deck is amber (verified again). `progress.md` and issue 57 cover it.

## Probed and found sound
- **Memory:** a 300-page PDF, a different photo-sized picture on each page, drawn at 3840: 117 to 134 MB from page 50 to 300, no growth, 23 s. 500 pages not run.
- **Video stills:** a turned clip gives 360 x 640, non-square pixels give 853 x 360, as the player shows them.
- **Picture unplayable, sound playable** (VP9, `hev1`, CineForm, DNxHR, Animation, PNG): all red, and the player refuses them too.
- **4K H.264** in 4:2:0, 4:2:2 10-bit and 4:4:4: `video.heavy` is silent, and this Mac opens a hardware decoder for each.
- **JPEGs with a gain map or a second picture (MPF):** not called animated.
- **Font names** are the same list with macOS in English, Polish and Japanese.
- **Thin grey lines on white pages:** not `pdf.blank`.

## Read and found sound
- Slide order, hidden-slide numbers and `slideCount`; group offsets, scales and flips; `AlternateContent`.
- The badge rule and every catalogue text and severity.
- Manifests: names, version and order are what the safe-mode player accepts.
- `PagedPlayer.imageFiles` is shared, so issues and slides cannot drift apart. The importer has its own copy of the filter and order, harmless because stored files are renumbered.
- Partial folders on cancel, timeout and full disk. `setPDFNotes` empties the assets before the new run.
- Work is linear in pages, slides and fonts.

## Not checked
- Real speaker decks, real PowerPoint behaviour, protected videos, macOS 14 and 15.
- Videos turned inside a stretched group (only flagged as rotated), cropped videos, videos in placeholders: the spec leaves these to S6.
- The full test suite was not run; only my probes and one existing test. Hostile files and the library actor belong to the other reviewers.
