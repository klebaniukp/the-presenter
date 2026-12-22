# U4 report: kit and page

Status: done, uncommitted on `feat/show-kit`. `install` was not run; nothing downloaded from the package address, nothing
written to a font folder, nothing as root.

## Changed
- `scripts/make-show-kit.sh` (new): release build, then binary, `show-fonts.txt` and `README.txt` in `build/show-kit/`
  (already ignored by `build/`). No arguments.
- `docs/SHOW_COMPUTER.md` (new).
- `README.md`: one line pointing to the page.

## Run
- `scripts/make-show-kit.sh`, from another directory and from the root: exit 0; prints `kit: build/show-kit`,
  `architectures: arm64`. With an argument: `FAIL: unknown argument: x`, exit 1.
- The kit binary from another directory: `check` exit 1, `1 of 16 missing` (Aptos Display), output identical to
  `scripts/fonts.sh check`. No arguments: both usage lines, exit 2.
- A copy of the kit elsewhere found its own list. `check --deck`, `--no-list --deck` and `--no-list --font` ran (the
  deck was a minimal one made in the scratchpad, not a PowerPoint file): exit 1, Aptos Display MISSING.
- `lipo -archs`: `arm64`. `vtool`: minos 14.0. `codesign -dv`: adhoc, linker-signed, no team. `spctl -a -t exec`:
  rejected. `otool -L`: system libraries only. `strings`: no `/Users/` path in the binary.
- `find` for `*.ttf`/`*.otf` in the kit: empty. `git status --short`: no kit files.
- `shellcheck`: not installed, not run; `bash -n` passes.
- `swift test --package-path Packages/PresenterLibrary`, once: `387 tests in 7 suites passed`.
- Grep of the new and changed files for home paths and the owner's name: empty.

## Differences from the spec
- The kit holds `README.txt` (per the brief), not a copy of the page as `SHOW-COMPUTER.md`. `README.txt` names the
  page by its repository path.

## Not verified
- `install`: written in the page and `README.txt` from the usage text and code, not run.
- Gatekeeper with a quarantined copy (USB, AirDrop, download); "Open Anyway" for a command-line program (Apple's page,
  https://support.apple.com/en-us/102445, speaks of apps). `spctl` rejecting is not the same as a blocked launch.
- macOS 14/15, a Mac without Xcode, a real PowerPoint deck.
- Microsoft's download page was not fetched again; the page's wording is taken from the spec's F1 (same day).
