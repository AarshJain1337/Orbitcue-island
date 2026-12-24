<p align="center">
  <img src="docs/icon.png" width="86" alt="">
</p>

<h1 align="center">OrbitCue</h1>

<p align="center">
  Running several Claude Code or Codex sessions? OrbitCue puts them in your Mac’s notch and shows which one needs you.<br>
  Answer questions, approve a command and check your remaining limits without hunting through windows.
</p>

<p align="center">
  <a href="#install">Download</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="#work-on-a-project">Dev tools</a> ·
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

OrbitCue is an early beta for macOS 14 or later. The download includes Apple silicon and Intel versions, but the Intel one hasn’t been tried on a real Intel Mac yet.

### Download

**[Download OrbitCue 0.3.2](https://github.com/AarshJain1337/Orbitcue-island/releases/download/v0.3.2/OrbitCue-0.3.2-universal-local.zip)** · [Release notes and checksum](https://github.com/AarshJain1337/Orbitcue-island/releases/tag/v0.3.2)

This build isn’t notarized by Apple, so macOS blocks it the first time you open it. To allow it:

1. Unzip the download and drag **OrbitCue.app** to **Applications**.
2. Open OrbitCue. When macOS says it can’t verify the app, close the message without moving the app to the Trash.
3. Go to **System Settings → Privacy & Security**, scroll down to the message about OrbitCue and click **Open Anyway**. Confirm with your password or Touch ID.

You do this once per downloaded version. Only continue if the ZIP came from this repository’s Releases page. If you’d rather not run an unnotarized app, build it yourself.

### Build from source

You need Swift 5.10 or newer and the macOS SDK. If you don’t have Apple’s Command Line Tools, run `xcode-select --install` and finish the installer first.

```sh
git clone https://github.com/AarshJain1337/Orbitcue-island.git
cd Orbitcue-island
./Scripts/build-app.sh
open -R "dist/OrbitCue.app"
```

Finder will select **OrbitCue.app**. Drag it to **Applications**, then open it there.

### First launch

1. Choose **Try a preview** to explore sample data, **Open Dev** to work locally, or **Connect agents** to see real sessions.
2. Hover over the notch to open OrbitCue. Click inside to keep it open. Press Escape or click outside to collapse it.

On a Mac without a notch, use the menu-bar icon. Right-click the icon to switch views, enter preview mode, or quit. You can also quit from the bottom of Integrations.

**Upgrading from an earlier build?** Quit the previous app first. Launch OrbitCue from its permanent location, open the gear, and choose **Repair** for any existing connections. Review the changed commands with `/hooks` in Codex CLI. [Upgrade details](docs/GUIDE.md#update-or-remove-orbitcue)

**Update reminders** start with 0.3.1. The island shows a new version once, when you’re free to review it. Choose **Review update** for instructions or **Remind tomorrow** to come back later. A dot on the gear keeps the update within reach. [How updates work](docs/GUIDE.md#update-or-remove-orbitcue)

## Using OrbitCue

<p align="center">
  <img src="docs/collapsed.png" width="287" alt="Collapsed notch showing two pending requests">
</p>

An amber count means an agent needs you. **Sessions** puts requests above running turns and chats that are ready for a message. Open a row to inspect the request, send a follow-up, or jump to the original app.

Press **⌥ Space** to draft a message from any app. Choose the exact connected chat, review the text, and press **⌘ Return**. The folder menu in the composer also opens project actions.

<p align="center">
  <img src="docs/sessions.png" width="48%" alt="Sessions grouped by what needs attention, what is running and recent activity">
  <img src="docs/approval.png" width="48%" alt="A sample command review showing the full command and the Decline and Allow once buttons">
</p>

In **Usage**, the colored bars show the remaining allowance. Each card shows the age of its readings. Amber marks values at least 15 minutes old. Once the reset time passes, the card hides the old percentage until a new reading arrives. The white tick shows how much of the window remains. Click a provider for reset times and a pace estimate. Choose 7, 30, or 90 days, switch between tokens and estimated API value, or scroll down for model and project breakdowns.

API values estimate what the recorded tokens would cost at standard rates. Your subscription bill can differ. [How the estimates work](docs/GUIDE.md#usage-and-estimates)

When a question arrives, click **Respond** on the dashboard or open **Sessions → Needs you**. Choose an option or enter an answer. The button tells you how it will reach the agent.

<p align="center">
  <img src="docs/question.png" width="48%" alt="Sample Codex question with two options, a text field and Send answer">
  <img src="docs/reply.png" width="48%" alt="Sample Codex reply with session usage and follow-up composer">
</p>

## Work on a project

Open **Dev → Add project** and choose a trusted folder. Git changes, localhost previews, commands, and saved clips work without an AI account.

<p align="center">
  <img src="docs/dev.png" width="48%" alt="Sample project with Git totals, checks, two local servers and deployment results">
  <img src="docs/rescue.png" width="48%" alt="A failed build with a source location and buttons to review a draft for Claude or Codex">
</p>

| Task | How to do it |
| --- | --- |
| Resume work | Choose an editor and optional Terminal, server, or agent sessions in project settings. Click **Launch**. |
| Review changes | Open **Changes** and select a file. OrbitCue warns when active agents report edits to the same file. |
| Manage a port | Open **Localhost** to find the owner, open a preview, or copy its URL. Restart servers started here. |
| Diagnose a failure | Save a build command under **Commands** and click **Run**. **Ask Claude** or **Ask Codex** opens an editable excerpt for review. |
| Follow a deployment | Add a GitHub repository or Vercel project under **Deployments**. Click a run to see its logs at the provider. |
| Reuse text | **Saved clips** keeps only commands, prompts, links, and snippets you choose to save. |

<p align="center">
  <img src="docs/completion.png" width="446" alt="Sample completion alert with observed file count, test results and current Git totals">
  <br>
  <sub>Completion alerts show the evidence available for each turn. Git counts can include other edits to the same files.</sub>
</p>

[Project setup, command monitoring, keyboard shortcuts, and service permissions](docs/GUIDE.md#developer-tools)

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

OrbitCue has no analytics backend. **Local usage history** is on by default for connected Codex and Claude tools. You can turn it off or exclude projects in Integrations. OrbitCue checks GitHub for new versions hourly by default. Turn off **Integrations → Updates → Check automatically** to use manual checks. Deployment tracking is optional. Saved clips and project commands are local plain text. Deployment tokens go into macOS Keychain.

Recent-session metadata stays on your Mac. The saved recent list excludes replies and approval details. [Storage, exclusions, and removal](docs/GUIDE.md#local-data) · [Report a security issue privately](SECURITY.md)

## Development

Built with SwiftUI and AppKit. The default build has no third-party Swift package dependencies. Run `swift run orbitcue-checks` to exercise the local fixtures. See [Contributing](CONTRIBUTING.md) for native panel and integration tests, or the [distribution checklist](docs/RELEASE.md) for the optional signed updater.

## License

[MIT](LICENSE). Provider icons come from [Lobe Icons](https://github.com/lobehub/lobe-icons) under their [included license](Resources/Providers/LICENSE.txt).
