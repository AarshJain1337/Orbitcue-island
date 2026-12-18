#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

./Scripts/build-app.sh release --universal
bin=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)
"$bin/orbitcue-checks"
app="$PWD/dist/OrbitCue.app"
python3 Tests/BridgeChecks.py "$app/Contents/MacOS/orbitcue-bridge"
for binary in OrbitCue orbitcue-bridge; do
    for architecture in arm64 x86_64; do
        lipo "$app/Contents/MacOS/$binary" -verify_arch "$architecture"
    done
done

version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
label=local
if [ -n "${ORBITCUE_SIGN_IDENTITY:-}" ]; then label=signed; fi
name="OrbitCue-$version-universal-$label.zip"
work=$(mktemp -d "$PWD/dist/.orbitcue-archive.XXXXXX")
trap 'rm -rf "$work"' EXIT
ditto -c -k --norsrc --noextattr --keepParent "$app" "$work/$name"
ditto -x -k "$work/$name" "$work/check"
codesign --verify --all-architectures --deep --strict "$work/check/OrbitCue.app"
cmp "$app/Contents/MacOS/OrbitCue" "$work/check/OrbitCue.app/Contents/MacOS/OrbitCue"
cmp "$app/Contents/MacOS/orbitcue-bridge" "$work/check/OrbitCue.app/Contents/MacOS/orbitcue-bridge"
mv "$work/$name" dist/
(cd dist && shasum -a 256 "$name" >"$name.sha256")
printf '%s\n' "$PWD/dist/$name"
if [ "$label" = local ]; then
    echo "Ad hoc signature for local testing. No notarization submitted."
else
    echo "Signed with the selected identity. No notarization submitted."
fi
