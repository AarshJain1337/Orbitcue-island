<p align="center">
  <img src="docs/icon.png" width="86" alt="">
</p>

<h1 align="center">OrbitCue</h1>

<p align="center">
  A native macOS notch app for Codex and Claude Code.<br>
  Check limits, answer questions, and review commands without leaving your editor.
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#connect-your-tools">Connect your tools</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="CONTRIBUTING.md">Contribute</a>
</p>

<p align="center">
  <img src="docs/usage.png" width="574" alt="OrbitCue showing session and weekly limits, estimated API value, live sessions and a 30-day usage chart">
  <br>
  <sub>Usage dashboard with sample data</sub>
</p>

**Original interface by [Vorssaint](https://vorssaint.com/).** OrbitCue closely recreates their Dynamic Island interface, including the notch layout, paired quota cards, stacked usage chart, rankings, and activity grid. The SwiftUI and AppKit implementation is independent of Vorssaint.

## Install

OrbitCue is a **source beta** for macOS 14 or later. You need Swift 5.10 or newer and the macOS SDK. If you don’t have Apple’s Command Line Tools, run `xcode-select --install` and finish the installer first.

```sh
git clone https://github.com/AarshJain1337/Orbitcue-island.git
cd Orbitcue-island
./Scripts/build-app.sh
open -R "dist/OrbitCue.app"
```

1. Finder will select **OrbitCue.app**. Drag it to **Applications**, then open it there.
2. Choose **Try a preview** to explore with sample data. Exit preview before connecting a tool.
3. Hover over the notch to open OrbitCue. Click inside to keep it open. Press Escape or click outside to collapse it.

On a Mac without a notch, use the menu-bar icon. Right-click the icon to switch views, enter preview mode, or quit. You can also quit from the bottom of Integrations.

**Upgrading from an earlier build?** Quit the previous app first. Launch OrbitCue from its permanent location, open the gear, and choose **Repair** for any existing connections. Review the changed commands with `/hooks` in Codex CLI. [Upgrade details](docs/GUIDE.md#update-or-remove-orbitcue)

## Using OrbitCue

<p align="center">
  <img src="docs/collapsed.png" width="287" alt="Collapsed notch showing two pending requests">
</p>

An amber count means an agent needs you. **Sessions** puts requests above running turns and chats that are ready for a message. Open a row to inspect the request, send a follow-up, or jump to the original app.

<p align="center">
  <img src="docs/sessions.png" width="48%" alt="Sessions grouped by what needs attention, what is running and recent activity">
  <img src="docs/approval.png" width="48%" alt="A sample command review showing the full command and the Decline and Allow once buttons">
</p>

In **Usage**, the colored bars show the remaining allowance. The white tick shows how much of the reset window is left. Click a provider for reset details. Choose 7, 30, or 90 days, switch between tokens and estimated API value, or scroll down for model and project breakdowns.

API values estimate what the recorded tokens would cost at standard rates. Your subscription bill can differ. [How the estimates work](docs/GUIDE.md#usage-and-estimates)

When a question arrives, click **Respond** on the dashboard or open **Sessions → Needs you**. Choose an option or enter an answer. The button tells you how it will reach the agent.

<p align="center">
  <img src="docs/question.png" width="48%" alt="Sample Codex question with two options, a text field and Send answer">
  <img src="docs/reply.png" width="48%" alt="Sample Codex reply with session usage and follow-up composer">
</p>

## Connect your tools

Open the gear, choose **Connect**, review OrbitCue’s hooks in the source tool, and reopen your session.

| Tool | To reply or approve from OrbitCue |
| --- | --- |
| Codex Desktop | Review `/hooks` in Codex CLI. Choose **Open Desktop** in OrbitCue and start a local chat in the separate shared profile for replies and approvals. Private chats support **Copy answer & open Codex**. Paste and submit in Desktop. |
| Codex CLI | Enable **Live controls** and [connect your terminal to the shared server](docs/GUIDE.md#codex-cli). |
| Claude Code | Reopen Claude Code after connecting. **Inline questions** handles supported prompts. For chat replies and approvals use **Terminal replies → Copy command**, run it in your project, and review the channel consent prompt. Turn on **Live limits** for quotas. |

**Allow once** applies to one pending request in one session. Incomplete or unsupported requests stay in the source app. [How each connection works](docs/GUIDE.md)

Copilot, Cursor, Antigravity, and Superset have experimental activity or handoff support. [Setup, shortcuts, and troubleshooting](docs/GUIDE.md)

## Privacy

OrbitCue reads local tool data and has no analytics backend. Connected providers handle their own sign-in and network requests. **Local usage history** is on by default for connected Codex and Claude tools. You can disable it or exclude projects in Integrations.

Recent-session metadata stays on your Mac. The saved recent list excludes replies and approval details. [Storage, exclusions, and removal](docs/GUIDE.md#local-data) · [Report a security issue privately](SECURITY.md)

## Development

Built with SwiftUI and AppKit, with no third-party Swift package dependencies. Run `swift run orbitcue-checks` to exercise the local test fixtures. See [Contributing](CONTRIBUTING.md) for bridge tests and sample screenshots.

## License

[MIT](LICENSE). Provider icons come from [Lobe Icons](https://github.com/lobehub/lobe-icons) under their [included license](Resources/Providers/LICENSE.txt).
