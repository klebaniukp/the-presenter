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
