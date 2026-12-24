# Distribution checklist for 0.3.2

The local beta contains a universal macOS app and helper. Both target macOS 14. The shipped executable is a menu-bar app, so there is no Dock window.

## Announce a source update

1. In `Scripts/Info.plist` increase `CFBundleShortVersionString` for a new version and increment the numeric `CFBundleVersion`. Increment only the build for a rebuild. Keep the Claude channel’s `serverInfo.version` aligned with the public version.
2. Run the build and verification steps in [Contributing](../CONTRIBUTING.md#build-and-test). Confirm the new version is ready for source users before updating `main`.
3. Once the change reaches `main`, run `swift run orbitcue-checks --public-project` to check the public version GitHub serves. Allow for CDN caching. Users with automatic checks enabled see the reminder on their next check. The source reminder does not depend on a GitHub Release, tag, webhook or signing key.

## Validate the build

- Build in a fresh checkout using `./Scripts/package-release.sh` with Swift, the macOS SDK, and Python 3 available. The script signs the helper before the app and verifies the unzipped bundle.
- Check the ZIP with `shasum -a 256 -c <archive>.sha256` from `dist`.
- Run the [debug panel check](../CONTRIBUTING.md#build-and-test). Verify the first click, rapid re-entry during collapse, and switching tabs with both layouts.
- Run `--check-developer` and `--local-server` as described in Contributing. Test ⌥ Space with another app focused. Verify that a draft is never rerouted after disconnection. Check actual deployment status updates with test accounts before advertising a verified integration.
- On a fresh Mac account, launch the installed copy before connecting any tools. Verify the welcome panel, sample preview, first connection, moving OrbitCue and repairing hooks, disconnect and removal.
- Test the notch and menu-bar fallback, hovering, click to pin, Escape, outside click, multiple displays, Reduce Motion and sleep/wake. Exercise both processor architectures when advertising full support.
- Use disposable project folders for live checks. Send a harmless follow-up in a shared Codex Desktop chat, verify the response and approve one scoped command. Confirm that a decision made in the source app removes the action in OrbitCue. Repeat with the Claude Code terminal channel. Verify handoff from a private Desktop chat.
- Confirm the provider settings backup, exclusions, disabled history, accurate reset behavior and the absence of message text in the recent-session cache. Never distribute a real user profile or local session fixtures.
- In one disposable chat per provider, answer a question through OrbitCue. Confirm the provider received the selection. Check that closing OrbitCue hands an unanswered Claude prompt back to its source.

## Publish an unnotarized pre-release

Without a Developer ID certificate, the ad hoc `-local.zip` can go out as a GitHub **pre-release** for beta testers.

1. Package from a fresh clone of the commit you will tag. Check the ZIP with its `.sha256` file.
2. In the release notes, say that the build isn’t notarized and that macOS will block the first launch. Link the [steps for Open Anyway](../README.md#download). Never tell people to disable Gatekeeper or remove the quarantine attribute.
3. Upload the ZIP and its checksum, then update the download link in the README.
4. If `Scripts/Info.plist` has a new version, publish the release before that change reaches `main`. The reminder in the app follows `main`, not the release.

## Sign and notarize a public download

The default `-local.zip` has an ad hoc signature. A local signature check only establishes bundle integrity. A stable public download needs an appropriate Developer ID signature and notarization. Follow [Apple's notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

1. Use a Mac with a valid **Developer ID Application** identity and a configured `notarytool` Keychain profile. Verify the intended signing identity with `security find-identity -v -p codesigning`.
2. Run the release script with `ORBITCUE_SIGN_IDENTITY` set to the identity's exact name or fingerprint. The signing path uses the hardened runtime and a secure timestamp. Inspect the resulting `-signed.zip` before uploading.
3. Submit the signed archive to Apple only when authorized. Check that the returned status is `Accepted`. Resolve any issues in the notarization log first.
4. Staple the accepted ticket to the app, verify it and make a **new** archive containing the stapled copy. Recompute its checksum. The ZIP submitted for notarization does not include the later staple.

```sh
export ORBITCUE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
./Scripts/package-release.sh
cd dist
xcrun notarytool submit OrbitCue-0.3.2-universal-signed.zip --keychain-profile "OrbitCue" --wait
```

After acceptance, run the final checks.

```sh
xcrun stapler staple "OrbitCue.app"
xcrun stapler validate "OrbitCue.app"
codesign --verify --all-architectures --deep --strict "OrbitCue.app"
spctl --assess --type execute --verbose=4 "OrbitCue.app"
ditto -c -k --keepParent "OrbitCue.app" OrbitCue-0.3.2-universal.zip
shasum -a 256 OrbitCue-0.3.2-universal.zip > OrbitCue-0.3.2-universal.zip.sha256
```

Download the final archive on a separate Mac and verify first launch with Gatekeeper enabled. Record the tested OS, architecture, provider versions and results before publishing. Keep credentials, Keychain profiles and signing material out of source control.

## Optional signed updater

The default build reads the version in the public source tree. To distribute self-updating builds, obtain [Sparkle 2.11.0](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0) from the official release page. The build script verifies the SHA-256 digest of `Sparkle-2.11.0.tar.xz` before extraction. The framework, tools, and private signing material belong outside the checkout.

Follow [Sparkle’s signing instructions](https://sparkle-project.org/documentation/) to generate and back up an Ed25519 key. Use the public half only in the build. Keep the private key in the release Keychain. Set the following environment variables before invoking the packaging script.

| Variable | Value |
| --- | --- |
| `ORBITCUE_SIGN_IDENTITY` | Exact Developer ID Application certificate name |
| `ORBITCUE_SPARKLE_ARCHIVE` | Path to the official `Sparkle-2.11.0.tar.xz` |
| `ORBITCUE_FEED_URL` | Public HTTPS URL for the signed appcast, without credentials or query parameters |
| `ORBITCUE_ED_PUBLIC_KEY` | Base64-encoded 32-byte public Ed25519 key |

1. Increment `CFBundleVersion` for every release. Run `./Scripts/package-release.sh`. Verify the signed bundle contains Sparkle, its license and the intended public feed settings.
2. Notarize, staple and rearchive as above. Put the final archive in the release directory used to generate the appcast.
3. Use the matching Sparkle `bin/generate_appcast` with that directory and your HTTPS download prefix. Keep the signed appcast, archives and associated release notes together. Regenerate signatures after edits.
4. Test a real update from the previous signed build, including relaunch, bundle identity, consent, pending tasks, hook paths and Keychain access. Test invalid signatures and a feed for another bundle. Publish only after validation.

OrbitCue requests signed feeds with matching bundle identity and verification before extraction. Automatic checks and downloads are opt-in. Review [Sparkle settings](https://sparkle-project.org/documentation/customization/) before rotating keys. Keep a recovery copy of the private key. This configuration disables the signed-feed failure expiration fallback.
