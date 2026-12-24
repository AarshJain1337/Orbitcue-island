# Contributing to OrbitCue

Use a Mac with the Command Line Tools or Xcode and a macOS 14 or newer SDK. The [installation guide](README.md#install) covers a first build.

## Build and test

```sh
./Scripts/build-app.sh debug
swift run orbitcue-checks
"dist/OrbitCue.app/Contents/MacOS/OrbitCue" --check-panel
"dist/OrbitCue.app/Contents/MacOS/OrbitCue" --check-prompt-key
"dist/OrbitCue.app/Contents/MacOS/OrbitCue" --check-developer
swift run orbitcue-checks --local-server
python3 Tests/BridgeChecks.py "dist/OrbitCue.app/Contents/MacOS/orbitcue-bridge"
```

The Swift checks use a local Codex proxy fixture and temporary usage histories. The panel check uses an offscreen macOS window to exercise hover timing, edge clicks, tab switching, and settings with both notch layouts. The bridge checks use a simulated Claude channel, a live hook process, temporary provider directories and Python 3’s standard library. These tests need no provider accounts.

Pull requests run the build, core, local server, developer and bridge checks on GitHub Actions. Run the panel and prompt key checks on your own Mac.

Quit running OrbitCue copies before `--check-prompt-key`. It briefly registers ⌥ Space and exercises the Carbon handler directly inside the test process. Also verify the physical shortcut from another app before release.

The developer check creates a disposable Git repository, starts an ephemeral loopback server, fetches a file, restarts the server, verifies shutdown, and runs successful and failing checks. It exercises deployment transitions and credential rollback with a memory-only fixture. `--local-server` checks stale ownership and termination of a separate test listener. Both require Python 3. The optional `swift run orbitcue-checks --public-project` makes two unauthenticated, read-only requests for OrbitCue’s public GitHub version and workflow runs.

| Directory | What lives there |
| --- | --- |
| [OrbitCue](Sources/OrbitCue) | AppKit panel, SwiftUI views, interaction state and session routing |
| [OrbitCueCore](Sources/OrbitCueCore) | Hook configuration, session state, local event queue, usage index and pricing |
| [OrbitCueCodex](Sources/OrbitCueCodex) | Codex App Server connection and framing |
| [OrbitCueBridge](Sources/OrbitCueBridge) | Hook helper, status line and Claude Code terminal channel |

## Screenshots

A debug build can render OrbitCue’s own views using sample data. It doesn’t need screen recording access or a live session.

```sh
"dist/OrbitCue.app/Contents/MacOS/OrbitCue" --render-previews dist/preview
```

Review each image before copying it to `docs/`. Keep project names, account identifiers, message text and device metadata out of public screenshots. The tall history image shows scrollable content together.

## Changes and bug reports

- Describe the behavior and how to reproduce it. Include macOS, processor architecture and tool versions when relevant.
- Use a disposable project and synthetic payloads for tests. Remove personal paths, tokens and session IDs. Never upload a provider profile, raw transcript, configuration backup or OrbitCue’s Application Support folder.
- Check `git diff --cached` before committing. If [Gitleaks](https://github.com/gitleaks/gitleaks) is installed, `gitleaks git --staged --redact` can help catch credentials.
- Keep changes focused. Include a regression check for behavior changes, and use sample screenshots for visible interface changes.

The [distribution checklist](docs/RELEASE.md) covers universal packaging and public binary verification.
