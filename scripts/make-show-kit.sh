#!/bin/bash
# Builds `presenter-fonts` in release mode and puts it into build/show-kit, with the font list and a short note,
# to be copied to a show computer. The folder holds no fonts. See docs/SHOW_COMPUTER.md.
# Usage: scripts/make-show-kit.sh
set -euo pipefail
cd "$(dirname "$0")/.."

package="Packages/PresenterLibrary"
kit="build/show-kit"
fail() { echo "FAIL: $*" >&2; exit 1; }

[ "$#" -eq 0 ] || fail "unknown argument: $1"

echo "==> build"
swift build --package-path "$package" -c release --product presenter-fonts || fail "build failed"
products="$(swift build --package-path "$package" -c release --show-bin-path)" || fail "cannot find the build folder"

mkdir -p "$kit"
cp "$products/presenter-fonts" scripts/show-fonts.txt "$kit/"
cat >"$kit/README.txt" <<'NOTE'
Fonts on a show computer. Open Terminal, go into this folder (type "cd ", drag the folder in, press Return),
then run:

./presenter-fonts check
./presenter-fonts install
./presenter-fonts check --deck "/path/to/talk.pptx"

"check" only reads. "install" downloads Microsoft's Aptos fonts, shows their licence and asks before it
installs them; quit and reopen PowerPoint, Keynote and The Presenter afterwards.
The full page is docs/SHOW_COMPUTER.md in the repository of The Presenter.
NOTE

echo "kit: $kit"
echo "architectures: $(lipo -archs "$kit/presenter-fonts")"
