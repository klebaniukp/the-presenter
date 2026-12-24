# The Presenter

Native macOS stage-playback app for live events: loop / situational / queued speaker decks (PowerPoint, Keynote, PDF, HTML, video), a clicker that works no matter which app is focused, and one unified presenter view.

- `CLAUDE.md` — project guide and settled decisions (read by Claude Code automatically)
- `docs/WORK_PLAN.md` — phases, milestones, acceptance criteria
- `docs/discovery/` — research behind the decisions (00 = one-page summary)
- [`docs/SHOW_COMPUTER.md`](docs/SHOW_COMPUTER.md) — preparing a show computer: which fonts it has, and installing Aptos

- `work-tracker/` — per-task plans, decisions, progress and agent reports

## Build and check

- `scripts/test.sh` runs `swift test` for every local package and fails if any of them fails.
- `scripts/coverage.sh` runs the tests with code coverage and fails if a package is below its floor in `scripts/coverage-floors.txt`; name packages to run only those.
- `scripts/check-app.sh` builds the Release app, checks its signature, entitlements and `Info.plist`, then opens it in the background for a few seconds to confirm it shows a window.
- `scripts/check-app.sh --no-launch` does the same without opening the app (locked screen, or you are using the Mac).

Status: discovery complete; implementation started 2026-12-22 (see `work-tracker/`).

## Licence

MIT, see [`LICENSE`](LICENSE). Fonts are not part of this repository: `scripts/fonts.sh install` downloads them from their publisher under the publisher's own terms.
