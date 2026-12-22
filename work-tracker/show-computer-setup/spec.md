# Spec: show-computer setup (issue 57)

Status: proposed (2026-12-22). Planner output; no code changed.

## Goal and non-goals

Goal: on a new show computer, one command installs Microsoft's Aptos package (fetched from Microsoft on that machine) for the current user, and one command says which show fonts are present, and where, before a show.

Out of scope:
- The "font warm-up" deck opened in PowerPoint (needs a session at the Mac, issue 13).
- Reading Office's cloud-font cache (draft PR 64, waits for a permission-prompt test). The design leaves one place to add it.
- Installing fonts found inside decks (issue 59).
- Signing, notarizing and copying the app itself to another Mac.
- Nothing from Microsoft is committed (the repository is public, verified with `gh repo view`) or bundled.

## Facts the design depends on

| # | Fact | Label |
|---|---|---|
| F1 | Download page https://www.microsoft.com/en-us/download/details.aspx?id=106087: version "4.40", 6/4/2024, "2.8 MB", "Microsoft Aptos fonts for local installation for use in applications that do not have access to the Office Font Service.", "Extract the fonts from the .zip file and install them.", "Locally installed versions of these fonts will be used by applications instead of versions provided by the Office Font Service." No licence text, no checksum. Windows 10/11, "Apple Mac OS X". | verified 2026-12-22 (WebFetch; the last sentence came back in two quoted halves) |
| F2 | Direct link on that page: `https://download.microsoft.com/download/8/6/0/860a94fa-7feb-44ef-ac79-c072d9113d69/Microsoft%20Aptos%20Fonts.zip`. HEAD: 200, no redirect, `Content-Length: 2979784`, `application/octet-stream`, `Last-Modified: 14 Feb 2025`. | verified 2026-12-22 (`curl -I`) |
| F3 | The link is stable over time. | not verified; Microsoft states nothing |
| F4 | The page refuses some scripted fetches: `curl` of the HTML got 403 "experiencing high demand". So the tool must not scrape the page for the link. | verified 2026-12-22 |
| F5 | https://learn.microsoft.com/en-us/typography/font-list/aptos lists files including `Aptos-Display.ttf` (+Bold, Italic, Bold-Italic), Narrow, Mono, Serif; vendor "Microsoft Corp."; links to the package above. | verified 2026-12-22 |
| F6 | What is inside the 4.40 archive (files, licence file, name tables). | **not verified** (not downloaded) |
| F7 | PowerPoint 16.114.1 has Aptos and Aptos Narrow in `DFonts`, **not Aptos Display**. Its `Aptos.ttf` has manufacturer "Microsoft" and licence string (name id 13) "Microsoft supplied font. You may use this font to create, display, and print content as permitted by the license terms or terms of use, of the Microsoft product, service, or content in which this font was included. [...] Any other use is prohibited." | verified 2026-12-22 (listing + CoreText) |
| F8 | No redistribution: "you may not redistribute the Windows fonts. You may not copy them to other computers or servers" (https://learn.microsoft.com/en-us/typography/fonts/font-faq; it is about fonts supplied with Windows; for others "review the license agreements that accompany those applications"). | verified 2026-12-22 |
| F9 | Restart: "First, restart your computer, and then test the font again. Some installations aren't complete until the computer is restarted. This also makes sure that all applications are restarted after the installation." (https://learn.microsoft.com/en-us/office/troubleshoot/third-party-add-ins/third-party-installed-font-fails-appearing; now filed under "previous versions", about Word for Mac). | verified 2026-12-22 as a quote; behaviour of PowerPoint 16.114 not verified |
| F10 | A file copied into `~/Library/Fonts` becomes visible to already running apps without Font Book. | **not verified** |
| F11 | The Presenter reads fonts once per run (`FontCatalogue.shared`), so it must be restarted after installing. | verified (code) |

## Current behaviour

- `Packages/PresenterLibrary/Sources/PresenterLibrary/FontCatalogue.swift`: internal; `has(name)` over CoreText's available fonts, `/System/Library/Fonts` and PowerPoint's `DFonts`. Keeps names only, not where they came from.
- `PPTXInspector.facts(in: ZipReader)` gives `fonts` and `embeddedFonts`. `PPTXCheck.placeholderFonts` (private) lists names that are no fonts.
- `ZipReader`: rejects unsafe names, links, encryption, duplicates, bombs; `extract(_:to:in:limit:)` writes to a name the caller chooses, `O_EXCL | O_NOFOLLOW`. Reuse it; write no second unzip.
- `LibraryPaths.cleaned(_:limit:)` strips control and bidi characters.

## Design

### Where and in what language

Swift, in the `PresenterLibrary` package: new library target `ShowSetup` (all logic, injectable) and executable target `presenter-fonts` (only builds the real context). Not a shell script: it would need its own unzip protection and cannot read font name tables without extra tools; Swift reuses `ZipReader` and `FontCatalogue` and runs under `swift test`.

Catch: a new show computer has no Swift toolchain. So `scripts/make-show-kit.sh` builds a release binary on the development Mac into `build/show-kit/` (git-ignored by `build/`): `presenter-fonts`, `show-fonts.txt`, `SHOW-COMPUTER.md`. The folder is copied to the show computer with the app. It holds nothing from Microsoft. Developers use `scripts/fonts.sh <args>`, a wrapper around `swift run`.

The few internal symbols `ShowSetup` needs become `package` (not `public`): `FontCatalogue`, `FontSource`, `ZipReader` (init, `entries`, `Entry.name/size`, `extract`), `LibraryLimits`, `PPTXInspector.facts`, `PPTXFacts.fonts/embeddedFonts`, `LibraryPaths.cleaned`, the placeholder-name set.

### Contracts

```swift
// PresenterLibrary
package enum FontSource: Int, CaseIterable, Sendable { case system, computer, user, powerPoint, other } // PR 64 adds officeCache
// FontCatalogue
package init(folders: [URL], userFonts: URL = <~/Library/Fonts>, readsInstalled: Bool = true)
package func sources(of name: String) -> Set<FontSource>   // empty: missing
func has(_ name: String) -> Bool                           // = !sources(of:).isEmpty, behaviour unchanged
```
The source comes from each descriptor's `kCTFontURLAttribute` path (symlinks resolved on both sides): under `userFonts` → user; `/Library/Fonts` → computer; `/System/` → system; PowerPoint's folder → powerPoint; anything else or no URL → other. A name keeps the union. `readsInstalled: false` skips CoreText's collection and the system folder, so tests are fast and independent of the machine (the existing tests note that a full read starves timed tests).

```swift
// ShowSetup
public struct SetupContext: Sendable {
    var userFontsDirectory: URL          // real: <home>/Library/Fonts via FileManager, never $HOME
    var computerFontsDirectory: URL      // read only
    var temporaryDirectory: URL
    var makeCatalogue: @Sendable () -> FontCatalogue
    var download: @Sendable (_ url: URL, _ to: URL) async throws -> Void
    var confirm: @Sendable () -> String? // one line from the terminal; nil when stdin is no TTY
    var userID: @Sendable () -> (real: uid_t, effective: uid_t)
    var print: @Sendable (String) -> Void
}
public func runPresenterFonts(_ arguments: [String], _ context: SetupContext) async -> Int32
```
Argument parsing by hand; no new dependency.

### `presenter-fonts check`

`presenter-fonts check [--list FILE] [--no-list] [--font NAME]... [--deck FILE.pptx]...`

- Names = default list, plus every `--font`, plus the fonts of every `--deck`; de-duplicated by `FontCatalogue.key`. Placeholder names are dropped.
- Default list: `--list FILE` (last one wins), else `show-fonts.txt` beside the executable; if neither and no `--no-list`, exit 2. One name per line, `#` comments, blank lines ignored; at most 1,000 names of 200 bytes.
- The source file is `scripts/show-fonts.txt` (the owner edits it there, or in the kit).
- Output, one line per name, sorted: `present  Calibri  [powerpoint]`, `present  Arial  [system, powerpoint]`, `embedded Foo  [in deck.pptx]`, `MISSING  Aptos Display`; then `N of M missing`. A name found only in `powerpoint` gets `(PowerPoint only: Keynote and Presenter's own players do not see it)`.
- Every printed name from a deck goes through `LibraryPaths.cleaned`.
- An embedded font counts as present (as in `PPTXCheck`).
- Exit: 0 all present; 1 at least one missing; 2 usage error, unreadable list or deck. An unreadable deck is exit 2 even if nothing else is missing.
- Deck reading: `ZipReader` + `facts(in:)` with a `tick` that throws after `pptxSeconds`.

Default `scripts/show-fonts.txt`: Aptos, Aptos Display, Aptos Narrow (Office's default theme family since it replaced Calibri, F5), Calibri, Calibri Light, Cambria (the older default theme), Arial, Times New Roman, Courier New, Verdana, Georgia, Trebuchet MS, Tahoma, Consolas, Century Gothic, Wingdings (common in decks; the choice is a judgement, not data). Verified 2026-12-22 on the development Mac: all are found in the system or PowerPoint except Aptos Display. Segoe UI is left out on purpose: neither macOS nor PowerPoint for Mac has it, so it would fail every run.

### `presenter-fonts install`

`presenter-fonts install [--accept-license] [--replace] [--archive FILE] [--force]`

1. If real or effective uid is 0: refuse (exit 2). Before anything else.
2. "Already there": if these full names all come from `user` or `computer` (PowerPoint's private copy does not count): `Aptos`, `Aptos Display`, `Aptos Narrow`, each plain, `Bold`, `Italic`, `Bold Italic` → print so, exit 0, no network. `--force` skips this. (Names per F5; reasoned until F6 is checked.)
3. Make a temporary folder (mode 0700); `defer` removes it. SIGINT/SIGTERM remove it and any staging file, exit 130 (must also work while waiting at the prompt).
4. Get the archive: `--archive FILE` (a file downloaded from Microsoft **on this machine**; same checks from step 5) or download from the constant URL of F2.
   - `URLSession` with an ephemeral configuration; request timeout 30 s, whole transfer 300 s.
   - Only `https` and host exactly `download.microsoft.com`, for the request and every redirect (delegate refuses others); status 200.
   - Stop above 30 MB; refuse below 500 KB.
   - Failure: say what failed, name the download page and `--archive`, say "offline: connect and run again" for no-network errors. Exit 2.
5. Open with `ZipReader` using limits `zipEntries = 200`, `unpackedBytes = 100 MB`.
6. Sort entries: folders and any path with a component starting `.` or equal to `__MACOSX` are ignored (macOS resource forks end in `.ttf` too). `.ttf/.otf/.ttc` (any case) are fonts. Everything else is never installed and is listed as "ignored". Two fonts with one basename (case-insensitive) → refuse.
7. Extract each font (at most 20 MB) to the temporary folder under its basename. Check **every face** of every file: CoreText reads it; family name is `Aptos` or starts with `Aptos `; manufacturer (name id 8) starts with `Microsoft`. Any failure, or no fonts → install nothing, exit 2. Print the archive's SHA-256, size and file list.
8. Licence: print every `.txt`/`.md` entry whose name contains `license`, `licence`, `eula` or `terms` (cleaned of control characters, newlines kept, at most 100 KB); for other such documents print the name and say it must be read from the archive. Then print the distinct name-id-13 strings of the fonts. Ask `Install these fonts for this user? Type yes:`. Only `yes` proceeds; `--accept-license` skips the question. Declined or no TTY → exit 3, nothing installed.
9. Install each into `userFontsDirectory` (create if absent):
   - same file name with identical bytes → `already installed`;
   - same file name, different content (or a link, or not a regular file) → `kept, differs` unless `--replace`;
   - no such name, but another font file in the user or computer folder has the same PostScript name → `skipped, already provided by X` (avoids Font Book duplicates);
   - otherwise copy to a hidden staging file in the same folder, then `renamex_np(..., RENAME_EXCL)`; with `--replace`, plain `rename` (replaces a link itself, never follows it). A directory at the target is `kept`.
10. Print one line per file and the destination; then "Quit and reopen PowerPoint, Keynote and The Presenter, or restart the Mac; then run `presenter-fonts check`."

Exit: 0 all installed or already there; 1 at least one `kept, differs`, or a write failed (report what was installed; running again completes it); 2 refused or could not fetch/verify; 3 licence not accepted; 130 interrupted.

### What verification proves

No checksum is published (F1), so origin rests on HTTPS to Microsoft's host. Size bounds, safe unpacking and name-table checks catch a wrong or changed package; **a name table can be forged and proves no authenticity**. With `--archive` the origin is whatever the person did. No hash is pinned: we have not seen the file, and an update would break setup. The printed SHA-256 can be recorded after the first real run.

## Edge cases and failure modes

| Case | Behaviour |
|---|---|
| Run twice | Step 2 exits 0 without network |
| Partly installed (interrupted, disk full) | Step 2 fails, identical files are `already installed`, the rest added |
| Offline, fonts present / absent | exit 0 / clear message, exit 2 |
| Link gone or HTML error page | status, size or ZIP check fails; message names page and `--archive` |
| Redirect to another host or http | refused |
| Zip-slip, links, bombs, encrypted | `ZipReader` throws; exit 2 |
| Package gains a non-Aptos font | whole install refused; needs a code change |
| Package loses a face of step 2 | every run downloads again; harmless online; shorten the list after the first real run |
| Two installs at once | `RENAME_EXCL` keeps one; the other reports `kept` or `already installed` |
| Deck font name with escape codes | cleaned before printing |
| PowerPoint not installed | its folder brings nothing; fonts show as missing |

## Risks

1. **Unseen package** (F6): a file name, name table or layout may differ and the tool refuses. Mitigation: clear message with the reason; first real run is on the checklist.
2. **Changed download link**: one constant; `--archive` covers it without a release.
3. **Two copies of Aptos**: PowerPoint has Aptos 2.01 inside; the package may hold another version. Which one PowerPoint uses, and whether text reflows, is not verified.
4. **Font visibility** (F9, F10): restart before the show; checklist verifies it.
5. **One user only**: fonts go to `~/Library/Fonts`; a second account needs its own run.
6. **Licence**: the page states no grant beyond local installation; each machine downloads its own copy; consent is asked. Research, not legal advice.
7. **Kit binary**: not notarized. Copied by USB it is expected to run (Apple Silicon linker signature); sent by AirDrop or web it gets quarantine and Gatekeeper blocks it. Not verified.
8. **PR 64 overlap**: it also changes `FontCatalogue.read`. Whoever lands second rebases: add `FontSource.officeCache` and feed its files into the same per-source read; `check` needs only a label.

## Units of work

One small PR each, in order (no parallel units). Paths are under `Packages/PresenterLibrary/` unless they start with `scripts/`, `docs/`.

**U1. Catalogue says where.** Sonnet medium.
Files: `Sources/PresenterLibrary/FontCatalogue.swift`, `Tests/.../FontCatalogueTests.swift`.
Do: `FontSource`, `sources(of:)`, the new `init` parameters, `package` on the catalogue.
Tests: temp folders as `userFonts`, PowerPoint stand-in and both; union of sources; a symlinked temp path still classifies; `readsInstalled: false` finds no Helvetica; existing tests unchanged.
Accept: `swift test --package-path Packages/PresenterLibrary` passes without new warnings.

**U2. `check`.** Sonnet medium. After U1.
Files: `Package.swift`, `Sources/ShowSetup/{PresenterFonts,SetupContext,CheckCommand}.swift`, `Sources/presenter-fonts/main.swift`, `Tests/.../CheckCommandTests.swift` (add `ShowSetup` to the test target), `scripts/show-fonts.txt`, `scripts/fonts.sh` (`swift run --package-path Packages/PresenterLibrary presenter-fonts "$1" --list scripts/show-fonts.txt "${@:2}"` for `check`; pass-through for `install`; absolute paths from the repo root without changing the caller's relative arguments), plus `package` edits in `ZipReader`, `LibraryLimits`, `PPTXInspector`, `PPTXCheck`, `LibraryPaths`.
Tests (injected catalogue, `readsInstalled: false`, `TestFontFile`, `TestPPTX`): all present → 0; one missing → 1 and its line; `--font`; deck fonts including embedded and placeholder; hostile name printed clean; list comments; missing list, bad deck, unknown flag → 2; PowerPoint-only note.
Accept: `swift test ...` passes; `scripts/fonts.sh check` runs on the development Mac and prints one line per name (read only; expected: Aptos Display MISSING, exit 1).

**U3. `install`.** Sonnet high; review by Opus (downloads and writes into the user's folder).
Files: `Sources/ShowSetup/{InstallCommand,AptosPackage,Downloader}.swift`, `Sources/ShowSetup/PresenterFonts.swift`, `Sources/presenter-fonts/main.swift` (real context, signals), `Tests/.../InstallCommandTests.swift`, `TestZip.swift`/`FontCatalogueTests.swift` only to extend fixtures (name ids 8 and 13 via `others`; a distinct PostScript name per test face, today it derives from the style alone).
Do: design steps 1–10. The redirect rule and size cap are pure functions, tested directly. Tests inject `download` as a local copy and temp folders for user, computer and temporary; the minimum size is a parameter.
Tests: happy path with licence shown and `yes`; `no`, nil → 3 and empty destination; `--accept-license`; root → 2 with `download` never called; second run does not call `download`; identical / different / `--replace` / symlink at target (link target untouched); same PostScript under another name; wrong family, wrong manufacturer, non-font bytes, `../` entry, link entry, duplicate basename, `__MACOSX/._x.ttf` ignored, other files never installed, too large and too small; download throws offline; temporary folder empty after every one of these; URL rule table (http, other host, `download.microsoft.com.evil.test`, userinfo, port).
Accept: `swift test ...` passes with no network and nothing written outside temp folders; `grep -rn 'Library/Fonts' Tests` shows no real home path. Never run `install` for real on the development Mac without the owner's word.

**U4. Kit and page.** Sonnet low. After U3.
Files: `scripts/make-show-kit.sh` (`swift build -c release --product presenter-fonts`, copy binary, list and page to `build/show-kit/`; style of `scripts/check-app.sh`), `docs/SHOW_COMPUTER.md`, `README.md` (one line).
Page: requirements (macOS 14+, Apple Silicon, PowerPoint signed in, Keynote); make and copy the kit; `./presenter-fonts install`; restart; `./presenter-fonts check --deck ...`; before each show; what it cannot do (cloud fonts other than the package, warm-up deck, deck fonts); never copy font files or Office's cache between Macs; the checklist below. State each unverified point as such.
Accept: `scripts/make-show-kit.sh` exits 0; `build/show-kit/presenter-fonts check` finds its list; `find build/show-kit -name '*.tt*' -o -name '*.otf'` is empty.

## Test plan and what stays untested

Headless: everything listed in U1–U3 with fake archives and temporary folders.

Untested until a real run (goes into `docs/SHOW_COMPUTER.md`):
- [ ] The real download works with `URLSession`, and the real package passes the checks. Record its SHA-256, file list and whether it has a licence file.
- [ ] Read the licence text shown; is it acceptable for this use?
- [ ] `check` reports Aptos Display `[user]` after install.
- [ ] After reopening PowerPoint, Aptos Display is in its font menu and a deck using it renders, **with Wi-Fi off**; also after a restart.
- [ ] Note whether text moves in a deck using Aptos (two copies).
- [ ] Keynote sees the fonts.
- [ ] Font Book shows no duplicates or damaged fonts.
- [ ] The kit binary runs on a Mac without Xcode, on macOS 14/15, without a Gatekeeper block.

## Questions for the owner (work proceeds on the defaults)

1. May `install` be run once on the development Mac to check the real package (you said Aptos Display may be downloaded)? Default: not by an agent unasked; yes if you confirm after U3 is reviewed. The licence text is then yours to accept.
2. Will the show computer have Xcode or its command line tools? Default: no; ship the kit.
3. Is the default font list right, and which fonts do your speakers use? Default: the 16 above; add from real decks with `--deck`.
4. Fonts for one user, or the whole Mac (needs admin)? Default: the current user only.
5. Replace an existing, different Aptos file? Default: keep it and report; `--replace` on request.

## Not verified

F3, F6, F10; PowerPoint's choice between two Aptos copies; offline rendering; `URLSession` against `download.microsoft.com`; Gatekeeper on the copied binary; anything on macOS 14 or 15.
