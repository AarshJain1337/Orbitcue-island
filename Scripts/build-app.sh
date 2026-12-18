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
ORBITCUE_SIGN_IDENTITY=${ORBITCUE_SIGN_IDENTITY:-}
archive=${ORBITCUE_SPARKLE_ARCHIVE:-}
feed=${ORBITCUE_FEED_URL:-}
public_key=${ORBITCUE_ED_PUBLIC_KEY:-}
if [ -n "$archive$feed$public_key" ]; then
    case "$ORBITCUE_SIGN_IDENTITY" in
        "Developer ID Application: "*) ;;
        *) echo "The updater requires a Developer ID Application certificate." >&2; exit 64 ;;
    esac
    if [ ! -f "$archive" ]; then echo "Set ORBITCUE_SPARKLE_ARCHIVE to Sparkle-2.11.0.tar.xz." >&2; exit 64; fi
    python3 - "$feed" "$public_key" <<'PY'
from base64 import b64decode
from urllib.parse import urlsplit
import sys
try:
    url = urlsplit(sys.argv[1])
    if (url.scheme != "https" or not url.hostname or not url.path or url.username is not None
            or url.password is not None or url.query or url.fragment or url.port not in (443, None)
            or any(c.isspace() or ord(c) < 32 for c in sys.argv[1]) or "\\" in sys.argv[1]):
        raise ValueError
    if len(b64decode(sys.argv[2], validate=True)) != 32:
        raise ValueError
except ValueError:
    sys.exit("Provide an HTTPS feed URL and a 32-byte base64 public Ed25519 key.")
PY
    # The release archive and its license stay outside the source tree.
    digest=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
    if [ "$(shasum -a 256 < "$archive" | awk '{print $1}')" != "$digest" ]; then
        echo "Unexpected Sparkle archive checksum." >&2
        exit 65
    fi
    mkdir "$work/sparkle"
    tar -xJf "$archive" -C "$work/sparkle" Sparkle.framework LICENSE
    codesign --verify --all-architectures --strict --deep "$work/sparkle/Sparkle.framework"
    set -- "$@" -Xswiftc -DORBITCUE_SPARKLE -Xswiftc "-F$work/sparkle" \
        -Xlinker "-F$work/sparkle" -Xlinker -rpath -Xlinker '@executable_path/../Frameworks'
fi
swift build "$@"
bin=$(swift build "$@" --show-bin-path)
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Providers" "$work/OrbitCue.iconset"
swift Scripts/make-icon.swift "$work/OrbitCue.iconset"
iconutil -c icns "$work/OrbitCue.iconset" -o "$app/Contents/Resources/OrbitCue.icns"
install -m 755 "$bin/OrbitCue" "$app/Contents/MacOS/OrbitCue"
install -m 755 "$bin/orbitcue-bridge" "$app/Contents/MacOS/orbitcue-bridge"
install -m 644 Scripts/Info.plist "$app/Contents/Info.plist"
install -m 644 Scripts/open-codex-shared.sh "$app/Contents/Resources/open-codex-shared.sh"
install -m 644 Resources/Providers/*.png Resources/Providers/LICENSE.txt "$app/Contents/Resources/Providers/"

sign_orbitcue() {
    if [ -n "$ORBITCUE_SIGN_IDENTITY" ]; then
        /usr/bin/codesign --force --sign "$ORBITCUE_SIGN_IDENTITY" --options runtime --timestamp "$1"
    else
        /usr/bin/codesign --force --sign - "$1"
    fi
}
if [ -n "$archive" ]; then
    framework="$app/Contents/Frameworks/Sparkle.framework"
    mkdir -p "$app/Contents/Frameworks"
    ditto --norsrc --noextattr "$work/sparkle/Sparkle.framework" "$framework"
    install -m 644 "$work/sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
    plist="$app/Contents/Info.plist"
    plutil -insert SUFeedURL -string "$feed" "$plist"
    plutil -insert SUPublicEDKey -string "$public_key" "$plist"
    plutil -insert SUEnableAutomaticChecks -bool NO "$plist"
    plutil -insert SUAllowsAutomaticUpdates -bool YES "$plist"
    plutil -insert SUVerifyUpdateBeforeExtraction -bool YES "$plist"
    plutil -insert SURequireSignedFeed -bool YES "$plist"
    plutil -insert SURequireFeedBundleIdentifier -bool YES "$plist"
    plutil -insert SUSignedFeedFailureExpirationInterval -integer 0 "$plist"
    nested="$framework/Versions/B"
    sign_orbitcue "$nested/XPCServices/Installer.xpc"
    codesign --force --sign "$ORBITCUE_SIGN_IDENTITY" --options runtime --timestamp \
        --preserve-metadata=entitlements "$nested/XPCServices/Downloader.xpc"
    sign_orbitcue "$nested/Autoupdate"
    sign_orbitcue "$nested/Updater.app"
    sign_orbitcue "$framework"
fi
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
