# Contributing to Nova Island

Use a Mac with the Command Line Tools or Xcode and a macOS 14 or newer SDK. The [installation guide](README.md#install) covers a first build.

## Build and test

```sh
./Scripts/build-app.sh debug
swift run nova-checks
python3 Tests/BridgeChecks.py "dist/Nova Island.app/Contents/MacOS/nova-bridge"
```

The Swift checks use a local Codex proxy fixture and temporary usage histories. The bridge checks use a simulated Claude channel, temporary provider directories and Python 3’s standard library. Neither suite needs a provider account.

| Directory | What lives there |
| --- | --- |
| [NovaIsland](Sources/NovaIsland) | AppKit panel, SwiftUI views, interaction state and session routing |
| [NovaCore](Sources/NovaCore) | Hook configuration, session state, local event queue, usage index and pricing |
| [NovaCodex](Sources/NovaCodex) | Codex App Server connection and framing |
| [NovaBridge](Sources/NovaBridge) | Hook helper, status line and Claude Code terminal channel |

## Screenshots

A debug build can render Nova’s own views using sample data. It doesn’t need screen recording access or a live session.

```sh
"dist/Nova Island.app/Contents/MacOS/NovaIsland" --render-previews dist/preview
```

Review each image before copying it to `docs/`. Keep project names, account identifiers, message text and device metadata out of public screenshots. The tall history image shows scrollable content together.

## Changes and bug reports

- Describe the behavior and how to reproduce it. Include macOS, processor architecture and tool versions when relevant.
- Use a disposable project and synthetic payloads for tests. Remove personal paths, tokens and session IDs. Never upload a provider profile, raw transcript, configuration backup or Nova’s Application Support folder.
- Check `git diff --cached` before committing. If [Gitleaks](https://github.com/gitleaks/gitleaks) is installed, `gitleaks git --staged --redact` can help catch credentials.
- Keep changes focused. Include a regression check for behavior changes, and use sample screenshots for visible interface changes.

The [distribution checklist](docs/RELEASE.md) covers universal packaging and public binary verification.
