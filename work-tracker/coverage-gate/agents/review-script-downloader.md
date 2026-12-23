# Review: coverage script and downloader (final, 2026-12-23)

Verdict: **Ready** (PASS). Reviewed at 3ce6858. Blocking: none. Should fix: none. Minor: none.

All runs were in a scratch copy, not in this worktree.

## Open step, not a defect
The Library floor is still U1's 94.4 / 90.7, while this branch measured 98.53 / 94.86 and 98.55 / 94.92 (lines / regions) in two runs. Until U5 raises it, about 4 points can be lost with exit 0. The spec plans U5 for this.

## Checked by running
1. **Network and real folders.** The 18 new tests pass with `sandbox-exec` denying all network and all writes to `~/Library/Fonts` and `~/Library/Application Support/Presenter`. Reads of those folders were not blocked; from the code, the new tests only compare the font folder's URL.
2. **Tests catch broken behaviour.** 14 single changes to production code, each caught by the expected test: redirect rule, answer address rule, first address rule, status, declared length, streamed length, `O_EXCL`, file mode, request timeout, ephemeral session, lost connection, removal of held folders, `trapInterrupts` doing nothing, wrong computer font folder.
3. **Hangs and flakes.** The 18 tests passed 25 of 25 repeats; the full Library suite (442 tests, with coverage) passed 2 of 2. With `trapInterrupts` broken, the SIGWINCH test ends at its one-minute limit and fails; it does not hang.
4. **Files left behind.** None after the 26 filtered runs. One `presenter-library-*` folder was seen after the full runs, while another reviewer's test run was active; it held AssetWriter files (`safe.partial`, `thumbs.partial`), not files of these tests. Its owner was not proved.
5. **Script, on a toy package.** At the floor: 0. Test removed after a covered run: 1, so old profile data is not counted. Failing test after a good run: 2, FAILED. Bad threshold: 2. Floor line for a missing package: 2, also when another package is below its floor. `-` floor with executable code: 2. Wrong letter case in a package name: 2. Repository path with a space: works.

## Checked by reading
- The seam does not weaken the download rules. `SetupContext.real()` builds `WebDownloader()` with `configure == nil` (also asserted by a test), the type is internal, and the three address checks are outside the seam.
- The stub registry is locked and keyed by a UUID per test.
- Production `confirm`, `makeCatalogue`, `print` and `install` are not called by the new tests.

## Observed, not counted as a finding
Starting the script through a path typed in the wrong letter case makes own files unrecognised. A numeric floor then gives exit 2; a `-` floor gives exit 0 even if the package has code (both run). It needs both conditions at once.

## Not checked
macOS 14 and 15, other Xcode versions, a full run over all seven packages, `shellcheck`, release-mode tests.
