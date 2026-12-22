# P0.0 scaffold review

Date: 2026-12-22. Branch `chore/p0.0-app-target` against `main`, limited to Packages, App, Presenter.xcodeproj, scripts, README.md, docs/WORK_PLAN.md.

**Verdict: Ready after fixes** (one "Should fix", two "Minor", nothing blocking). All acceptance criteria are met on this Mac.

## Should fix

### 1. `check-app.sh` can report OK for an app that crashes at launch, and kill another running copy

`scripts/check-app.sh:47-52`, with the cleanup at line 44:

```bash
cleanup() { if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi; }
...
open -g -n "$app" --args -ApplePersistenceIgnoreState YES
for _ in $(seq 1 50); do
    pid="$(pgrep -n -f "$binary" || true)"
    [ -n "$pid" ] && break
```

`pgrep -n` returns the newest process whose command line contains the binary path. Nothing checks that this process was started by this run.

**Scenario.** A copy of the app from `build/check` is already running, opened by hand or left by a run that was force-killed. A code change makes the app crash at launch. The new process dies, `pgrep` returns the old one, and the old one has a window and stays alive. The script prints `OK`, then kills the old copy. The check passes on exactly the failure it exists to catch.

**Evidence.**
- `verified`: ran the same `open` and `pgrep` lines against a stub app in a scratch directory, with one old instance (pid 82151) running and the new instance calling `abort()` at start. In 3 of 3 runs `open` exited 0 and `pgrep` picked 82151. The cleanup `kill` then ended it (exit 143).
- `verified`: with a healthy new instance, the new process was picked in 3 of 3 runs. The defect needs an old copy plus a launch crash.
- `reasoned, not run`: the final `OK` with the real app. The stub had no window; the later lines test only the chosen pid.

**Smallest fix.** Before `open`, fail if `pgrep -f "$binary"` finds anything ("already running, quit it first").

## Minor

### 2. The PresenterCore import guard misses some valid import forms

`Packages/PresenterCore/Tests/PresenterCoreTests/ImportGuardTests.swift:9`:

```swift
let pattern = /(?:^|;)\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(\w+)/
```

**Scenario.** A PresenterCore file contains one of the lines below. It compiles, and the guard test still passes, so AppKit enters the platform-neutral package unnoticed.

| Source line | Compiles | Modules the scanner finds |
|---|---|---|
| ``import `AppKit` `` | yes | none |
| `/* ui */ import AppKit` | yes | none |
| `import /* ui */ AppKit` | yes | none |
| `@preconcurrency/**/import AppKit` | yes | none |

**Evidence.** `verified`: each form, followed by a use of `NSApplication`, passed `swiftc -swift-version 6 -typecheck`; the scanner function, copied from the test file, returned `[]` for each. Minor because these spellings are unusual: `@_exported`, CRLF files, a byte-order mark, an import after `;` and an import split over two lines were all caught.

**Smallest fix** (not run). Remove `/* */` comments before matching, accept an optional backtick before the module name, and add these forms to the test arguments.

### 3. Missing entitlements stop `check-app.sh` without its own failure message

`scripts/check-app.sh:29-31`:

```bash
entitlements="$(codesign -d --entitlements - --xml "$app" 2>/dev/null | plutil -convert json -o - -)"
expected='{"com.apple.security.automation.apple-events":true}'
[ "$entitlements" = "$expected" ] || fail "entitlements are $entitlements, expected $expected"
```

**Scenario.** The project loses `CODE_SIGN_ENTITLEMENTS`, so the app has no entitlements. `plutil` gets empty input and fails, and `set -e` ends the script before the `fail` line. The user sees only `<stdin>: (Unable to read file from standard input)`. The exit code is still 1, so the check does not pass wrongly.

**Evidence.** `verified`: ran the same pipeline under `set -euo pipefail` on a binary signed without entitlements; that message, exit 1.

**Smallest fix.** Append `|| fail "the app has no readable entitlements"` to the assignment.

## Checked

- `scripts/test.sh`: exit 0, `All 6 packages passed`; 4 tests in PresenterCore, 1 in each other package.
- `scripts/check-app.sh`, full, once: exit 0, `window: 900 x 450`, no process left behind, no build warnings.
- Built Release app: Hardened Runtime flag set; the only entitlement is Apple Events, so no sandbox; usage description present; `minos 14.0` in both architectures.
- Exit trap runs on INT, TERM and HUP (small bash script).
- Read all files in scope. The loops in both scripts are bounded: 50 and 20 polls, and one pass over the packages.

## Not checked

- Running on macOS 14 or 15; a Debug build; the window check with the screen locked; opening the project in the Xcode GUI.

Temporary files were in a scratch directory and are deleted, as are the three crash reports that the stub produced. No repository file was changed except this report.
