# F2, load-sensitive tests

Branch `test/m7-f2-load`. Not committed. Tests only, no file under `Sources/` changed.

## Changed
- `PresenterPlayers/Tests/.../TestMovie.swift`: fragmented MP4 asks for the software encoder, same setting and comment as the library's copy (`import VideoToolbox` added).
- `FileCopierTests.swift`, `aSourceThatStopsAnsweringIsAbandoned`: stall time 0.3 s to 2 s; the copy runs in a task and the test waits until the read is inside the gate before expecting `sourceStalled`. Other assertions unchanged.
- `ZipReaderTests.swift`, `mutatedArchivesFailWithoutTrap`: bound 10 s to 60 s, time printed.

## Checks
- Build with tests (incremental): both packages, no warning or error lines.
- With 12 `yes > /dev/null` processes, each suite 20 times: FileCopierTests 20/20 (19 tests), ZipReaderTests 20/20 (22 tests), VideoPlayerTests 20/20 (19 tests). 12 were running at the start; 0 `yes` processes left.
- ZIP mutation time under load: 0.69 to 0.90 s.
- `swift test` without load: PresenterLibrary 212 tests passed, PresenterPlayers 114 tests passed.
- `git status --short`: the three test files (this report is under `work-tracker/`, written after that run).

## The old movie failure: not reproduced
Before the fix, with a small second program encoding H.264 640x360 in a loop beside the tests:
- 3 encoders: VideoPlayerTests 20/20 passed.
- 8 encoders: `aFragmentedFilePlays` alone 60/60 passed.

So there is no before/after count for the failure; the after count is the 20/20 under CPU load above. The fix rests on the library copy's recorded finding (error -16341).

## Not verified
- That the software encoder removes the failure in the players' copy (the failure never appeared here).
- The fixed movie suite beside a second encoding process (the 20 runs after the fix used CPU load only).
- The old 0.3 s and 10 s settings were not run under load to see them fail.
- macOS 14 and 15.
