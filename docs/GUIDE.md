# OrbitCue guide

[Installation](../README.md#install) · [Usage](#usage-and-estimates) · [Troubleshooting](#troubleshooting) · [Local data](#local-data)

## Codex Desktop

1. Open **Integrations** and connect Codex. In Codex CLI, enter `/hooks` and review the entries that point to the installed `orbitcue-bridge`. Codex can skip changed commands until you review them.
2. Choose **Open Desktop** in OrbitCue. This enables live controls, starts the local daemon when needed, and opens a separate Desktop profile.
3. Start a local chat in that window. Choose **Ask for approval** in the chat to request manual review of eligible commands.
4. In OrbitCue, go to **Sessions**. Select a session under **Ready to message**, or open a pending request under **Needs you**.

The normal Desktop profile may use a private server. OrbitCue can show activity from its hooks and open the original chat. Use the shared profile for direct replies and approvals. Leave the original profile open if you like.

### Answering questions

Open a prompt from the **Respond** row on Usage or **Needs you** in Sessions. The action depends on how Codex delivered the question.

| Button | What happens |
| --- | --- |
| **Send answer** | OrbitCue answers a structured input request on its original shared connection. |
| **Send as message** | For an asynchronous Desktop question, OrbitCue sends your choice or typed answer as a follow-up in the same shared chat. This can leave Desktop’s original question widget visible. |
| **Copy answer & open Codex** | OrbitCue copies the answer to the system clipboard and opens the private thread. Paste and submit there. This action does not send a message. |

**Desktop questions** needs **Local usage history**. It checks recent local Desktop records for pending questions and their matching replies. An acknowledgement that the question was posted keeps it visible. A matching answer, turn end, cancellation or two-hour expiry clears it. Older questions or records outside the latest 4 MiB when you connect may be missing. Turn off Desktop questions to stop this check. Shared server requests work independently.

The launcher sets a process-specific WebSocket override for a user-owned Unix socket. It leaves the regular profile’s configuration alone. This depends on the installed Desktop version. Shared controls were tested on Desktop 26.1215.22330 and Codex CLI 0.179.0-alpha.5.1. If you already have the daemon running, you can launch the profile with `./Scripts/open-codex-shared.sh`.

## Codex CLI

Connect Codex, enable **Live controls**, then run these in your terminal.

```sh
codex app-server daemon start
codex --remote unix://
```

OrbitCue uses the installed CLI to attach to the shared server. When the daemon is unavailable, a standalone App Server can provide limits without session controls.

A follow-up starts a new turn or steers a known running turn. Command decisions are scoped to the original session, connection, and request. OrbitCue can send a single approval or decline and answer supported non-secret questions. File changes, network grants, secret inputs, and incomplete requests stay in the source app.

[Codex App Server](https://developers.openai.com/codex/app-server/) · [Codex hooks](https://developers.openai.com/codex/hooks/)

## Claude Code

**Session activity** comes from Claude Code hooks. Connect Claude Code in OrbitCue, then reopen the session.

**Inline questions** works with Claude Code’s [AskUserQuestion hook](https://code.claude.com/docs/en/hooks). Select one option, enter your own text where supported, or choose several items on a multi-select prompt. Click **Send answer** to complete that request. Choose **Answer in Claude** to return it to the original tool. This does not require a terminal channel. The hook only handles AskUserQuestion and grants no shell or file permission.

Unanswered prompts return to Claude after 110 seconds. If OrbitCue is closed, previewing sample data, or disconnected, the hook lets Claude handle the question. Embedded clients that skip the hook keep their own prompt.

**Live limits** uses Claude Code’s status line. OrbitCue can wrap a command-based status line and restore the previous command when you turn it off. It reads the plan label from `claude auth status --json` and discards the account output. Reopen the CLI and run a turn to refresh quota readings. This setting is separate from local usage history.

**Terminal replies** use an opt-in channel. Choose **Copy command** in OrbitCue, review it, and run it in the intended project. Append `--resume <session-uuid>` to resume an exact session. Claude will ask for channel consent. The launcher opts into the development channel using `--dangerously-load-development-channels server:orbitcue`. Only grant consent to a build you trust.

A channel request expires after two minutes. Redacted and incomplete tool previews stay in Claude Code. A decision made in the source app can clear the corresponding action in OrbitCue. To use a freshly built helper, restart the channel.

[Claude Code channels](https://code.claude.com/docs/en/channels-reference) · [Status-line fields](https://code.claude.com/docs/en/statusline)

## Other tools

Under **More agents**, you can connect GitHub Copilot in VS Code, Cursor, or Antigravity for session activity and handoff. OrbitCue can also identify Superset as a host through the underlying agent’s launcher environment or parent app. These adapters have fixture coverage and still need live verification.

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

Session search appears when there are more than five entries. **Clear recent** hides recent entries in OrbitCue. It leaves the original chats and sessions ready for a message available.

## Usage and estimates

Click a provider to see the last reading and exact reset times. Expired windows wait for a new reading. Hover over a chart bar to inspect a day or click it to hold the selection. The activity grid always covers 13 weeks, independent of the selected chart period. Hover over a square for the provider split.

The provider cards show quota remaining. Click Codex to see account-wide token totals when the installed CLI returns them. These totals can include other devices and excluded projects. The chart and API estimate use only connected, included logs on this Mac. Click the information button for input, cached input, output, and the estimated cost by provider.

OrbitCue groups usage by local calendar day, model, and project folder name. It subtracts successive cumulative Codex counters and prices each request separately. For supported models such as [GPT-6.3 Astra](https://developers.openai.com/api/docs/models/gpt-6.3-astra) and [GPT-6.2 Sol](https://developers.openai.com/api/docs/models/gpt-6.2-sol), requests above 272,000 input tokens use double the input and cache rates and 1.5 times the output rate. A long conversation alone does not trigger that adjustment.

Claude Code counts include nested agent logs. Repeated blocks of the same response count once. The estimate includes cache reads and writes where recorded. Priority processing, retention settings, discounts, tool charges, missing logs, and subscriptions can change actual costs.

Unpriced models still count toward token totals. A `≥` prefix indicates partial price coverage. Cache share divides cached input by all input tokens.

[Rate table](../Sources/OrbitCueCore/UsageSummary.swift) · [OpenAI API pricing](https://developers.openai.com/api/docs/pricing?latest-pricing-expanded=true) · [Anthropic pricing](https://platform.claude.com/docs/en/about-claude/pricing)

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| OrbitCue has no Dock window | Look for the capsule icon in the menu bar or hover over the notch. |
| The session appears but there’s no Send button | Verify the session is in the shared Codex profile or an active Claude channel. Resolve pending prompts first. |
| Hooks stopped working after an update or move | Open the copy you want to use, select **Repair** if offered, review hooks again, and reopen the agent. |
| A question is missing | Check **Inline questions** for Claude. For Desktop, check **Desktop questions**, local history and exclusions. Refresh after reviewing Codex hooks. Prompts marked secret stay in the source app. |
| Limits are missing | Check that the provider is signed in. Enable **Live controls** for Codex or **Live limits** for Claude Code. Some plans and tools omit quota data. |
| Usage looks incomplete | Check **Local usage history**, project exclusions, and the selected date range. Refresh with ⌘R. |

## Local data

OrbitCue adds its own commands to the connected tools’ hook configuration. It saves the original file beside it with a `.orbitcue-backup` suffix on first edit. Saving JSON can change formatting or remove comments. Keep configuration files and their backups private.

OrbitCue uses `~/Library/Application Support/OrbitCue/` for its event queue, recent metadata, last quota samples, exclusions, and optional shared Desktop profile. The profile can contain authenticated account state. Never publish this folder or attach it to an issue.

- The recent list restores up to 40 entries from the last day, including session IDs, host, directory, title, phase, and timestamps. Messages and request details can pass through local queue files, but are omitted from the saved recent list. Quota samples older than seven days are ignored on launch.
- **Local usage history** reads connected Codex thread metadata and rollout records, plus Claude Code project logs. The chart index and pending Desktop question text stay in memory. Turning history off clears the charts and the Desktop question watcher.
- **Excluded projects → Edit list** accepts one case-insensitive project name or path fragment per line. Save and refresh with ⌘R. Blank lines and lines starting with `#` are ignored. This relies on reported paths and encoded Claude folder names. Events without project metadata cannot always be matched. Account-level quotas still reflect the entire account.

### Update or remove OrbitCue

To update a source build, pull the new source, run `./Scripts/build-app.sh`, quit the running app and replace your installed copy in the same location. Restart any Claude channels so they use the new helper.

When upgrading from the previous beta, quit its app and separate Desktop profile first. OrbitCue adopts existing exclusions, recent metadata, cached limits, and preferences once. It leaves pending actions and messages behind. The optional launcher moves the previous shared Desktop profile on first use. Open **Integrations → Repair** where offered, review changed hooks with `/hooks` in Codex CLI, and reopen your agents. Check the exclusions list before connecting a new tool.

To remove OrbitCue, disconnect each agent before deleting the bundle. Quit OrbitCue and any separate Desktop profile or terminal channel. Disconnect removes OrbitCue’s hook entries, leaving other commands in place. To clear local OrbitCue data, review its Application Support folder before removing it. This also removes the separate Desktop profile and its local state.
