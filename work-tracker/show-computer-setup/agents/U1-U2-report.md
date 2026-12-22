# U1 and U2 report

## U1. Catalogue says where

Changed: `FontCatalogue.swift` (`FontSource`, `sources(of:)`, `source(of:)`, `userFolder`, new `init` parameters, `package` access), `FontCatalogueTests.swift` (three tests, one with two cases).

- `userFonts` only classifies. It is not read as an extra folder, so `has` answers as before with the app's catalogue. Tests pass the temporary user folder in `folders` as well.
- A given folder counts as PowerPoint's unless it lies under the user's, `/Library/Fonts` or `/System`.
- A new source (Office's cache) is one case, one pair in `places` and its folder in what is read.
- A given folder that is itself a symbolic link brings nothing, as before this change.

Checks: build with tests, no warnings; `swift test --package-path Packages/PresenterLibrary` exit 0 three times, 299 tests (HEAD has 296 `@Test` declarations, not the 297 in the brief); mutation (i) (user folder reported as system) failed 6 issues, restored byte-identical.

## U2. `check`

Changed:
- `Package.swift`: library `ShowSetup`, executable `presenter-fonts`; the test target depends on `ShowSetup`.
- `Sources/ShowSetup/{PresenterFonts,SetupContext,CheckCommand}.swift`, `Sources/presenter-fonts/main.swift`.
- `package` access in `ZipReader`, `LibraryLimits`, `PPTXInspector`, `PPTXCheck` (`placeholderFonts`), `LibraryPaths.swift` (`LibraryTitle`).
- `Tests/.../CheckCommandTests.swift`, `scripts/show-fonts.txt`, `scripts/fonts.sh`.

Checks:
- Build with tests: no warnings from our files (one unused-result warning in the new test was fixed).
- `swift test --package-path Packages/PresenterLibrary`: exit 0 three times, `Test run with 314 tests in 6 suites passed`.
- `scripts/test.sh`: exit 0, `All 6 packages passed`.
- Mutations, each restored byte-identical: (ii) exit 0 with a missing font: 6 issues; (iii) comments read as names: 2 issues.
- Greps for `try!`, `as!`, `fatalError`, force unwraps, network and process calls, home paths in new files: empty.
- `scripts/fonts.sh check` from the root: exit 1, output identical to the built binary's. From another directory with a relative `--deck` path: the path resolved (a junk file gave `error: cannot read deck junk.pptx: damaged`, exit 2).

Real run on the development Mac, default list, exit 1:

```
present  Aptos  [powerpoint]  (PowerPoint only: Keynote and Presenter's own players do not see it)
MISSING  Aptos Display
present  Aptos Narrow  [powerpoint]  (PowerPoint only: Keynote and Presenter's own players do not see it)
present  Arial  [system, powerpoint]
present  Calibri  [powerpoint]  (PowerPoint only: Keynote and Presenter's own players do not see it)
present  Calibri Light  [powerpoint]  (PowerPoint only: Keynote and Presenter's own players do not see it)
present  Cambria  [powerpoint]  (PowerPoint only: Keynote and Presenter's own players do not see it)
present  Century Gothic  [powerpoint]  (PowerPoint only: Keynote and Presenter's own players do not see it)
present  Consolas  [powerpoint]  (PowerPoint only: Keynote and Presenter's own players do not see it)
present  Courier New  [system]
present  Georgia  [system]
present  Tahoma  [system, powerpoint]
present  Times New Roman  [system, powerpoint]
present  Trebuchet MS  [system, powerpoint]
present  Verdana  [system, powerpoint]
present  Wingdings  [system, powerpoint]
1 of 16 missing
```

## Differences from the spec, and choices it did not cover

1. `SetupContext` has only what `check` uses: `executableDirectory` (not in the spec's sketch), `makeCatalogue`, `limits`, `print`, a `package` init and `real()`. U3 adds the download, confirm, user id and folder fields.
2. `install` is not there yet: it prints the usage and exits 2.
3. An embedded font counts as present only for the deck that holds it. If the list, `--font` or another deck without it asks for the same name, it is `MISSING`.
4. `#` starts a comment anywhere in a line. A list above the limits, not UTF-8 or with control characters in a name is refused (exit 2). A file above 1 MB is refused.
5. `--no-list` wins over `--list`, so that it works through the wrapper. A value that starts with `--` counts as missing.
6. An unreadable deck prints its error line first; the report on everything else follows; exit 2.
7. `--no-list` with nothing else prints `0 of 0 missing` and exits 0.
8. No test runs the built binary: the spec's test list does not ask for one, and the binary takes no temporary font folders. The real run covers `main.swift`.
9. "Unless asked": the spec defines no way to ask for full paths, so `check` never prints a folder. A stray path argument is named by its last part.

## Not verified

- macOS 14 and 15; a kit copy of the binary with the list beside it (U4). The beside-the-program path is tested only through the injected context.
- A real PowerPoint deck with `--deck` (test decks only).
- A deck on a disk that hangs inside one read: the time limit is checked between pieces and there is no stall watchdog, as the spec gives it.
