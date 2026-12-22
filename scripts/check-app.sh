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
# The pid found below must be the one this run started, so no copy may be running yet.
if pgrep -f "$binary" >/dev/null; then fail "the built app is already running, quit it first"; fi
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
