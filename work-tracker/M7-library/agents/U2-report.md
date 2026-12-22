# M7 U2: types, record, helpers (2026-12-22)

Branch `feat/m7-2-types`. Nothing committed.

## Changed (all under `Packages/PresenterLibrary`)
- `Package.swift`: depends on `../PresenterPlayers`; Swift 6 and `.macOS(.v14)` as before.
- `Sources/PresenterLibrary/LibraryTypes.swift`: the public value types and errors (with the badge rule, `makeItem`, `refresh`, `ImportError.reason`) and the internal contract `ProcessingJob`, `ProcessingOutcome`, `SafePlacement`, `EntryProcessing`.
- `LibraryRecord.swift`: `item.json` version 1; `decode`, `encoded`, `read(in:)`, `write(in:)` (mode 0600, fsync, rename), `entry` (record to `LibraryEntry`); `LibraryRecordError` (`damaged`, `newerVersion`, `outsideFolder`).
- `LibraryPaths.swift`: layout names, `isInside`; `LibraryTitle`.
- `LibraryLimits.swift`, `LibraryLog.swift`.
- `Blocking.swift`: `runBlocking`, `withDeadline`, `BlockingProbe`, `BlockingError`, `AbandonedWork`.
- Tests: `Fixtures.swift`, `LibraryRecordTests.swift`, `LibraryTypesTests.swift`, `LibraryPathsTests.swift`, `BlockingTests.swift`.
- The scaffold placeholder `PresenterLibraryInfo` and its test stay (the spec does not say to remove them).

## Checks
- `swift build --package-path Packages/PresenterLibrary`: `Build complete!`. A build with `--build-tests` from an empty scratch path: exit 0, 0 `warning:` lines.
- `swift test --package-path Packages/PresenterLibrary`, three times, each exit 0:
  - `Test run with 31 tests in 0 suites passed after 2.244 seconds.`
  - `Test run with 31 tests in 0 suites passed after 2.204 seconds.`
  - `Test run with 31 tests in 0 suites passed after 2.220 seconds.`
- `presenter-library-*` folders in `$TMPDIR`: 0 before and 0 after.
- `scripts/test.sh`: exit 0, `All 6 packages passed`.
- `grep -rn 'try!\|fatalError\|as!' Packages/PresenterLibrary/Sources`: empty.
- No home paths or names in the package's sources, tests or manifest (grep empty).

### Mutations (each restored byte-identical, `cmp`; suite passed again afterwards)
| Mutation | Result |
|---|---|
| (i) `isInside` no longer refuses `..` | `contentThatLeavesItsFolderIsRefused` fails, 6 cases |
| (ii) newer-version guard removed | `newerAndDamagedAreToldApart` fails, 2 expectations |
| (iii) `settle` keeps the state `waiting`, so a second settle resumes again | The test process **crashes** (not a failed expectation): `SWIFT TASK CONTINUATION MISUSE: value() tried to resume its continuation more than once`. `--filter runBlockingResumesOnCancel` crashed 3 of 3 times |
| (iv) one amber issue gives green (`amber.count > 1`) | `badge` fails 4 cases, `makeItemGivesANewItemEachTime` fails |

## Differences from the spec
The spec's types compile as written. Choices where it was silent or where I went further, for the planner to confirm:
1. **Slide numbers** are appended by `PreflightReport.result`, not stored in `text`: `(slide 3)`, `(slides 2, 5)`, after 10 numbers `and 1990 more`.
2. **Extra refusals of a record:** its `id` differs from the folder name (`outsideFolder`, in `read(in:)`); a negative count, or one above 2^53 (`damaged`, so that `attempts + 1` cannot overflow).
3. **`isInside` compares bytes**, not `Character`s, and also refuses `.`, empty parts and NUL.
4. **Title:** path separators stay (a title never becomes a path); marks U+200E, U+200F and joiners stay; isolates U+2066–2069 and U+2028/2029 are removed; ends are trimmed; a folder of images keeps its whole name, dot included.
5. **Sizes are decimal** (1 GB = 10^9).
6. `LibraryID` is coded as a bare UUID string, like `ItemID`.
7. `PPTXOutline` is declared here (a public value type). `PPTXInspector` and `Library` are not.
8. No new public initialisers: only the library makes these values.

## Not verified
- macOS 14 and 15; a release build.
- The watchdog across sleep and wake, or under load from a running show. It counts uptime.
- That `fsync` survives a power cut.
- A probe with `OwnPlayerFactory` (temporary test, removed): it splits paths by `Character`, so `..` followed by `/` plus a combining mark passes its `..` test; its second check refused the three escaping paths tried. No bypass found, only those three tried.

## Notes for later units
- **U3:** `LibraryTitle.of(url, isImageFolder:)`, `LibraryPaths.deckName` (lower-cases the extension). `runBlocking` throws `BlockingError.stalled` (map to `.sourceStalled`), `CancellationError` (to `.cancelled`) or the work's own error. It returns on cancel and stall **while the work may still be running**: check `probe.isCancelled` before creating each file, and accept that removing the staging folder can race the last piece (emptied at open anyway). Call `progressed()` after each piece.
- **U5, U8, U9:** `withDeadline` throws `BlockingError.timedOut`. Put no slide numbers into `text`. For `pptx.video` ("On slide N: ...") leave `slides` empty, or drop the prefix, otherwise the number shows twice. Detection thresholds (2 s page, 2.3 : 1, 100 MP, 8 videos, heavy video) are not in `LibraryLimits`, which holds the Limits table and the pipeline's numbers.
- **U6:** `AbandonedWork.shared.count` against `limits.abandonedThreads` is not enforced yet; it counts stalls and missed deadlines. `LibraryRecord.read` follows no links. A crash inside `write` can leave `item.json.<uuid>` in the item folder. `write` syncs the record and its folder, not the content files. `library.json` and `defaultRoot` are not written.
- **U7:** do not redeclare `PPTXOutline`.
