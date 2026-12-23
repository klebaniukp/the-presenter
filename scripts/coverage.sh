#!/bin/bash
# Runs the tests with code coverage and compares each package with its floor in
# scripts/coverage-floors.txt.
#
#   scripts/coverage.sh                      all local packages
#   scripts/coverage.sh PresenterLibrary     one or more by name
#   COVERAGE_FILE_THRESHOLD=95               files below this line % are listed
#
# Exit code: 0 all at or above the floor; 1 a floor was missed; 2 tests failed, a
# report is missing or the floor configuration is wrong. 2 wins over 1.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
root="$(pwd -P)"
threshold="${COVERAGE_FILE_THRESHOLD:-95}"
floors="scripts/coverage-floors.txt"

packages=()
count=0
status=0
if [ "$#" -gt 0 ]; then
    for name in "$@"; do
        case "$name" in
            */*) echo "Unknown package: $name" >&2; exit 2 ;;
        esac
        if [ ! -f "Packages/$name/Package.swift" ]; then echo "Unknown package: $name" >&2; exit 2; fi
        packages[count]="$name"
        count=$((count + 1))
    done
else
    for manifest in Packages/*/Package.swift; do
        [ -f "$manifest" ] || continue
        packages[count]="$(basename "$(dirname "$manifest")")"
        count=$((count + 1))
    done
    # A floor line for a removed package is only an error when all packages are run.
    python3 -I scripts/coverage_report.py --check-floors --root "$root" --floors "$floors" || status=2
fi
if [ "$count" -eq 0 ]; then echo "No packages found"; exit 2; fi

summary=()
for ((i = 0; i < count; i++)); do
    name="${packages[i]}"
    package="Packages/$name"
    echo "==> coverage: $package"
    summary[i]="$name  FAILED"

    # A report left over from an earlier run must never pass, so it is removed first.
    if ! json="$(swift test --package-path "$package" --show-codecov-path)" || [ -z "$json" ] \
        || ! rm -f "$json"; then
        echo "$name: cannot find or remove the coverage report" >&2
        status=2
        continue
    fi
    if ! swift test --package-path "$package" --enable-code-coverage; then
        echo "$name: tests failed" >&2
        status=2
        continue
    fi
    if [ ! -f "$json" ]; then
        echo "$name: no coverage report was written" >&2
        status=2
        continue
    fi

    output="$(python3 -I scripts/coverage_report.py --json "$json" --root "$root" \
        --package "$name" --floors "$floors" --file-threshold "$threshold")"
    result=$?
    [ -z "$output" ] || printf '%s\n' "$output"
    case "$result" in
        0) summary[i]="${output##*$'\n'}" ;;
        1) summary[i]="${output##*$'\n'}"; [ "$status" -eq 2 ] || status=1 ;;
        *) status=2 ;;
    esac
done

echo "==> coverage summary (% of lines, functions, regions)"
printf '%s\n' "${summary[@]}"
exit "$status"
