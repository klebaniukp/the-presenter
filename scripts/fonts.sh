#!/bin/bash
# Runs `presenter-fonts` from the sources. `check` reads scripts/show-fonts.txt unless told otherwise.
# Usage: scripts/fonts.sh check [--font NAME]... [--deck FILE.pptx]...
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"

# The working directory stays the caller's, so that relative paths in the arguments mean what they say.
run=(swift run --package-path "$root/Packages/PresenterLibrary" presenter-fonts)
if [ "${1:-}" = "check" ]; then
    shift
    exec "${run[@]}" check --list "$root/scripts/show-fonts.txt" "$@"
fi
exec "${run[@]}" "$@"
