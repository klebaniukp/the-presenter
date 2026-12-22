# Cloud fonts of Office in the font catalogue (2026-12-22)

Branch `feat/m7-cloud-fonts` from `origin/main`. Not committed.

## What changed

- `FontCatalogue.swift`: `shared` also gets the user's Library (`FileManager.default.urls(for: .libraryDirectory,
  in: .userDomainMask)`). `cloudFontFolders(in:)` lists `Group Containers/UBF8T346G9.Office/FontCache/<digits>/CloudFonts/*`,
  `cloudFontFiles(in:)` the regular files in them. Names come from the font files (CoreText), never from folder names.
  No link is followed below the Library (`lstat`). Bounds from `LibraryLimits`: at most `folderFiles` (5,000) entries
  of each folder and files in total; a file over `imageBytes` (1 GB) is skipped.
- `FontCatalogueTests.swift`: six test functions, each on a temporary tree.
- The default is kept out of unit tests because `library` is nil unless given: only `shared` passes the real one, it
  reads only at the first `has`, and every test passes its own catalogue (`PPTXCheckTests.checker`). The
  default-folder functions are tested with an injected Library root.

## Issue text

Unchanged: "These fonts are missing and text may shift: <names>." It does not claim that PowerPoint lacks the font.
No hint added.

## Checks

- `swift build --build-tests` from an empty scratch path: exit 0, 0 `warning:` lines.
- `swift test --package-path Packages/PresenterLibrary`, final code, three runs, load 24 to 32: each exit 0,
  `Test run with 261 tests in 4 suites passed` (255 before).
- Mutations, each failing tests, file restored byte-identical: (i) folder name trusted: 1 issue; (ii) links followed
  (`fstatat` without no-follow): 7 issues; (iii) only `4`: 2 issues.
- Forbidden-pattern grep over `Sources`: no match.
- `git status --short`: the two files above, plus this report.

### Earlier failing runs

- With the first version of my tests (about ten new catalogues, each reading every macOS font synchronously) the full
  suite failed in every run but two, mostly timed tests in `BlockingTests` and `LibraryTests`. Unchanged `origin/main`
  passed three of three (255) at load 22 to 30. The link and limit tests now check the file list only, which reads no
  fonts; after that three of three passed. Those timed tests stay sensitive to anything that occupies the test threads.
- `PPTXCheckTests.fontsThatPowerPointBringsAreThere` failed once in those runs (load about 90). Cause not found: the
  log was overwritten. It passed 30 of 30 runs together with the catalogue tests, and in the final three runs.

## Read-only check on this Mac (throwaway script, removed)

58 `.thmx` files in the installed PowerPoint; my extraction gave 37 names without placeholders (U9 counted 35; the
difference was not looked into).

- Before (DFonts only), 11 missing: Aptos Display, Arial Nova Light, Felix Titling, JasmineUPC, Neue Haas Grotesk
  Text Pro, Oswald SemiBold, Raleway, Trade Gothic Next Light, Univers Condensed, Univers Condensed Light, Walbaum
  Display.
- After (real default), **0 missing**.
- Family folders in the cache: Aptos Display, Arial Nova, Avenir Next LT Pro, Barlow, Felix Titling, Fira Sans,
  JasmineUPC, Lato, Merriweather, Neue Haas Grotesk Text Pro, Nunito, Open Sans, Oswald, Raleway, Segoe UI, Trade
  Gothic Next, Univers, Walbaum Display.

## Not verified, and open points

- **Permission prompt.** The spec says never to read Office's group container, since that may ask for permission.
  The owner's decision overrides it, but whether the signed app gets a macOS "access data from other apps" prompt on
  14, 15 or 26 is **not tested** (nothing launched; a read from a terminal proves nothing about the app). If a prompt
  holds the listing, the deck check would end as `check.timeout` after the 30 s stall time (reasoned). Test it with
  the app before relying on this.
- The spec paragraph "Font present" still says the container is never read: it needs updating (not edited here).
- A font in the cache counts as present although PowerPoint may name or load it differently; whether PowerPoint
  renders these fonts offline was not tested. The cache is per user: another Mac or account has its own.
- The catalogue reads once per run, so a font PowerPoint downloads afterwards is seen at the next start.
