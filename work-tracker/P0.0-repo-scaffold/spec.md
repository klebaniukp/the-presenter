# P0.0 Repo scaffold: technical spec

Status: final (planner, 2026-12-22)

Every file below was assembled in a scratch copy and run on this Mac (macOS 26.7, Xcode 27.0, Swift 6.4). The file contents are inserted from that run by script, not retyped. Developers copy them verbatim.

## Goal and non-goals

Goal: a macOS app "The Presenter" that launches with an empty window, six local Swift packages with one passing test each, the signing settings from the work plan, and two headless check commands.

Non-goals: any feature code, the `Player` protocol, CI, Developer ID signing, notarization, app icon, asset catalog, lint or format tools, an Xcode test target, `PresenterRemote`, `Spikes/`, `docs/test-scripts/`.

## Current behaviour

No code. The repository holds documents, rules, `.gitignore` and `work-tracker/` (checked: `ls`, `git log`). `.gitignore` already covers `build/`, `.build/`, `.swiftpm/`, `Package.resolved` and `xcuserdata/`; no change needed.

## Design

### Project file: a committed, hand-kept `.xcodeproj`

Recommendation: commit `Presenter.xcodeproj` with a file-system-synchronized `App/` group (`objectVersion = 77`). **Nothing has to be installed.**

- Verified: the project below builds in Debug and Release with `xcodebuild`, links all six local packages, and passes `plutil -lint`.
- Adding, moving or deleting a file in `App/` or in a package needs no project edit (reasoned from the synchronized-group and SwiftPM design; not exercised by adding a second file). So the usual merge-conflict argument for generating the project mostly does not apply.
- XcodeGen alternative: a shorter, more readable `project.yml`, but it needs `brew install xcodegen`, a generate step after clone, and another tool version to track. Not tried (not installed). Switch to it if several targets or build variants make the `pbxproj` painful to edit.
- A pure SwiftPM executable cannot produce the `.app` bundle with `Info.plist`, entitlements and signing without a custom packaging script (reasoned).

The developer must not open the project in Xcode and commit whatever Xcode rewrites (GUI rewrite behaviour: not verified).

### Packages: one `Package.swift` each

As CLAUDE.md shows. Separate manifests make the module boundaries and each package's test run explicit, and `PresenterCore` can be built alone for a Windows port.

| Package | May import (declared dependencies) |
|---|---|
| PresenterCore | nothing local; `Foundation` only |
| PresenterInput | PresenterCore |
| PresenterDisplay | PresenterCore |
| PresenterPlayers | PresenterCore |
| PresenterEngines | PresenterCore, PresenterPlayers |
| PresenterLibrary | PresenterCore |
| App | all six |

No other edges. Library gets engine export through a protocol declared in Core and injected by the app (M7 decides). `PresenterRemote` is **not** created now; CLAUDE.md marks it v1.1 (question 2).

### Language and tests

`swift-tools-version: 6.0` (Swift 6 language mode, strict concurrency by default), platform `.macOS(.v14)`, `SWIFT_VERSION = 6.0` in the app, Swift Testing. Verified: `swift test` passes for all six with test target `arm64e-apple-macos14.0`; the app binary reports `minos 14.0`, `sdk 27.0`. `swift test` also prints an XCTest line "Executed 0 tests"; that is normal. Behaviour on real macOS 14 or 15: not verified.

### App

SwiftUI lifecycle with a single `Window` scene and an empty view. AppKit output windows arrive in M2. No packages are imported by the app code yet; linking them is enough to prove they resolve and build.

## Contracts

| Item | Value |
|---|---|
| Project, scheme, target | `Presenter.xcodeproj`, `Presenter`, `Presenter` |
| Product | `The Presenter.app` (Swift module `PresenterApp`) |
| Bundle identifier | `app.presenter.ThePresenter` (question 1) |
| Version / build | 0.1.0 / 1 |
| Entitlements (Release) | exactly `com.apple.security.automation.apple-events` = true |
| Sandbox | off (no entitlement, `ENABLE_APP_SANDBOX = NO`) |
| Signing | ad-hoc (`CODE_SIGN_IDENTITY = "-"`, empty team) |
| Placeholder per package | `public enum <Package>Info { public static let moduleName }` |
| All package tests | `scripts/test.sh` (finds `Packages/*/Package.swift`, so later units never edit it) |
| App check | `scripts/check-app.sh [--no-launch]` |

`PresenterCore` import guard: a test in `PresenterCoreTests` scans every `.swift` file under `Sources/PresenterCore` and fails on any import outside the allow-list `{"Foundation"}`. An allow-list also catches `Cocoa`, `Carbon`, `SwiftUI`, `CoreGraphics` and whatever else would break a port. Verified: adding `import AppKit` in a source file makes the test fail naming the file. An `import` line inside a `/* */` block or a multi-line string would also be flagged (fails safe).

## Edge cases and failure modes

| Case | Behaviour |
|---|---|
| Debug build with ad-hoc signing | Xcode prints "Disabling hardened runtime with ad-hoc codesigning"; Debug has no `runtime` flag (verified). Assert signing on **Release** only |
| Release default injects `get-task-allow` | Verified. Release config sets `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO`; the check asserts the exact entitlement set |
| Screen locked or display asleep | Window check likely finds nothing and fails with a message saying so (not verified). Use `--no-launch` and report the launch check as not run |
| App already running | The script picks the newest process of its own build path and kills only that one |
| App crashes on start or right after | Check fails ("did not start", "no window" or "exited") |
| Check interrupted | `trap ... EXIT` kills the launched app |
| Window state from an earlier run | `-ApplePersistenceIgnoreState YES` |
| No package found / one package fails | `test.sh` exits 1 and names the failures; it runs the rest first |
| Xcode creates `Presenter.xcodeproj/project.xcworkspace/` | Only empty directories appeared (verified), so git shows nothing |
| Release is universal (x86_64 + arm64), Debug arm64 | Verified. Left at the default (question 4) |

## Risks

1. **Permissions may reset on every rebuild.** An ad-hoc signature has no stable identity, so Input Monitoring, Accessibility and Automation grants are likely to need re-granting after each build (reasoned, not tested). This will hurt S1 to S3, not P0.0. A free "Apple Development" certificate, kept in the keychain and not in the repo, would likely fix it.
2. **Debug and Release differ.** Debug runs without Hardened Runtime, so an entitlement problem would only show in Release. Spikes and acceptance for Apple Events must use Release.
3. **Only macOS 26 is available.** The 14.0 floor is checked by the compiler and `LSMinimumSystemVersion`, never by running on 14 or 15.

Also: stacked PRs need a rebase of the next branch if the owner squash-merges the one below. Rollback of any unit is a revert.

## Units of work

Strictly in order; none run in parallel. Stacked: U2 on U1's branch, U3 on U2's. M1 needs only U1. Commit messages follow `.claude/rules/working-rules.md` (no attribution lines).

### U1: PresenterCore package, import guard, test script

- Branch `chore/p0.0-core-package` from `main`. Model: **[sonnet/medium]**. Depends on: nothing.
- Owns: `Packages/PresenterCore/**`, `scripts/test.sh` (executable).
- Tests: the four tests below (one smoke, two on the scanner, one guard).
- Accept:
  - `scripts/test.sh` exits 0, ends with `All 1 packages passed`, and Swift Testing reports 4 tests.
  - Temporarily add `Packages/PresenterCore/Sources/PresenterCore/Bad.swift` containing `import AppKit`; `scripts/test.sh` exits 1 with `Bad.swift imports AppKit`; delete the file and confirm `git status` shows no trace of it.

`Packages/PresenterCore/Package.swift`

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PresenterCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "PresenterCore", targets: ["PresenterCore"])],
    dependencies: [],
    targets: [
        .target(name: "PresenterCore", dependencies: []),
        .testTarget(name: "PresenterCoreTests", dependencies: ["PresenterCore"]),
    ]
)
```

`Packages/PresenterCore/Sources/PresenterCore/PresenterCoreInfo.swift`

```swift
public enum PresenterCoreInfo {
    public static let moduleName = "PresenterCore"
}
```

`Packages/PresenterCore/Tests/PresenterCoreTests/PresenterCoreTests.swift`

```swift
import Testing
@testable import PresenterCore

@Test func moduleName() {
    #expect(PresenterCoreInfo.moduleName == "PresenterCore")
}
```

`Packages/PresenterCore/Tests/PresenterCoreTests/ImportGuardTests.swift`

```swift
import Foundation
import Testing

/// PresenterCore must stay platform-neutral so a Windows port stays possible.
/// Adding a module to `allowed` is a deliberate decision.
private let allowed: Set<String> = ["Foundation"]

private func importedModules(in source: String) -> [String] {
    let pattern = /(?:^|;)\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(\w+)/
        .anchorsMatchLineEndings()
    return source.matches(of: pattern).map { String($0.output.1) }
}

@Test(arguments: [
    ("import AppKit", "AppKit"),
    ("  import IOKit.hid", "IOKit"),
    ("@preconcurrency import AppKit", "AppKit"),
    ("public import Cocoa", "Cocoa"),
    ("import class AppKit.NSWindow", "AppKit"),
    ("import Foundation; import IOKit", "IOKit"),
    ("#if os(macOS)\nimport AppKit\n#endif", "AppKit"),
])
func scannerFindsImport(source: String, module: String) {
    #expect(importedModules(in: source).contains(module))
}

@Test func scannerIgnoresComments() {
    #expect(importedModules(in: "// import AppKit\n/// import IOKit") == [])
}

@Test func coreImportsOnlyAllowedModules() throws {
    let sources = URL(filePath: #filePath)
        .deletingLastPathComponent()  // PresenterCoreTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // PresenterCore
        .appending(path: "Sources/PresenterCore")
    let walker = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    var scanned = 0
    for case let file as URL in walker where file.pathExtension == "swift" {
        scanned += 1
        for module in importedModules(in: try String(contentsOf: file, encoding: .utf8)) {
            #expect(allowed.contains(module), "\(file.lastPathComponent) imports \(module)")
        }
    }
    #expect(scanned > 0)
}
```

`scripts/test.sh`

```bash
#!/bin/bash
# Runs `swift test` for every local package. Exit code is non-zero if any fails.
set -uo pipefail
cd "$(dirname "$0")/.."
failed=()
count=0
for manifest in Packages/*/Package.swift; do
    [ -f "$manifest" ] || continue
    package="$(dirname "$manifest")"
    count=$((count + 1))
    echo "==> swift test: $package"
    swift test --package-path "$package" || failed+=("$package")
done
if [ "$count" -eq 0 ]; then echo "No packages found"; exit 1; fi
if [ "${#failed[@]}" -gt 0 ]; then echo "FAILED: ${failed[*]}"; exit 1; fi
echo "All $count packages passed"
```


### U2: the five remaining packages

- Branch `chore/p0.0-packages` on U1. Model: **[sonnet/low]**. Depends on: U1.
- Owns: `Packages/{PresenterInput,PresenterDisplay,PresenterPlayers,PresenterEngines,PresenterLibrary}/**`.
- Each package has the three files shown for PresenterEngines. For the other four (Input, Display, Players, Library) replace the name `PresenterEngines` everywhere, and drop `PresenterPlayers` from `dependencies` (both places in the manifest and the `import` line).
- Tests: one `moduleName` smoke test per package.
- Accept: `scripts/test.sh` exits 0 and ends with `All 6 packages passed` (verified, about 30 s).

`Packages/PresenterEngines/Package.swift`

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PresenterEngines",
    platforms: [.macOS(.v14)],
    products: [.library(name: "PresenterEngines", targets: ["PresenterEngines"])],
    dependencies: [.package(path: "../PresenterCore"), .package(path: "../PresenterPlayers")],
    targets: [
        .target(name: "PresenterEngines", dependencies: ["PresenterCore", "PresenterPlayers"]),
        .testTarget(name: "PresenterEnginesTests", dependencies: ["PresenterEngines"]),
    ]
)
```

`Packages/PresenterEngines/Sources/PresenterEngines/PresenterEnginesInfo.swift`

```swift
import PresenterCore
import PresenterPlayers

public enum PresenterEnginesInfo {
    public static let moduleName = "PresenterEngines"
}
```

`Packages/PresenterEngines/Tests/PresenterEnginesTests/PresenterEnginesTests.swift`

```swift
import Testing
@testable import PresenterEngines

@Test func moduleName() {
    #expect(PresenterEnginesInfo.moduleName == "PresenterEngines")
}
```


For comparison, one single-dependency manifest:

`Packages/PresenterInput/Package.swift`

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PresenterInput",
    platforms: [.macOS(.v14)],
    products: [.library(name: "PresenterInput", targets: ["PresenterInput"])],
    dependencies: [.package(path: "../PresenterCore")],
    targets: [
        .target(name: "PresenterInput", dependencies: ["PresenterCore"]),
        .testTarget(name: "PresenterInputTests", dependencies: ["PresenterInput"]),
    ]
)
```


### U3: app target, project file, app check

- Branch `chore/p0.0-app-target` on U2. Model: **[sonnet/medium]**. Depends on: U2.
- Owns: `App/**`, `Presenter.xcodeproj/**` (the two files below), `scripts/check-app.sh` (executable), `scripts/list-windows.swift`, the P0.0 checkboxes in `docs/WORK_PLAN.md`, and a short "Build and check" section in `README.md` naming the two scripts.
- Tests: `scripts/check-app.sh` is the test.
- Accept:
  - `scripts/check-app.sh` exits 0, prints `window: <w> x <h>` and `OK` (verified: about 11 s, `900 x 450`, the front app kept focus; a window is visible for about a second). No process is left: `pgrep -f "build/check/.*The Presenter"` prints nothing.
  - `scripts/test.sh` still exits 0.
  - `xcodebuild -project Presenter.xcodeproj -scheme Presenter -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath build/debug build` prints `BUILD SUCCEEDED`.
  - Temporarily set `ENABLE_HARDENED_RUNTIME = NO` (both places); `scripts/check-app.sh --no-launch` fails with `Hardened Runtime is off`; restore (verified).
  - `git status` shows nothing under `build/`.
- If the screen is locked, run `--no-launch`, say in the PR that the launch check was not run, and do not tick the "Done when" line.
- PR description states that Debug has no Hardened Runtime with ad-hoc signing.

`App/PresenterApp.swift`

```swift
import SwiftUI

@main
struct PresenterApp: App {
    var body: some Scene {
        Window("The Presenter", id: "main") {
            Color.clear
                .frame(minWidth: 640, minHeight: 400)
        }
    }
}
```

`App/Presenter.entitlements`

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.automation.apple-events</key>
	<true/>
</dict>
</plist>
```

`scripts/check-app.sh`

```bash
#!/bin/bash
# Builds the Release app, checks signing and Info.plist, then launches it in the
# background for a few seconds to confirm that it shows a window.
# Usage: scripts/check-app.sh [--no-launch]
set -euo pipefail
cd "$(dirname "$0")/.."

derived="$PWD/build/check"
app="$derived/Build/Products/Release/The Presenter.app"
binary="$app/Contents/MacOS/The Presenter"
log="$derived/xcodebuild.log"
fail() { echo "FAIL: $*" >&2; exit 1; }

case "${1:-}" in
    "" | --no-launch) ;;
    *) fail "unknown argument: $1" ;;
esac

mkdir -p "$derived"
echo "==> build"
xcodebuild -project Presenter.xcodeproj -scheme Presenter -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" build >"$log" 2>&1 \
    || { grep -E 'error:' "$log" >&2 || tail -30 "$log" >&2; fail "build failed, log: $log"; }

echo "==> signature and entitlements"
codesign --verify --strict --deep "$app" || fail "signature invalid"
signature="$(codesign -dv "$app" 2>&1)"
grep -qE 'flags=0x[0-9a-f]+\([^)]*runtime' <<<"$signature" || fail "Hardened Runtime is off"
entitlements="$(codesign -d --entitlements - --xml "$app" 2>/dev/null | plutil -convert json -o - -)"
expected='{"com.apple.security.automation.apple-events":true}'
[ "$entitlements" = "$expected" ] || fail "entitlements are $entitlements, expected $expected"

echo "==> Info.plist"
plist="$app/Contents/Info.plist"
value() { plutil -extract "$1" raw -o - "$plist" 2>/dev/null || fail "Info.plist has no $1"; }
[ -n "$(value NSAppleEventsUsageDescription)" ] || fail "NSAppleEventsUsageDescription is empty"
[ "$(value LSMinimumSystemVersion)" = "14.0" ] || fail "LSMinimumSystemVersion is not 14.0"
[ "$(value CFBundleIdentifier)" = "app.presenter.ThePresenter" ] || fail "unexpected bundle identifier"

if [ "${1:-}" = "--no-launch" ]; then echo "OK (launch check skipped)"; exit 0; fi

echo "==> launch"
pid=""
cleanup() { if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi; }
trap cleanup EXIT
# -g: do not take focus. -n: new instance. The argument stops window-state restoration.
open -g -n "$app" --args -ApplePersistenceIgnoreState YES
for _ in $(seq 1 50); do
    pid="$(pgrep -n -f "$binary" || true)"
    [ -n "$pid" ] && break
    sleep 0.2
done
[ -n "$pid" ] || fail "the app did not start"
windows=""
for _ in $(seq 1 20); do
    windows="$(swift scripts/list-windows.swift "$pid")"
    [ -n "$windows" ] && break
    sleep 0.5
done
[ -n "$windows" ] || fail "no on-screen window (is the screen locked or asleep?)"
sleep 1
kill -0 "$pid" 2>/dev/null || fail "the app exited after showing its window"
echo "window: $windows"
echo "OK"
```

`scripts/list-windows.swift`

```swift
// Prints one "width x height" line per on-screen, normal-level window of a process.
// Reads only owner, layer and bounds, so it needs no Screen Recording permission.
import CoreGraphics

guard CommandLine.arguments.count == 2, let pid = Int(CommandLine.arguments[1]) else {
    fatalError("usage: list-windows.swift <pid>")
}
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    as? [[String: Any]] ?? []
for window in windows
where window[kCGWindowOwnerPID as String] as? Int == pid && window[kCGWindowLayer as String] as? Int == 0 {
    let bounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
    print("\(Int(bounds["Width"] ?? 0)) x \(Int(bounds["Height"] ?? 0))")
}
```

`Presenter.xcodeproj/xcshareddata/xcschemes/Presenter.xcscheme`

```xml
<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2700" version="1.7">
   <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
            <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="AA0000000000000000000600" BuildableName="The Presenter.app" BlueprintName="Presenter" ReferencedContainer="container:Presenter.xcodeproj"/>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <LaunchAction buildConfiguration="Debug">
      <BuildableProductRunnable runnableDebuggingMode="0">
         <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="AA0000000000000000000600" BuildableName="The Presenter.app" BlueprintName="Presenter" ReferencedContainer="container:Presenter.xcodeproj"/>
      </BuildableProductRunnable>
   </LaunchAction>
   <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
```

`Presenter.xcodeproj/project.pbxproj`

```text
// !$*UTF8*$!
{
	archiveVersion = 1;
	classes = {
	};
	objectVersion = 77;
	objects = {

/* Begin PBXBuildFile section */
		AA0000000000000000002000 /* PresenterCore in Frameworks */ = {isa = PBXBuildFile; productRef = AA0000000000000000002100 /* PresenterCore */; };
		AA0000000000000000002001 /* PresenterInput in Frameworks */ = {isa = PBXBuildFile; productRef = AA0000000000000000002101 /* PresenterInput */; };
		AA0000000000000000002002 /* PresenterDisplay in Frameworks */ = {isa = PBXBuildFile; productRef = AA0000000000000000002102 /* PresenterDisplay */; };
		AA0000000000000000002003 /* PresenterPlayers in Frameworks */ = {isa = PBXBuildFile; productRef = AA0000000000000000002103 /* PresenterPlayers */; };
		AA0000000000000000002004 /* PresenterEngines in Frameworks */ = {isa = PBXBuildFile; productRef = AA0000000000000000002104 /* PresenterEngines */; };
		AA0000000000000000002005 /* PresenterLibrary in Frameworks */ = {isa = PBXBuildFile; productRef = AA0000000000000000002105 /* PresenterLibrary */; };
/* End PBXBuildFile section */

/* Begin PBXFileReference section */
		AA0000000000000000000400 /* The Presenter.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = "The Presenter.app"; sourceTree = BUILT_PRODUCTS_DIR; };
/* End PBXFileReference section */

/* Begin PBXFileSystemSynchronizedBuildFileExceptionSet section */
		AA0000000000000000001000 = {
			isa = PBXFileSystemSynchronizedBuildFileExceptionSet;
			membershipExceptions = (
				Presenter.entitlements,
			);
			target = AA0000000000000000000600 /* Presenter */;
		};
/* End PBXFileSystemSynchronizedBuildFileExceptionSet section */

/* Begin PBXFileSystemSynchronizedRootGroup section */
		AA0000000000000000000500 /* App */ = {
			isa = PBXFileSystemSynchronizedRootGroup;
			exceptions = (
				AA0000000000000000001000,
			);
			path = App;
			sourceTree = "<group>";
		};
/* End PBXFileSystemSynchronizedRootGroup section */

/* Begin PBXFrameworksBuildPhase section */
		AA0000000000000000000800 /* Frameworks */ = {
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
				AA0000000000000000002000 /* PresenterCore in Frameworks */,
				AA0000000000000000002001 /* PresenterInput in Frameworks */,
				AA0000000000000000002002 /* PresenterDisplay in Frameworks */,
				AA0000000000000000002003 /* PresenterPlayers in Frameworks */,
				AA0000000000000000002004 /* PresenterEngines in Frameworks */,
				AA0000000000000000002005 /* PresenterLibrary in Frameworks */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
		AA0000000000000000000200 = {
			isa = PBXGroup;
			children = (
				AA0000000000000000000500 /* App */,
				AA0000000000000000000300 /* Products */,
			);
			sourceTree = "<group>";
		};
		AA0000000000000000000300 /* Products */ = {
			isa = PBXGroup;
			children = (
				AA0000000000000000000400 /* The Presenter.app */,
			);
			name = Products;
			sourceTree = "<group>";
		};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
		AA0000000000000000000600 /* Presenter */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = AA0000000000000000000B00;
			buildPhases = (
				AA0000000000000000000700 /* Sources */,
				AA0000000000000000000800 /* Frameworks */,
				AA0000000000000000000900 /* Resources */,
			);
			buildRules = (
			);
			dependencies = (
			);
			fileSystemSynchronizedGroups = (
				AA0000000000000000000500 /* App */,
			);
			name = Presenter;
			packageProductDependencies = (
				AA0000000000000000002100 /* PresenterCore */,
				AA0000000000000000002101 /* PresenterInput */,
				AA0000000000000000002102 /* PresenterDisplay */,
				AA0000000000000000002103 /* PresenterPlayers */,
				AA0000000000000000002104 /* PresenterEngines */,
				AA0000000000000000002105 /* PresenterLibrary */,
			);
			productName = Presenter;
			productReference = AA0000000000000000000400 /* The Presenter.app */;
			productType = "com.apple.product-type.application";
		};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
		AA0000000000000000000100 /* Project object */ = {
			isa = PBXProject;
			attributes = {
				BuildIndependentTargetsInParallel = 1;
				LastUpgradeCheck = 2700;
			};
			buildConfigurationList = AA0000000000000000000A00;
			developmentRegion = en;
			hasScannedForEncodings = 0;
			knownRegions = (
				en,
				Base,
			);
			mainGroup = AA0000000000000000000200;
			packageReferences = (
				AA0000000000000000002200 /* XCLocalSwiftPackageReference "Packages/PresenterCore" */,
				AA0000000000000000002201 /* XCLocalSwiftPackageReference "Packages/PresenterInput" */,
				AA0000000000000000002202 /* XCLocalSwiftPackageReference "Packages/PresenterDisplay" */,
				AA0000000000000000002203 /* XCLocalSwiftPackageReference "Packages/PresenterPlayers" */,
				AA0000000000000000002204 /* XCLocalSwiftPackageReference "Packages/PresenterEngines" */,
				AA0000000000000000002205 /* XCLocalSwiftPackageReference "Packages/PresenterLibrary" */,
			);
			preferredProjectObjectVersion = 77;
			productRefGroup = AA0000000000000000000300 /* Products */;
			projectDirPath = "";
			projectRoot = "";
			targets = (
				AA0000000000000000000600 /* Presenter */,
			);
		};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
		AA0000000000000000000900 /* Resources */ = {
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
		AA0000000000000000000700 /* Sources */ = {
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXSourcesBuildPhase section */

/* Begin XCBuildConfiguration section */
		AA0000000000000000000C00 /* Debug */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				MACOSX_DEPLOYMENT_TARGET = 14.0;
				SDKROOT = macosx;
				SWIFT_VERSION = 6.0;
				DEBUG_INFORMATION_FORMAT = dwarf;
				ENABLE_TESTABILITY = YES;
				ONLY_ACTIVE_ARCH = YES;
				SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;
				SWIFT_OPTIMIZATION_LEVEL = "-Onone";
			};
			name = Debug;
		};
		AA0000000000000000000D00 /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				MACOSX_DEPLOYMENT_TARGET = 14.0;
				SDKROOT = macosx;
				SWIFT_VERSION = 6.0;
				DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";
				SWIFT_COMPILATION_MODE = wholemodule;
			};
			name = Release;
		};
		AA0000000000000000000E00 /* Debug */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_ENTITLEMENTS = App/Presenter.entitlements;
				CODE_SIGN_IDENTITY = "-";
				CODE_SIGN_STYLE = Manual;
				COMBINE_HIDPI_IMAGES = YES;
				CURRENT_PROJECT_VERSION = 1;
				DEVELOPMENT_TEAM = "";
				ENABLE_APP_SANDBOX = NO;
				ENABLE_HARDENED_RUNTIME = YES;
				GENERATE_INFOPLIST_FILE = YES;
				INFOPLIST_KEY_CFBundleDisplayName = "The Presenter";
				INFOPLIST_KEY_NSAppleEventsUsageDescription = "The Presenter controls PowerPoint and Keynote to run slideshows.";
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/../Frameworks",
				);
				MARKETING_VERSION = 0.1.0;
				PRODUCT_BUNDLE_IDENTIFIER = app.presenter.ThePresenter;
				PRODUCT_MODULE_NAME = PresenterApp;
				PRODUCT_NAME = "The Presenter";
			};
			name = Debug;
		};
		AA0000000000000000000F00 /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_ENTITLEMENTS = App/Presenter.entitlements;
				CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO;
				CODE_SIGN_IDENTITY = "-";
				CODE_SIGN_STYLE = Manual;
				COMBINE_HIDPI_IMAGES = YES;
				CURRENT_PROJECT_VERSION = 1;
				DEVELOPMENT_TEAM = "";
				ENABLE_APP_SANDBOX = NO;
				ENABLE_HARDENED_RUNTIME = YES;
				GENERATE_INFOPLIST_FILE = YES;
				INFOPLIST_KEY_CFBundleDisplayName = "The Presenter";
				INFOPLIST_KEY_NSAppleEventsUsageDescription = "The Presenter controls PowerPoint and Keynote to run slideshows.";
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/../Frameworks",
				);
				MARKETING_VERSION = 0.1.0;
				PRODUCT_BUNDLE_IDENTIFIER = app.presenter.ThePresenter;
				PRODUCT_MODULE_NAME = PresenterApp;
				PRODUCT_NAME = "The Presenter";
			};
			name = Release;
		};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
		AA0000000000000000000A00 = {
			isa = XCConfigurationList;
			buildConfigurations = (
				AA0000000000000000000C00 /* Debug */,
				AA0000000000000000000D00 /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
		AA0000000000000000000B00 = {
			isa = XCConfigurationList;
			buildConfigurations = (
				AA0000000000000000000E00 /* Debug */,
				AA0000000000000000000F00 /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		};
/* End XCConfigurationList section */

/* Begin XCLocalSwiftPackageReference section */
		AA0000000000000000002200 /* XCLocalSwiftPackageReference "Packages/PresenterCore" */ = {
			isa = XCLocalSwiftPackageReference;
			relativePath = Packages/PresenterCore;
		};
		AA0000000000000000002201 /* XCLocalSwiftPackageReference "Packages/PresenterInput" */ = {
			isa = XCLocalSwiftPackageReference;
			relativePath = Packages/PresenterInput;
		};
		AA0000000000000000002202 /* XCLocalSwiftPackageReference "Packages/PresenterDisplay" */ = {
			isa = XCLocalSwiftPackageReference;
			relativePath = Packages/PresenterDisplay;
		};
		AA0000000000000000002203 /* XCLocalSwiftPackageReference "Packages/PresenterPlayers" */ = {
			isa = XCLocalSwiftPackageReference;
			relativePath = Packages/PresenterPlayers;
		};
		AA0000000000000000002204 /* XCLocalSwiftPackageReference "Packages/PresenterEngines" */ = {
			isa = XCLocalSwiftPackageReference;
			relativePath = Packages/PresenterEngines;
		};
		AA0000000000000000002205 /* XCLocalSwiftPackageReference "Packages/PresenterLibrary" */ = {
			isa = XCLocalSwiftPackageReference;
			relativePath = Packages/PresenterLibrary;
		};
/* End XCLocalSwiftPackageReference section */

/* Begin XCSwiftPackageProductDependency section */
		AA0000000000000000002100 /* PresenterCore */ = {
			isa = XCSwiftPackageProductDependency;
			productName = PresenterCore;
		};
		AA0000000000000000002101 /* PresenterInput */ = {
			isa = XCSwiftPackageProductDependency;
			productName = PresenterInput;
		};
		AA0000000000000000002102 /* PresenterDisplay */ = {
			isa = XCSwiftPackageProductDependency;
			productName = PresenterDisplay;
		};
		AA0000000000000000002103 /* PresenterPlayers */ = {
			isa = XCSwiftPackageProductDependency;
			productName = PresenterPlayers;
		};
		AA0000000000000000002104 /* PresenterEngines */ = {
			isa = XCSwiftPackageProductDependency;
			productName = PresenterEngines;
		};
		AA0000000000000000002105 /* PresenterLibrary */ = {
			isa = XCSwiftPackageProductDependency;
			productName = PresenterLibrary;
		};
/* End XCSwiftPackageProductDependency section */
	};
	rootObject = AA0000000000000000000100 /* Project object */;
}
```


(The `pbxproj` indents with tabs; whitespace differences are harmless. Extract the block with a script rather than retyping the IDs.)

## Test plan

| What | Command | Where |
|---|---|---|
| All package tests | `scripts/test.sh` | every later PR |
| Core stays platform-neutral | part of `scripts/test.sh` | U1 on |
| App builds, signing, plist, window | `scripts/check-app.sh` | U3, and any PR touching `App/`, the project or entitlements |
| Same, without opening a window | `scripts/check-app.sh --no-launch` | locked screen or owner busy |

The window check uses `CGWindowListCopyWindowInfo` for owner, layer and bounds only; it worked from this terminal without a prompt (whether this terminal already held Screen Recording permission was not checked; names and images are not read). A true headless launch of a GUI app is not available; `open -g` avoids taking focus.

## Questions

1. **Bundle identifier?** Recommend `app.presenter.ThePresenter` (matches the log subsystem `app.presenter`). Decide before the spikes ask for permissions, since grants are tied to it. If the owner has a domain, use its reverse form; it appears in the project file and `check-app.sh`.
2. **Create empty `PresenterRemote` now?** Recommend no; CLAUDE.md marks it v1.1. The brief's "packages listed in CLAUDE.md" could be read either way.
3. **Committed `.xcodeproj` rather than XcodeGen?** Recommend yes (above).
4. **Ship Intel too?** macOS 14 and 15 run on Intel Macs. Recommend keeping the universal Release default until a show machine is chosen.
5. **For M1, not P0.0: where does `Player` live?** CLAUDE.md puts it in `PresenterPlayers`, but `ShowController` in `PresenterCore` "only talks to Player", and Core must not depend on a package that imports AppKit. Recommend a platform-neutral protocol (no thumbnails or views) in Core, with the AppKit-facing extension in Players, and a one-line CLAUDE.md correction.

## Not verified

- Behaviour on macOS 14 or 15, and on Intel.
- XcodeGen (not installed).
- Opening the project in the Xcode GUI, and what Xcode rewrites.
- Window check with a locked or sleeping screen, or over SSH.
- Permission (TCC) behaviour across ad-hoc rebuilds.
- Adding further files to `App/` without a project edit.
- Notarization with these settings (M10).
