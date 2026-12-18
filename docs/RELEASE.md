# Distribution checklist for 0.2.1

The local beta contains a universal macOS app and helper. Both target macOS 14. The shipped executable is a menu-bar app, so there is no Dock window.

## Validate the build

- Build in a fresh checkout using `./Scripts/package-release.sh` with Swift, the macOS SDK, and Python 3 available. The script signs the helper before the app and verifies the unzipped bundle.
- Check the ZIP with `shasum -a 256 -c <archive>.sha256` from `dist`.
- Run the [debug panel check](../CONTRIBUTING.md#build-and-test). Verify the first click, rapid re-entry during collapse, and switching tabs with both layouts.
- On a fresh Mac account, launch the installed copy before connecting any tools. Verify the welcome panel, sample preview, first connection, moving OrbitCue and repairing hooks, disconnect and removal.
- Test the notch and menu-bar fallback, hovering, click to pin, Escape, outside click, multiple displays, Reduce Motion and sleep/wake. Exercise both processor architectures when advertising full support.
- Use disposable project folders for live checks. Send a harmless follow-up in a shared Codex Desktop chat, verify the response and approve one scoped command. Confirm that a decision made in the source app removes the action in OrbitCue. Repeat with the Claude Code terminal channel. Verify handoff from a private Desktop chat.
- Confirm the provider settings backup, exclusions, disabled history, accurate reset behavior and the absence of message text in the recent-session cache. Never distribute a real user profile or local session fixtures.
- In one disposable chat per provider, answer a question through OrbitCue. Confirm the provider received the selection. Check that closing OrbitCue hands an unanswered Claude prompt back to its source.

## Sign and notarize a public download

The default `-local.zip` has an ad hoc signature. A local signature check only establishes bundle integrity. A public download still needs an appropriate Developer ID signature and notarization. Follow [Apple's notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

1. Use a Mac with a valid **Developer ID Application** identity and a configured `notarytool` Keychain profile. Verify the intended signing identity with `security find-identity -v -p codesigning`.
2. Run the release script with `ORBITCUE_SIGN_IDENTITY` set to the identity's exact name or fingerprint. The signing path uses the hardened runtime and a secure timestamp. Inspect the resulting `-signed.zip` before uploading.
3. Submit the signed archive to Apple only when authorized. Check that the returned status is `Accepted`. Resolve any issues in the notarization log first.
4. Staple the accepted ticket to the app, verify it and make a **new** archive containing the stapled copy. Recompute its checksum. The ZIP submitted for notarization does not include the later staple.

```sh
export ORBITCUE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
./Scripts/package-release.sh
cd dist
xcrun notarytool submit OrbitCue-0.2.1-universal-signed.zip --keychain-profile "OrbitCue" --wait
```

After acceptance, run the final checks.

```sh
xcrun stapler staple "OrbitCue.app"
xcrun stapler validate "OrbitCue.app"
codesign --verify --all-architectures --deep --strict "OrbitCue.app"
spctl --assess --type execute --verbose=4 "OrbitCue.app"
ditto -c -k --keepParent "OrbitCue.app" OrbitCue-0.2.1-universal.zip
shasum -a 256 OrbitCue-0.2.1-universal.zip > OrbitCue-0.2.1-universal.zip.sha256
```

Download the final archive on a separate Mac and verify first launch with Gatekeeper enabled. Record the tested OS, architecture, provider versions and results before publishing. Keep credentials, Keychain profiles and signing material out of source control.
