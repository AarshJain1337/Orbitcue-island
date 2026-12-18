#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

configuration=${1:-release}
case "$configuration" in debug|release) ;; *) echo "Use debug or release." >&2; exit 64 ;; esac
if [ "$#" -gt 2 ]; then echo "Usage: build-app.sh [debug|release] [--universal]" >&2; exit 64; fi
case "${2:-}" in
    '') set -- -c "$configuration" ;;
    --universal) set -- -c "$configuration" --arch arm64 --arch x86_64 ;;
    *) echo "Unknown architecture option." >&2; exit 64 ;;
esac

swift build "$@"
bin=$(swift build "$@" --show-bin-path)
plutil -lint Scripts/Info.plist
mkdir -p dist
work=$(mktemp -d "$PWD/dist/.orbitcue-build.XXXXXX")
app="$work/OrbitCue.app"
destination="$PWD/dist/OrbitCue.app"
cleanup_orbitcue_build() {
    if [ -d "$work/old.app" ] && [ ! -e "$destination" ]; then
        mv "$work/old.app" "$destination"
    fi
    rm -rf "$work"
}
trap cleanup_orbitcue_build EXIT
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Providers" "$work/OrbitCue.iconset"
swift Scripts/make-icon.swift "$work/OrbitCue.iconset"
iconutil -c icns "$work/OrbitCue.iconset" -o "$app/Contents/Resources/OrbitCue.icns"
install -m 755 "$bin/OrbitCue" "$app/Contents/MacOS/OrbitCue"
install -m 755 "$bin/orbitcue-bridge" "$app/Contents/MacOS/orbitcue-bridge"
install -m 644 Scripts/Info.plist "$app/Contents/Info.plist"
install -m 644 Scripts/open-codex-shared.sh "$app/Contents/Resources/open-codex-shared.sh"
install -m 644 Resources/Providers/*.png Resources/Providers/LICENSE.txt "$app/Contents/Resources/Providers/"

ORBITCUE_SIGN_IDENTITY=${ORBITCUE_SIGN_IDENTITY:-}
sign_orbitcue() {
    if [ -n "$ORBITCUE_SIGN_IDENTITY" ]; then
        /usr/bin/codesign --force --sign "$ORBITCUE_SIGN_IDENTITY" --options runtime --timestamp "$1"
    else
        /usr/bin/codesign --force --sign - "$1"
    fi
}
sign_orbitcue "$app/Contents/MacOS/orbitcue-bridge"
sign_orbitcue "$app"
/usr/bin/codesign --verify --all-architectures --deep --strict "$app"

# Stage and sign a complete bundle before swapping out the previous build.
if [ -e "$destination" ]; then
    if [ -L "$destination" ] || [ ! -f "$destination/Contents/MacOS/OrbitCue" ]; then
        echo "Another item occupies the OrbitCue build path." >&2
        exit 1
    fi
    mv "$destination" "$work/old.app"
fi
mv "$app" "$destination"
printf '%s\n' "$destination"
