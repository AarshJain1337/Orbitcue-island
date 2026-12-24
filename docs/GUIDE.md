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

Read the **Command** box before choosing **Allow once**. The quote above it is the agent’s explanation and may be misleading. OrbitCue displays the provider’s command verbatim, alongside the working directory and environment when supplied. Explanations, command summaries and older saved events without a command cannot enable approval.

[Codex App Server](https://developers.openai.com/codex/app-server/) · [Codex hooks](https://developers.openai.com/codex/hooks/)

## Claude Code

**Session activity** comes from Claude Code hooks. Connect Claude Code in OrbitCue, then reopen the session.

**Inline questions** works with Claude Code’s [AskUserQuestion hook](https://code.claude.com/docs/en/hooks). Select one option, enter your own text where supported, or choose several items on a multi-select prompt. Click **Send answer** to complete that request. Choose **Answer in Claude** to return it to the original tool. This does not require a terminal channel. The hook only handles AskUserQuestion and grants no shell or file permission.

Unanswered prompts return to Claude after 110 seconds. If OrbitCue is closed, previewing sample data, or disconnected, the hook lets Claude handle the question. Embedded clients that skip the hook keep their own prompt.

**Live limits** uses [Claude Code’s status line](https://code.claude.com/docs/en/statusline). OrbitCue can wrap a command-based status line and restore the previous command when you turn it off. Claude sends eligible windows after an API response and may omit either one. Reopen Claude Code after enabling the integration and run a turn. This setting is independent of local usage history.

**Claude has no supported background refresh in the tested CLI (2.1.353).** The [interactive `/usage` view](https://code.claude.com/docs/en/commands) shows plan limits. `/status` shows account and connection information. The [CLI](https://code.claude.com/docs/en/cli-reference) exposes a sign-in and plan check via `claude auth status --json`. OrbitCue discards its output after reading the plan. We found no documented standalone quota command or supported local quota cache. Refreshing OrbitCue won’t spend a turn, read authentication tokens, or query private endpoints. If the card is old, use `/usage` to check directly or run a Claude Code turn for the next status-line reading.

**Terminal replies** use an opt-in channel. Choose **Copy command** in OrbitCue, review it, and run it in the intended project. Append `--resume <session-uuid>` to resume an exact session. Claude will ask for channel consent. The launcher opts into the development channel using `--dangerously-load-development-channels server:orbitcue`. Only grant consent to a build you trust.

A channel request expires after two minutes. OrbitCue accepts only complete Bash requests with a single command in the tool arguments. Other tools, sandbox overrides, and ambiguous or redacted previews stay in Claude Code. **Channel folder** is where the channel started. A shell can change directories during the session. A decision made in the source app can clear the corresponding action in OrbitCue. To use a freshly built helper, restart the channel.

[Claude Code channels](https://code.claude.com/docs/en/channels-reference) · [Status-line fields](https://code.claude.com/docs/en/statusline)

## Other tools

Under **More agents**, you can connect GitHub Copilot in VS Code, Cursor, or Antigravity for session activity and handoff. OrbitCue can also identify Superset as a host through the underlying agent’s launcher environment or parent app. These adapters have fixture coverage and still need live verification.

## Developer tools

Choose **Dev → Add project**, select a trusted project folder, and save. Use the folder menu to switch projects or add another. The sliders button opens settings. You can save up to 50 projects.

### Launch and commands

**Launch** opens the selected editor or Finder. You can include Terminal, the development server, and the latest matching agent session. Select **Open one session per connected tool** for multiple agents. Where a tool cannot address an individual chat, OrbitCue brings the host app forward.

In **Commands**, enter the program and its arguments, for example `npm run dev` and `swift test`. Use quotes for spaces. Enter one command per field. Pipes, redirects, variable expansion, and shell startup files aren’t part of the launcher. Use an absolute program path if the GUI can’t find a tool. Project scripts execute as your Mac account. Review unfamiliar scripts before using them. Saving a project never runs a command.

**Start server** and **Run** execute in that folder. **Stop** interrupts an active task. Checks have a one-hour timeout. Keep servers in the foreground so OrbitCue can manage their lifetime. At quit, OrbitCue asks before stopping active tasks.

### Servers and ports

**Localhost** shows development listeners owned by your Mac account. Search by port, folder or process to identify other listeners. The arrow opens the local HTTP URL. The copy button copies it. A server that requires HTTPS or a non-HTTP client may need a different URL.

If you know which port a server will use, enter it under **Project settings → Commands**. OrbitCue checks for a visible listener on that port before starting a server, and shows the owner when another project is using it. Another process can still claim the port between the check and launch. Configure the actual port in the command or project itself. Leave the field empty for a server that chooses a random port.

Restart is available only for servers started here. For an external development process, confirm the name, folder and process ID before stopping it. OrbitCue rechecks the owner, process start time and listening socket before requesting termination. Stopping a process can close multiple ports. Listeners owned by another user or outside the supported local addresses may be absent.

### Checks and error rescue

To follow a non-interactive command from a terminal, open **Dev → Checks → Copy command**. Without a saved project, use **Dev → Watch a command**. Replace `swift test` with your program and arguments. For an installation in your own Applications folder, use

```sh
"$HOME/Applications/OrbitCue.app/Contents/MacOS/orbitcue-bridge" run -- swift test
```

The helper forwards standard output, standard error and the exit status. OrbitCue keeps a bounded output tail for diagnosis and includes an excerpt on failure. It never reads unrelated terminal output. Recognized test invocations require an exit result. A passing command alone cannot establish that a particular number of tests ran.

Select **Ask Claude** or **Ask Codex** to review a draft for a matching live project session. Remove sensitive text or untrusted instructions before sending. Automatic redaction can miss secrets. When a file location is recognized, select it to open the source. Cursor and VS Code support line jumps.

<p align="center">
  <img src="changes.png" width="48%" alt="Branch, changed files and tracked line counts">
  <img src="prompt.png" width="48%" alt="Quick prompt with sample destination and editable message">
</p>

### Git and overlapping edits

**Changes** lists staged, unstaged and untracked files in the chosen folder. Counts compare tracked content to HEAD, or the empty tree for a new repository. Renames appear as a deletion and an addition. Binary, sensitive, excluded and oversized content has limited or no preview. Selecting a text file opens a read-only patch. The list refreshes while visible. Return to the list and reopen a patch to get the latest version.

OrbitCue resolves Git’s global `core.excludesFile` once at the first scan. Without that setting it uses `$XDG_CONFIG_HOME/git/ignore` or `~/.config/git/ignore`. Changes to the ignore file’s contents apply on the next scan. Restart OrbitCue if you change the configured path.

OrbitCue disables repository filter commands. For paths marked `filter=lfs`, it compares local files to standard [Git LFS v1 pointers](https://github.com/git-lfs/git-lfs/blob/main/docs/spec.md) in the index. Matching files disappear from unstaged changes. Staged edits, changed assets and unverifiable pointers remain visible as binary entries, without line counts or text previews. This check neither downloads objects nor requires a Git LFS installation.

Completion alerts appear briefly when the panel is collapsed. Hover over an alert to keep it open. **Sessions** keeps the details. The file list and test result come from tool events. Git totals cover current tracked changes to reported files in a saved project, including changes by other people or tools. Only actual reports of the same path from two active sessions trigger an overlap warning. Editors, background scripts, or agents that omit file events can make changes without a warning.

### Deployment tracking

In project settings, choose **Deployments**. Enter either service or both.

- **GitHub Actions** takes `owner/repository`. Public repositories usually work without a token. For private repositories use a fine-grained token with Actions read access scoped to the repository. [GitHub workflow runs](https://docs.github.com/en/rest/actions/workflow-runs#list-workflow-runs-for-a-repository)
- **Vercel** takes a project name or ID, a read token for that project and, when necessary, a team ID. [Vercel deployment listing](https://vercel.com/docs/rest-api/reference/endpoints/deployments/list-deployments)

OrbitCue reads up to five results per service for the selected project about every three minutes, including while collapsed. A manual refresh requests newer results. Initial results are quiet. Subsequent completions and failures can trigger an alert. Select a result to open its provider page. OrbitCue never deploys, cancels, or reruns a build.

Tokens are stored separately per provider and project in macOS Keychain. Leave a token blank to keep it, choose **Clear token** to remove it, or clear the service identifier to disconnect. If a rebuilt app cannot read an existing item, re-enter the token in project settings.

### Saved clips

Choose **Saved clips → Save text**. Enter a title and text, or explicitly choose **Paste text**. Clips are shared across projects on this Mac. Search by title, kind or content. Copy a clip, use it as an editable prompt, or select the row to edit or delete it. OrbitCue saves up to 50 clips of 12,000 bytes each and never monitors clipboard changes.

## Shortcuts

Click inside the island to pin it and give it keyboard focus.

| Keys | Action |
| --- | --- |
| ⌘1 | Usage |
| ⌘2 | Sessions |
| ⌘3 | Dev |
| ⌥ Space | Open or close Quick prompt from any app |
| ⌘K | Open or close Quick prompt inside OrbitCue |
| ⌘, | Integrations |
| ⌘R | Refresh Dev on the Dev tab, or refresh connections, limits and usage elsewhere |
| ⌘Return | Send a draft or save the open editor |
| Escape | Collapse |

Choose a different shortcut or **Off** under **Integrations → Quick prompt** if another app claims ⌥ Space. The composer lists sessions that accept messages. The folder icon opens project actions. Escape parks a nonempty draft in memory. Reopen Quick prompt to resume it, or use the trash icon to discard it.

Session search appears when there are more than five entries. **Clear recent** hides recent entries in OrbitCue. It leaves the original chats and sessions ready for a message available.

## Usage and estimates

Each card shows when its quota was observed. After **15 minutes**, amber marks a stale value. If Claude updates only one window, each window keeps its own age. OrbitCue uses the supplied observation timestamp when available and otherwise records when the status line arrived. An older sample cannot replace a newer one. Session token or cost updates alone never refresh the age of a quota.

At the reset time, **Reset · no new reading** replaces the percentage until a provider reports the next window. A passed reset alone does not establish how much quota is now available. The collapsed notch omits stale and expired readings. Click a provider to see exact times. Cached windows age out individually after seven days.

The [Codex app server](https://developers.openai.com/codex/app-server/) can report several quotas at once. Across Plus, Pro and Business, OrbitCue uses the `codex` entry or the older unnamed account reading. Click **Codex** to see additional quotas marked by **+N**. These stay separate and clear on disconnect. A missing duration is labelled **Primary** or **Secondary**. Reset times can be Unix seconds, milliseconds or ISO 8601 strings.

Remaining allowance is 100 minus the reported use, bounded to 0–100%. The app-server schema defines `usedPercent` as an integer, so `1` is 1% used. For compatibility, a value strictly between 0 and 1 in that field is treated as a ratio. Explicit `usedFraction` values are also ratios. Local Codex `used_percent` and Claude `used_percentage` support fractional percentages, so `0.5` in either log field means 0.5% used.

Hover over a chart bar to inspect a day or click it to hold the selection. The activity grid always covers 13 weeks, independent of the selected chart period. Hover over a square for the provider split, or click it to hold the selection. With **Keyboard navigation** on in System Settings, press Tab to reach the chart, use the arrow keys to move between days, and press Space to clear the selection.

With local history on, a forecast uses increases in the reported percentage over at least five minutes for a session or thirty minutes for a week. It estimates when the allowance will run out or what will remain at reset if that pace continues. Readings must be recent and from the same window. A reset or a decrease in reported use starts a new estimate. Missing or stale evidence leaves the estimate unavailable.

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

OrbitCue adds its own commands to the connected tools’ hook configuration. A change to a file containing `//` or `/* … */` comments is refused to protect your notes. Move the comments out of the file before retrying. URLs and comment markers inside strings are fine. OrbitCue keeps existing key order and appends new keys. Saving can normalize whitespace and JSON5 syntax. A repair that changes nothing leaves the file untouched.

On the first edit of an existing file, OrbitCue keeps the original beside it as `<filename>.orbitcue-backup`. Each change also saves a UTC timestamped copy of the previous contents. The five newest copies are kept per file, in addition to the original. Backups are owner-only and may contain private settings. OrbitCue leaves symbolic links alone and stops if the file changed during the edit or a required backup could not be made.

OrbitCue uses `~/Library/Application Support/OrbitCue/` for its event queue, recent metadata, last quota samples, exclusions, and optional shared Desktop profile. The profile can contain authenticated account state. Never publish this folder or attach it to an issue.

- The recent list restores up to 40 entries from the last day, including session IDs, host, directory, title, phase, and timestamps. Messages and request details can pass through local queue files, but are omitted from the saved recent list. Quota samples older than seven days are ignored on launch.
- **Local usage history** reads connected Codex thread metadata and rollout records, plus Claude Code project logs. The chart index and pending Desktop question text stay in memory. Turning history off clears the charts, the Desktop question watcher and numeric pace samples in `pace.json`.
- `developer.json` stores saved project paths, launcher choices, commands, service identifiers and clips in plain text with user-only permissions. Keep secrets out of these fields. One-time prompts stay in memory until sent through the selected connection. Hook and watched-command events can include a short redacted summary, file paths or an error excerpt in the private queue. These details are omitted from saved session history.
- Builds without Sparkle, including the ZIP download, fetch the public `Scripts/Info.plist` from GitHub’s `main` branch to check version and build numbers. The request includes no provider credentials, project paths, installed version or session data. GitHub receives ordinary network information such as your IP address. Turn off **Integrations → Updates → Check automatically** to stop background checks.
- **Excluded projects → Edit list** accepts one case-insensitive project name or path fragment per line. Save and refresh with ⌘R. Blank lines and lines starting with `#` are ignored. This relies on reported paths and encoded Claude folder names. Events without project metadata cannot always be matched. Account-level quotas still reflect the entire account.

### Update or remove OrbitCue

To update a downloaded copy, get the new ZIP from [Releases](https://github.com/AarshJain1337/Orbitcue-island/releases), quit OrbitCue and replace the app in the same location. macOS may ask you to [allow the new version](../README.md#download) once.

To update a source build, open Terminal in your OrbitCue clone on `main`. Save local edits first, then run the following commands.

```sh
git pull --ff-only origin main
./Scripts/build-app.sh
open -R "dist/OrbitCue.app"
```

Quit the running app and replace your installed copy in the same location. Restart any Claude channels so they use the new helper. Versions before 0.3.1 need this manual upgrade once to gain island reminders.

<p align="center">
  <img src="update.png" width="446" alt="Sample OrbitCue update reminder with Remind tomorrow and Review update buttons">
</p>

OrbitCue checks at launch if the last check is over an hour old and then about once an hour while running. Checks start enabled unless you already turned them off. **Check now** also works with automatic checks off. A higher public version or a higher build of the same version triggers a reminder. Ordinary commits do not.

The banner waits for an open panel, pending input or another alert to clear. **Review update** opens Updates at the top of Integrations. **Remind tomorrow** postpones that version until the same time tomorrow. Closing the banner silences it for that version, even after a restart. A dot on the gear marks an available update. A newer build gets its own reminder. OrbitCue never downloads or installs application code automatically unless it was built with Sparkle.

Builds distributed with Sparkle use the signed appcast and Sparkle’s update window. The island can surface scheduled updates. Critical prompts stay with Sparkle.

When upgrading from the previous beta, quit its app and separate Desktop profile first. OrbitCue adopts existing exclusions, recent metadata, cached limits, and preferences once. It leaves pending actions and messages behind. The optional launcher moves the previous shared Desktop profile on first use. Open **Integrations → Repair** where offered, review changed hooks with `/hooks` in Codex CLI, and reopen your agents. Check the exclusions list before connecting a new tool.

To remove OrbitCue, remove saved projects in project settings to delete their deployment tokens, then disconnect each agent before deleting the bundle. Quit OrbitCue and any separate Desktop profile or terminal channel. Disconnect removes OrbitCue’s hook entries, leaving other commands in place. To clear local OrbitCue data, review its Application Support folder before removing it. This also removes the separate Desktop profile and its local state.
