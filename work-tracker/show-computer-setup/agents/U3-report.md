# U3 report: `presenter-fonts install`

Status: built as specified, checks pass. Nothing committed. `install` was never run for real: nothing downloaded, nothing
written to a real font folder, nothing run as root. The one run of the built program was `scripts/fonts.sh install
--help`, which stops at argument parsing.

## Changed (under `Packages/PresenterLibrary/`)

| File | What |
|---|---|
| `Sources/ShowSetup/InstallCommand.swift` | new: options, typed errors and exit codes, the steps, licence, placing fonts |
| `Sources/ShowSetup/AptosPackage.swift` | new: constants, unpacking through `ZipReader`, the check of every face |
| `Sources/ShowSetup/Downloader.swift` | new: `Downloading` protocol, URL and size rules, `URLSession` implementation |
| `Sources/ShowSetup/Files.swift` | new: bounded read without following links, write-all |
| `Sources/ShowSetup/Interruption.swift` | new: excludes interruption and writing, removes temporary folders, signal trap |
| `Sources/ShowSetup/SetupContext.swift` | `InstallContext` (folders, downloader, confirm, user id), real values |
| `Sources/ShowSetup/PresenterFonts.swift` | dispatches `install`; new exit codes |
| `Sources/presenter-fonts/main.swift` | traps SIGINT and SIGTERM, exit 130 |
| `Sources/PresenterLibrary/{ZipReader,LibraryLimits,LibraryPaths}.swift` | `package` access; `LibraryTitle.visible` (used by `cleaned`) |
| `Tests/.../InstallCommandTests.swift` | new |
| `Tests/.../FontCatalogueTests.swift` | `TestFontFile`: `data(...)`, a PostScript name per face, `.ttc` builder |
| `Tests/.../CheckCommandTests.swift` | the case `["install"]` (expected usage error) replaced by `["uninstall"]` |

## Every place that writes or deletes, and what confines it

| Where | What | Confinement |
|---|---|---|
| `Interruption.makeFolder` | `mkdir` `presenter-fonts-<UUID>`, 0700 | inside the injected temporary folder; fails if it exists |
| `Downloader.Receiver` | creates `package.zip` | in that folder; `O_EXCL | O_NOFOLLOW`, 0600; stops above 30 MB |
| `InstallCommand.fetch` | writes the copy of `--archive` | fixed name `package.zip` in that folder |
| `AptosPackage.unpack` | `ZipReader.extract` to `font-<n>.<ext>` | our names, never the archive's; `O_EXCL | O_NOFOLLOW`; 20 MB each |
| `Interruption.removeFolder`/`interrupt` | `removeItem` | only folders this object made |
| `Installer.openFontFolder` | creates the user's font folder (0700) if absent | the injected path; opened `O_NOFOLLOW`, a linked folder is refused |
| `Installer.write` | `.presenter-fonts-<UUID>.partial`, 0644, fsync, rename | all calls relative to the open folder; `RENAME_EXCL` without `--replace`, `renameat` with it; staging unlinked on failure |

The destination name is the entry's last path component. `ZipReader` has already refused `..`, `/` and backslash; names
with control or direction characters, or over 200 bytes, are refused too.

## Commands and results

- `swift build --build-tests` into an empty scratch path: exit 0, 0 lines with `warning:`.
- `swift test --package-path Packages/PresenterLibrary`, three times: exit 0, `Test run with 352 tests in 6 suites
  passed` (314 before).
- `scripts/test.sh`: exit 0, `All 6 packages passed`.
- `scripts/fonts.sh install --help`: `error: unknown argument --help`, the usage line, exit 2.
- `grep` for `try!`, `as!`, `fatalError`, force unwraps in `Sources/ShowSetup` and `Sources/presenter-fonts`: empty.
- Signals: a scratchpad harness compiled the real `Interruption.swift` with the trap of `main.swift` around a blocked
  `readLine`. SIGINT and SIGTERM: exit 130, temporary folder gone. (Not the built program, which would mean running
  `install`.)

### Mutations (each makes `swift test` exit 1; sources byte-identical afterwards, by SHA-256)

| Mutation | Failing tests |
|---|---|
| (i) host comparison removed | `aDownloadThatEndsSomewhereElseIsRefused`, `theRealDownloadIsHeldToMicrosoftsAddressAndSize` |
| (i) check of the final address removed | `aDownloadThatEndsSomewhereElseIsRefused` |
| (ii) manufacturer check removed | `aPackageWithAFontThatIsNotMicrosoftsAptosIsRefused`, `everyFaceOfACollectionIsChecked` |
| (ii) family check removed | the same two |
| (iii) not-a-font check removed | `aPackageWithAFileThatIsNoFontIsRefused`, `everyFaceOfACollectionIsChecked` |
| (iv) consent skipped | `installDoesNothingWithoutAYes` and two more |
| (v) different file overwritten without `--replace` | `anIdenticalFileStays...` and two more |
| (vi) destination link followed | `aLinkAtTheDestinationIsNotFollowed` |
| (vi) font folder link followed | `aFontFolderThatIsALinkIsNotFollowed` |
| (vii) root refusal removed | `installRefusesToRunAsRoot` |

My first two mutation runs overlapped (the tool moved the first to the background and the second started on the same
sources). I discarded the overlapped results and reran those seven in one process; the table holds only isolated runs.
The other three ran before the overlap began.

### No network, no real font folder

- Every test builds its own `InstallContext` with `FakeDownloader`; no test names `WebDownloader`, `URLSession` or
  `SetupContext.real()` (grep). The catalogue in the tests reads only temporary folders (`readsInstalled: false`).
- `ls -laT ~/Library/Fonts` before the first test run and after all of them: identical, 0 files. No
  `presenter-fonts-*` folder was left in `$TMPDIR`.
- Test fonts: a copy of `/System/Library/Fonts/Geneva.ttf` with a name table of its own (family "Aptos",
  manufacturer "Microsoft Corp.", name id 13), written to a temporary folder at test time. The production values are
  tested directly; nothing is parameterised for the family and no font is in the repository.

## Differences from the spec, and choices it did not cover

1. The download is a protocol (`Downloading`), not a closure, and answers with the final address and status, which the
   command checks again.
2. The `install` fields are `SetupContext.install: InstallContext?`, not flat fields.
3. Two files the spec does not list: `Files.swift`, `Interruption.swift`.
4. `--archive`: the 30 MB maximum applies, the 500 KB minimum only to downloads ("same checks from step 5"). The file
   is copied into the temporary folder first, so the hashed and the unpacked bytes are the same. A link to it is followed.
5. A user font folder that is a symbolic link is refused (exit 1). Someone who links it to a synced folder cannot use
   `install`.
6. Added refusals: a `.ttc` whose header counts more faces than CoreText reads; unusable font file names (above).
7. The size and SHA-256 are printed before unpacking, so also for a refused package; the file list only for an accepted one.
8. `--replace` alone does nothing when all 12 names are already there (step 2 comes first); `--force --replace` does. The
   message names `--force`.
9. A font is skipped if any of its faces has a PostScript name that another file provides (matters for `.ttc` and
   variable fonts). "skipped" does not make the exit code 1.
10. Licence: UTF-16 and Windows-1252 are read; licence lines are printed after `  | `; a `.txt`/`.md` over 100 KB is named,
    not shown.
11. The destination is printed as `~/Library/Fonts`, a fixed text.
12. `--help` is no flag: it is an unknown argument (usage, exit 2), as for `check`.
13. `check` is now interruptible the same way (exit 130) and both commands print unbuffered.
14. The redirect rule checks scheme, host, user, password and port, not the path (as the spec's table).

## Left over and risks

- SIGKILL or a power cut can leave a hidden `.presenter-fonts-*.partial` in the font folder, or the temporary folder.
  Nothing removes an old one. SIGHUP (terminal closed) is not trapped either.
- Ctrl-C waits for the one file being unpacked or written (at most 20 MB).
- "Already there" through `/Library/Fonts` is not tested end to end: the catalogue knows that folder by its real path.
- `progress.md` is not updated by me.

## What only a first real run can show

- `WebDownloader` has never been executed: the request to `download.microsoft.com`, the redirect refusal, the size cap
  during transfer, the status handling and the offline and time-out messages are compiled and read, not run.
- The real package: whether its layout, names, family, manufacturer and face count pass the checks; whether it has a
  licence file and what the licence says; its size and SHA-256.
- Whether its full names match the 12 of step 2. If not, every run downloads again.
- Whether `check` then reports Aptos Display `[user]`, and PowerPoint and Keynote see the fonts after a restart of the
  apps; how the second copy of Aptos behaves beside PowerPoint's.
- The prompt and Ctrl-C in the real program, also under `scripts/fonts.sh` (`swift run`).

## Review fixes (2026-12-22, after `review-install.md`)

Both findings are fixed. Uncommitted, on top of `f0187b9`. `install` was not run for real.

**Retracted from the report above.** "The destination name is the entry's last path component" and "all calls relative to
the open folder" (as confinement) were wrong for a name with a combining mark after a "/": `String.split` did not split
there, so the name kept a "/" and could leave the font folder. My hostile-name tests did not try such a name.

### 1. Names split by `Character`

- `AptosPackage.unpack`: the entry's name is split and compared by UTF-8 bytes. A font file name that would stick to a
  "/" before it (begins with a combining mark, a variation selector, a zero-width joiner) is refused, exit 2. Without
  that, `Sub/<U+0301>x.ttf` would install as `<U+0301>x.ttf` in the font folder instead of being refused.
- `Installer.place` (second guard, independent): takes only a name that is not empty, does not begin with "." and holds
  no "/" or NUL byte. Otherwise `not written`, exit 1.
- A full-width slash (U+FF0F) and a division slash (U+2215) are **not** separators, to the file system either: they are
  characters of the name. Such a font is installed under that name, in the font folder (tested with a link beside it).
- A "prepend" character (U+0600) fuses with the "/" **after** it. `Sub<U+0600>/x.ttf` installs `x.ttf` in the font folder.

Foundation's `lastPathComponent`, `pathExtension` and `appendingPathComponent` split on code units and are not affected
(probed). Swift's `split`, `hasPrefix`, `hasSuffix`, `contains` on `String` are.

| Place | Works on | Did something get through? | Change | Test |
|---|---|---|---|---|
| `AptosPackage.unpack`, entry name | was `Character` | yes (the finding) | bytes; refuse a leading mark | `aNameWithAMark...`, `aFontStaysInTheFontFolder` |
| `Installer.place`, destination name | no guard | yes | byte guard | `theInstallStepTakesOnlyAPlainName` |
| `shownReason` (deck errors) | was `Character` | yes; no reason today holds a path | bytes | `aReasonThatCouldHoldAPath...` |
| `PPTXInspector`, macro part | was `Character` | yes, a macro was missed | bytes | `macrosAreFoundBehindAMark` |
| `PPTXInspector`, relationship type | was `Character` | yes, a type was missed | bytes | `theTypeOfARelationship...` |
| `PPTXInspector.relationships(of:)` | was `Character` | yes, a slide's links were missed | bytes | `aSlideWhosePartName...`, `aLinkOnAPart...` |
| `PPTXInspector.sourcePart` (split, ".rels", "/") | was `Character` | yes | bytes | `aLinkOnAPart...`, `aFolderBehind...` |
| `PPTXInspector`, target that is a folder | was `Character` | yes, a folder passed as a part | bytes | `aFolderBehind...` |
| `PPTXInspector.partNames` | bytes | no | none | `targetsWithAMark...` |
| `ZipReader.checkedName` | bytes | no | none | `unsafeNamesAreRefused` (existing) |
| `ZipReader.extract`, chosen name | bytes | no | none | `extractTakesOnlyOneComponent` |
| `SafeModeManifest.file` | was `Character` | `..` passed the first check; the containment check still held | bytes | `aManifestNameWithAParentStep...` |
| `OwnPlayerFactory.inLibrary` (not in the list asked for) | was `Character` | the same | bytes | `aPathWithAParentStep...` |
| `FontCatalogue.source(of:)` (not in the list) | was `Character` | a font's source was "other" | bytes, paths in NFC | `aFontFileWhoseNameBeginsWithAMark...` |
| `LibraryRecord.decode` | bytes | no | none | `contentThatLeavesItsFolderIsRefused` (existing) |
| `SourceInspector` | bytes and Foundation | no | none | `namesThatBeginWithAMarkAreTakenByBytes` |
| `CheckCommand` and `InstallCommand`, names printed from arguments | Foundation | no | none | three `...WithAMark` tests |
| `LibraryStore` (hidden names, its own folder names) | bytes, or `Character` then exact comparison with the rebuilt name | no | none | no new test: nothing is split on "/" or "." |
| `XMLScan:309`, `xmlns:` and `/relationships` | `Character` | not a path; it can only fail to match an address that is not the standard one | none | none |

Not changed: the containment checks `file.path.hasPrefix(folder.path + "/")` in `SafeModeManifest` and
`OwnPlayerFactory` compare by `Character`. They fail closed: a file directly inside whose name begins with a mark is
refused (reasoned from the probe). Throwaway code under `Spikes/` also splits by `Character`; not touched.

### 2. "Nothing was installed" after fonts were installed

An unpacked font that cannot be read is now `not written`; the others go on; summary printed; exit 1. An interruption
still gives 130.

### Checks

- Tests written first and run on the unchanged code: 68 issues in the library, 2 in the players. Two of my own cases
  were wrong and were replaced (`Sub/<U+0301>../x.ttf` is plainly `x.ttf`; `activeX<U+0600>` is another folder name).
- Clean builds with tests into empty scratch paths, library and players: exit 0, 0 `warning:` lines.
- Library, three times: exit 0, `Test run with 369 tests in 6 suites passed` (352 before).
- Players, once: exit 0, `Test run with 121 tests in 8 suites passed` (119 before).
- `scripts/test.sh`: exit 0, `All 6 packages passed`.
- Mutations (run at 368 tests, one process, sources byte-identical afterwards by SHA-256):
  (i) `Character` split back: `aNameWithAMarkAfterASlash...`, `aFontStaysInTheFontFolder`;
  (ii) second guard removed: `theInstallStepTakesOnlyAPlainName`;
  (iii) old message back: `anUnpackedFontThatCannotBeReadIsNotWritten...`.
- Real `~/Library/Fonts`: 0 files before and after, identical listing. Forbidden-pattern grep: empty.
