<p align="center">
  <img src="docs/icon.png" width="86" alt="">
</p>

<h1 align="center">Nova Island</h1>

<p align="center">
  A native macOS notch app for Codex and Claude Code.<br>
  Check limits, reply to a session, and review commands without leaving your editor.
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#connect-your-tools">Connect your tools</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="CONTRIBUTING.md">Contribute</a>
</p>

<p align="center">
  <img src="docs/usage.png" width="574" alt="Nova Island showing session and weekly limits, estimated API value, live sessions and a 30-day usage chart">
  <br>
  <sub>Usage dashboard with sample data</sub>
</p>

## Install

Nova Island is a **source beta** for macOS 14 or later. You need Swift 5.10 or newer and the macOS SDK. If you don’t have Apple’s Command Line Tools, run `xcode-select --install` and finish the installer first.

```sh
git clone https://github.com/AarshJain1337/nova-island.git
cd nova-island
./Scripts/build-app.sh
open -R "dist/Nova Island.app"
```

1. Finder will select **Nova Island.app**. Drag it to **Applications**, then open it there.
2. Choose **Try a preview** to explore with sample data. Exit preview before connecting a tool.
3. Hover over the notch to open Nova. Click inside to keep it open. Press Escape or click outside to collapse it.

On a Mac without a notch, use the menu-bar icon. Right-click the icon to switch views, enter preview mode, or quit.

## Using Nova

<p align="center">
  <img src="docs/collapsed.png" width="287" alt="Collapsed notch showing one Claude Code request waiting for review">
</p>

An amber count means an agent needs you. **Sessions** puts requests above running turns and chats that are ready for a message. Open a row to inspect the request, send a follow-up, or jump to the original app.

<p align="center">
  <img src="docs/sessions.png" width="48%" alt="Sessions grouped by what needs attention, what is running and recent activity">
  <img src="docs/approval.png" width="48%" alt="A sample command review showing the full command and the Decline and Allow once buttons">
</p>

In **Usage**, the colored bars show the remaining allowance. The white tick shows how much of the reset window is left. Click a provider for reset details. Choose 7, 30, or 90 days, switch between tokens and estimated API value, or scroll down for model and project breakdowns.

API values estimate what the recorded tokens would cost at standard rates. Your subscription bill can differ. [How the estimates work](docs/GUIDE.md#usage-and-estimates)

## Connect your tools

Open the gear, choose **Connect**, review Nova’s hooks in the source tool, and reopen your session.

| Tool | To reply or approve from Nova |
| --- | --- |
| Codex Desktop | Choose **Open Desktop** in Nova and start a local chat in the separate shared profile. Regular private-profile chats open in Desktop for review. |
| Codex CLI | Enable **Live controls** and [connect your terminal to the shared server](docs/GUIDE.md#codex-cli). |
| Claude Code | Choose **Copy command** under **Terminal replies**. Run it in your project and review the development channel consent prompt. Enable **Live limits** for quota readings. |

**Allow once** applies to one pending request in one session. Incomplete or unsupported requests stay in the source app. [View a sample reply screen](docs/reply.png)

Copilot, Cursor, Antigravity, and Superset have experimental activity or handoff support. [Setup, shortcuts, and troubleshooting](docs/GUIDE.md)

## Privacy

Nova reads local tool data and has no analytics backend. Connected providers handle their own sign-in and network requests. **Local usage history** is on by default for connected Codex and Claude tools. You can disable it or exclude projects in Integrations.

Recent-session metadata stays on your Mac. The saved recent list excludes replies and approval details. [Storage, exclusions, and removal](docs/GUIDE.md#local-data) · [Report a security issue privately](SECURITY.md)

## Development

Built with SwiftUI and AppKit, with no third-party Swift package dependencies. Run `swift run nova-checks` to exercise the local test fixtures. See [Contributing](CONTRIBUTING.md) for bridge tests and sample screenshots.

## License

[MIT](LICENSE). Provider icons come from [Lobe Icons](https://github.com/lobehub/lobe-icons) under their [included license](Resources/Providers/LICENSE.txt).
