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
