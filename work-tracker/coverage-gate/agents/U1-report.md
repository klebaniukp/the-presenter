# U1 report: coverage script (final, 2026-12-23)

## Changed (not committed)
- `scripts/coverage.sh` (new, executable)
- `scripts/coverage_report.py` (new)
- `scripts/coverage-floors.txt` (new)
- `README.md`: one bullet under "Build and check"

## Floors

Line floor = measured minus 0.5, region floor = measured minus 1.0, cut to one decimal.
Core 99.3/98.7, Players 98.9/93.7, Session 98.2/93.1, Library 94.4/90.7; Display, Input, Engines `-`.
The spec's table had Players regions 94.0 and Library 90.8; the first full run measured 94.76 and 91.78.

| Package | Lines | Functions | Regions (run 1 / run 2) |
|---|---|---|---|
| PresenterCore | 99.85 | 99.10 | 99.78 / 99.78 |
| PresenterLibrary | 94.94 | 91.83 | 91.78 / 91.78 |
| PresenterPlayers | 99.40 | 97.17 | 94.76 / 95.16 |
| PresenterSession | 98.73 | 95.35 | 94.17 / 94.17 |

Players regions differ between two runs of the same code (for U5).

## Checks run
| Check | Result |
|---|---|
| Full `scripts/coverage.sh`, twice (second on the final floors) | exit 0 both |
| Core line floor 100, run Core and Display | exit 1, `PresenterCore` named BELOW |
| Core floor line removed | exit 2, "has no floor line" |
| `scripts/coverage.sh PresenterSession` | only that package, exit 0 |
| Unknown package, alone and after a known one | exit 2, nothing run |
| Floor line for a missing package (`--check-floors` called directly) | exit 2 |
| Made-up report: own file 9/10, dependency and test file 0/500 | 90 %, dependency and test file not counted |
| Made-up floors and reports: below lines, below regions, `-` with code, number without code, mixed `-`, `nan`, two fields, no line, broken JSON, missing JSON | exit 1 or 2 as specified |
| Stub `swift`: tests fail; no report written | both FAILED, exit 2; the stale JSON had been removed |
| `/bin/bash -n` (bash 3.2) | ok |

The floors file was restored after the negative checks.

## Additions beyond the spec's command line
- `coverage_report.py --check-floors`: run once by the shell when all packages are run, for floor lines of packages that do not exist.
- Any unexpected Python error exits 2, so it cannot read as "below the floor" (1).
- Floors outside 0 to 100 (including `nan`) count as malformed.

## Not verified
- `shellcheck`: not installed.
- Exit 1 and exit 2 together in one run (2 wins): from the code only.
- The stale-package check through a full `coverage.sh` run (only the Python mode was run directly).
- A repository path with spaces through the shell script (only the Python part, with a made-up root).
- Other Macs or Xcode versions.
