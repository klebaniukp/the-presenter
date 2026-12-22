# S1 findings: clicker capture

Nothing has been observed yet: no device has been opened, seized or tapped, and no permission has been requested. Every row is `not run` until the live run (run sheet in [the spec](../../work-tracker/S1-clicker-capture/spec.md)).

Built so far: every command, with the witness of row 4. Run so far: only `--help`, `table`, `list` and `self-check`, which open nothing, and the exit harness with made-up devices and a made-up tap.

```
swift build --package-path Spikes/clicker-capture
swift test --package-path Spikes/clicker-capture
Spikes/clicker-capture/.build/debug/clicker-spike --help
```

## Results

To fill: paste the output of `clicker-spike table`, then add notes, without serial numbers or a list of the owner's devices.

| Id | Condition | Capability | Verdict | Numbers | Note |
|---|---|---|---|---|---|
| 0 | shared/time | Each exit works | not run |  |  |
| 0 | shared/control-c | Each exit works | not run |  |  |
| 0 | shared/terminate | Each exit works | not run |  |  |
| 0 | shared/hangup | Each exit works | not run |  |  |
| 0 | shared/stuck | Each exit works | not run |  |  |
| 0 | shared/crash | Each exit works | not run |  |  |
| 0 | seized-user/time | Each exit works | not run |  |  |
| 0 | seized-user/stuck | Each exit works | not run |  |  |
| 0 | seized-user/control-c | Each exit works | not run |  |  |
| 0 | seized-user/hangup | Each exit works | not run |  |  |
| 0 | seized-root/time | Each exit works | not run |  |  |
| 0 | seized-root/stuck | Each exit works | not run |  |  |
| 0 | seized-root/control-c | Each exit works | not run |  |  |
| 0 | seized-root/hangup | Each exit works | not run |  |  |
| 0 | tap/time | Each exit works | not run |  |  |
| 0 | tap/stuck | Each exit works | not run |  |  |
| 1 | shared | Identity | not run |  |  |
| 2 | shared | Learn | not run |  |  |
| 3 | user | Seize | not run |  |  |
| 3 | root | Seize | not run |  |  |
| 4 | user | Other apps get nothing | not run |  |  |
| 4 | root | Other apps get nothing | not run |  |  |
| 5 | user | Laptop keyboard unaffected | not run |  |  |
| 5 | root | Laptop keyboard unaffected | not run |  |  |
| 6 | user | Actions correct | not run |  |  |
| 6 | root | Actions correct | not run |  |  |
| 7 | shared | Latency (Mac side only) | not run |  |  |
| 7 | user | Latency (Mac side only) | not run |  |  |
| 7 | root | Latency (Mac side only) | not run |  |  |
| 8 | shared | Sleep and wake | not run |  |  |
| 9 | user | Drop and reconnect | not run |  |  |
| 9 | root | Drop and reconnect | not run |  |  |
| 10 | tap | Tap fallback | not run |  |  |
| 11 | mapping | Key mapping (manual) | not run |  |  |

## Decision (capture route for M3)

Not decided: nothing is measured.

A route is usable if **all** its rows pass **for every clicker bought** (env `none`). Take the first that fits.

| Order | Route | Rows |
|---|---|---|
| 1 | The original plan: seize without a helper | 3, 4, 5, 6, 9 as `user` |
| 2 | A: seize as root | 3, 4, 5, 6, 9 as `root`, and the owner accepts a privileged helper |
| 3 | C: key mapping | 11 |
| 4 | B: event tap | 10 |

`works with caveat` passes, and the caveat is repeated here; `look at the screen` and `not run` do not. If none fits: not decided, name the missing lines. A clicker that fails under every route goes on a "not supported" list. Lines with env `options` or `karabiner` do not change the route; they become advice.

If route B fails only because of `heldLeaks` (a held Next reached other apps), it fails as built here: a rule for the system's repeats was not tried.

## Advice so far (reasoned, not tested)

- For rows 4 and 10, use no Fn combination on the laptop: Fn+Down arrives as Page Down, but the laptop reports Down, so the tool cannot tell that it came from the laptop.
- Never share one USB receiver between a clicker and a keyboard: the tool refuses to seize it.
