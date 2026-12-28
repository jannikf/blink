#!/bin/bash
#
# Package Blink.app as a disk image with the illustrated drag-to-Applications window.
#
#   scripts/make-dmg.sh <volume name> <output.dmg>
#
# Doesn't sign or notarize; scripts/release.sh does. To preview the window:
#   ./build.sh && scripts/make-dmg.sh "Blink" .build/preview.dmg && open .build/preview.dmg

set -euo pipefail
cd "$(dirname "$0")/.."

VOLUME="${1:?usage: scripts/make-dmg.sh <volume name> <output.dmg>}"
OUTPUT="${2:?usage: scripts/make-dmg.sh <volume name> <output.dmg>}"

# dmgbuild writes Finder's layout file directly, so this works without a logged-in Finder (CI).
VENV=".build/dmg-venv"
if ! cmp -s scripts/dmg-requirements.txt "$VENV/installed.txt"; then
    # Needs Python 3.10+; the one that comes with Xcode is 3.9.
    PYTHON=""
    for candidate in python3 /opt/homebrew/bin/python3 /usr/local/bin/python3; do
        if "$candidate" -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; then
            PYTHON="$candidate"
            break
        fi
    done
    if [ -z "$PYTHON" ]; then
        echo "Building the disk image needs Python 3.10 or later (brew install python)." >&2
        exit 1
    fi
    rm -rf "$VENV"
    "$PYTHON" -m venv "$VENV"
    "$VENV/bin/python" -m pip install --quiet --disable-pip-version-check \
        --require-hashes --only-binary :all: -r scripts/dmg-requirements.txt
    cp scripts/dmg-requirements.txt "$VENV/installed.txt"
fi

rm -f "$OUTPUT"
"$VENV/bin/python" -m dmgbuild -s scripts/dmg-settings.py "$VOLUME" "$OUTPUT"
