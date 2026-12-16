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
work=$(mktemp -d "$PWD/dist/.nova-build.XXXXXX")
app="$work/Nova Island.app"
destination="$PWD/dist/Nova Island.app"
cleanup_nova_build() {
    if [ -d "$work/old.app" ] && [ ! -e "$destination" ]; then
        mv "$work/old.app" "$destination"
    fi
    rm -rf "$work"
}
trap cleanup_nova_build EXIT
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Providers" "$work/Nova.iconset"
swift Scripts/make-icon.swift "$work/Nova.iconset"
iconutil -c icns "$work/Nova.iconset" -o "$app/Contents/Resources/Nova.icns"
install -m 755 "$bin/NovaIsland" "$app/Contents/MacOS/NovaIsland"
install -m 755 "$bin/nova-bridge" "$app/Contents/MacOS/nova-bridge"
install -m 644 Scripts/Info.plist "$app/Contents/Info.plist"
install -m 644 Scripts/open-codex-shared.sh "$app/Contents/Resources/open-codex-shared.sh"
install -m 644 Resources/Providers/*.png Resources/Providers/LICENSE.txt "$app/Contents/Resources/Providers/"

NOVA_SIGN_IDENTITY=${NOVA_SIGN_IDENTITY:-}
sign_nova() {
    if [ -n "$NOVA_SIGN_IDENTITY" ]; then
        /usr/bin/codesign --force --sign "$NOVA_SIGN_IDENTITY" --options runtime --timestamp "$1"
    else
        /usr/bin/codesign --force --sign - "$1"
    fi
}
sign_nova "$app/Contents/MacOS/nova-bridge"
sign_nova "$app"
/usr/bin/codesign --verify --all-architectures --deep --strict "$app"

# Stage and sign a complete bundle before swapping out the previous build.
if [ -e "$destination" ]; then
    if [ -L "$destination" ] || [ ! -f "$destination/Contents/MacOS/NovaIsland" ]; then
        echo "Another item occupies the Nova Island build path." >&2
        exit 1
    fi
    mv "$destination" "$work/old.app"
fi
mv "$app" "$destination"
printf '%s\n' "$destination"
