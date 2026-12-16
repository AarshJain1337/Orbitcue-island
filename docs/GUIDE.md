# Nova Island guide

[Installation](../README.md#install) · [Usage](#usage-and-estimates) · [Troubleshooting](#troubleshooting) · [Local data](#local-data)

## Codex Desktop

1. Open **Integrations** and connect Codex. Review Nova’s hooks in Codex.
2. Choose **Open Desktop** in Nova. This enables live controls, starts the local daemon when needed, and opens a separate Desktop profile.
3. Start a local chat in that window. Choose **Ask for approval** in the chat to request manual review of eligible commands.
4. In Nova, go to **Sessions**. Select a session under **Ready to message**, or open a pending request under **Needs you**.

The normal Desktop profile may use a private server. Nova can show activity from its hooks and open the original chat. Inline controls require a chat on the shared server.

The launcher sets a process-specific WebSocket override for a user-owned Unix socket. It leaves the regular profile’s configuration alone. This depends on the installed Desktop version. Shared controls were tested on Desktop 26.1212.32238 and Codex CLI 0.178.0-alpha.5. If you already have the daemon running, you can launch the profile with `./Scripts/open-codex-shared.sh`.

## Codex CLI

Connect Codex, enable **Live controls**, then run these in your terminal.

```sh
codex app-server daemon start
codex --remote unix://
```

Nova uses the installed CLI to attach to the shared server. When the daemon is unavailable, a standalone App Server can provide limits without session controls.

A follow-up starts a new turn or steers a known running turn. Command decisions are scoped to the original session, connection, and request. Nova can send a single approval or decline and answer supported non-secret questions. File changes, network grants, secret inputs, and incomplete requests stay in the source app.

[Codex App Server](https://developers.openai.com/codex/app-server/) · [Codex hooks](https://developers.openai.com/codex/hooks/)

## Claude Code

**Session activity** comes from Claude Code hooks. Connect Claude Code in Nova, then reopen the session. Sessions launched through VS Code or Claude Desktop use the source app for actions.

**Live limits** uses Claude Code’s status line. Nova can wrap a command-based status line and restore the previous command when you turn it off. Reopen the CLI and run a turn to refresh quota readings. This setting is separate from local usage history.

**Terminal replies** use an opt-in channel. Choose **Copy command** in Nova, review it, and run it in the intended project. Append `--resume <session-uuid>` to resume an exact session. Claude will ask for channel consent. The launcher opts into the development channel using `--dangerously-load-development-channels server:nova-island`. Only grant consent to a build you trust.

A channel request expires after two minutes. Redacted and incomplete tool previews stay in Claude Code. A decision made in the source app can clear the corresponding action in Nova. To use a freshly built helper, restart the channel.

[Claude Code channels](https://code.claude.com/docs/en/channels-reference) · [Status-line fields](https://code.claude.com/docs/en/statusline)

## Other tools

Under **More agents**, you can connect GitHub Copilot in VS Code, Cursor, or Antigravity for session activity and handoff. Nova can also identify Superset as a host through the underlying agent’s launcher environment or parent app. These adapters have fixture coverage and still need live verification.

## Shortcuts

Click inside the island to pin it and give it keyboard focus.

| Keys | Action |
| --- | --- |
| ⌘1 | Usage |
| ⌘2 | Sessions |
| ⌘, | Integrations |
| ⌘R | Refresh connections, limits, and usage |
| ⌘Return | Send a message |
| Escape | Collapse |

Session search appears when there are more than five entries. **Clear recent** hides recent entries in Nova. It leaves the original chats and sessions ready for a message available.

## Usage and estimates

Click a provider to see the last reading and exact reset times. Expired windows wait for a new reading. Hover over a chart bar to inspect a day or click it to hold the selection. The activity grid always covers 13 weeks, independent of the selected chart period. Hover over a square for the provider split.

Nova groups local token records by date, model, and project folder name. It estimates API value from recognized models’ standard input and output prices, including cache reads and writes where recorded. Codex estimates use short-context rates. Long contexts, priority processing, discounts, tool charges, missing logs, and subscriptions can change actual costs.

Unpriced models still count toward token totals. A `≥` prefix indicates partial price coverage. Cache share divides cached input by all input tokens.

[Rate table](../Sources/NovaCore/UsageSummary.swift) · [OpenAI API pricing](https://developers.openai.com/api/docs/pricing?latest-pricing-expanded=true) · [Anthropic pricing](https://platform.claude.com/docs/en/about-claude/pricing)

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| Nova has no Dock window | Look for the capsule icon in the menu bar or hover over the notch. |
| The session appears but there’s no Send button | Verify the session is in the shared Codex profile or an active Claude channel. Resolve pending prompts first. |
| Hooks stopped working after an update or move | Open the copy you want to use, select **Repair** if offered, review hooks again, and reopen the agent. |
| Limits are missing | Check that the provider is signed in. Enable **Live controls** for Codex or **Live limits** for Claude Code. Some plans and tools omit quota data. |
| Usage looks incomplete | Check **Local usage history**, project exclusions, and the selected date range. Refresh with ⌘R. |

## Local data

Nova adds its own commands to the connected tools’ hook configuration. It saves the original file beside it with a `.nova-backup` suffix on first edit. Saving JSON can change formatting or remove comments. Keep configuration files and their backups private.

Nova uses `~/Library/Application Support/Nova Island/` for its event queue, recent metadata, last quota samples, exclusions, and optional shared Desktop profile. The profile can contain authenticated account state. Never publish this folder or attach it to an issue.

- The recent list restores up to 40 entries from the last day, including session IDs, host, directory, title, phase, and timestamps. Messages and request details can pass through local queue files, but are omitted from the saved recent list. Quota samples older than seven days are ignored on launch.
- **Local usage history** reads connected Codex thread metadata and rollout records, plus Claude Code project logs. The chart index stays in memory. Turning history off clears the charts.
- **Excluded projects → Edit list** accepts one case-insensitive project name or path fragment per line. Save and refresh with ⌘R. Blank lines and lines starting with `#` are ignored. This relies on reported paths and encoded Claude folder names. Events without project metadata cannot always be matched. Account-level quotas still reflect the entire account.

### Update or remove Nova

To update a source build, pull the new source, run `./Scripts/build-app.sh`, quit the running app and replace your installed copy in the same location. Restart any Claude channels so they use the new helper.

To remove Nova, disconnect each agent before deleting the bundle. Quit Nova and any separate Desktop profile or terminal channel. Disconnect removes Nova’s hook entries, leaving other commands in place. To clear local Nova data, review its Application Support folder before removing it. This also removes the separate Desktop profile and its local state.
