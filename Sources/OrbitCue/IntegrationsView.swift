import OrbitCueCore
import SwiftUI

struct IntegrationsView: View {
    @ObservedObject var model: AppModel
    @ViewState private var extraTools = false
    @ViewState private var details: Integration?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                if model.showDemo {
                    Text("Exit preview to change connections.").foregroundStyle(Palette.secondary)
                        .font(.system(size: 12)).padding(.leading, 6)
                } else if model.updates.available != nil {
                    UpdateControls(updates: model.updates)
                }
                agent(.codex)
                agent(.claude)
                VStack(spacing: 10) {
                    Button {
                        extraTools.toggle()
                    } label: {
                        HStack {
                            CardTitle("More agents", "plus.circle")
                            Spacer()
                            if !extraTools {
                                ForEach([Provider.copilot, .cursor, .antigravity], id: \.self) { provider in
                                    ProviderIcon(provider: provider, size: 15)
                                }
                            }
                            Image(systemName: extraTools ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.secondary)
                        }.contentShape(Rectangle()).frame(minHeight: 22)
                    }.buttonStyle(PressStyle())
                    if extraTools {
                        ForEach([Integration.copilot, .cursor, .antigravity]) { integration in
                            divider
                            connectionRow(integration)
                        }
                    }
                }.padding(13).surface()
                preferences
                if !model.showDemo && model.updates.available == nil { UpdateControls(updates: model.updates) }
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("OrbitCue " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                            .foregroundStyle(Palette.secondary)
                        if let url = URL(string: "https://vorssaint.com/") {
                            Link(destination: url) {
                                Label("Original interface by Vorssaint", systemImage: "arrow.up.right")
                            }
                            .foregroundStyle(Palette.primary)
                            .help("Visit Vorssaint")
                        }
                    }
                    Spacer()
                    if !model.showDemo {
                        Button("Preview sample data") { model.setDemo(true) }.buttonStyle(PressStyle())
                    }
                    Button("Quit OrbitCue") { NSApp.terminate(nil) }.buttonStyle(IslandButton())
                }.padding(.horizontal, 7).padding(.top, 3).font(.system(size: 11.5, weight: .medium))
            }.dashboardPadding()
        }.scrollBounceBehavior(.basedOnSize)
            .id(model.updates.available?.id)
    }

    private var divider: some View {
        Rectangle().fill(Palette.rule).frame(height: 0.5)
    }

    private func agent(_ integration: Integration) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            connectionRow(integration)
            if model.installed.contains(integration) {
                divider
                if integration == .codex {
                    if let count = model.hooksToReview, count > 0, !model.showDemo {
                        Label("Review \(count) " + (count == 1 ? "hook" : "hooks") +
                              " with /hooks in Codex CLI to enable session updates. Then refresh here.",
                              systemImage: "exclamationmark.circle")
                            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.amber)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    setting("Live controls", subtitle: codexStatus) {
                        toggle("Codex live controls", isOn: model.codexLiveEnabled, action: model.toggleCodexLive)
                    }
                    setting("Desktop questions", subtitle: model.collectHistory
                            ? "Show pending questions from local chat history."
                            : "Turn on local history to see Desktop questions.") {
                        toggle("Desktop questions", isOn: model.desktopQuestions) { model.toggleQuestions(.codex) }
                            .disabled(!model.collectHistory)
                    }
                    setting("Shared Desktop", subtitle: desktopStatus) {
                        Button(model.launchingDesktop ? "Opening…" : model.desktopRunning ? "Show Desktop" : "Open Desktop") {
                            model.openSharedDesktop()
                        }
                        .buttonStyle(IslandButton(primary: !model.desktopRunning))
                        .disabled(model.launchingDesktop || model.showDemo)
                        .accessibilityLabel("Open shared Codex Desktop")
                    }
                } else if integration == .claude {
                    setting("Inline questions", subtitle: "Answer here first. Unanswered prompts return to Claude.") {
                        toggle("Inline Claude questions", isOn: model.inlineQuestions) { model.toggleQuestions(.claude) }
                    }
                    setting("Live limits", subtitle: model.claudeUsageEnabled ? "Updates from the status line after a Claude Code response. No background refresh." : "Read limits from the Claude Code status line.") {
                        toggle("Claude usage", isOn: model.claudeUsageEnabled, action: model.toggleClaudeUsage)
                    }
                    setting("Terminal replies", subtitle: model.actionableChannels.isEmpty
                            ? "Run the command in a project, then allow the channel."
                            : "Channel connected · \(model.actionableChannels.count) active") {
                        Button("Copy command") { model.copyClaudeCommand() }
                            .buttonStyle(IslandButton()).disabled(model.showDemo)
                    }
                }
                if details == integration {
                    Text(integration == .codex
                         ? "Review OrbitCue in /hooks in Codex CLI. Open Desktop starts the local daemon and opens a separate profile for inline replies. Choose Ask for approval in that window for manual review."
                         : "Reopen Claude Code to see new sessions. The copied command starts Claude with the OrbitCue development channel for replies and one-time tool approvals.")
                        .font(.system(size: 11.5)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.padding(13).surface()
    }

    private var codexStatus: String {
        if !model.codexLiveEnabled { return "Enable the local connection for replies and limits." }
        return model.daemonConnected ? "Connected to the local Codex server." : "Waiting for the local Codex server."
    }

    private var desktopStatus: String {
        if model.desktopLinked { return "Connected · Inline replies available." }
        if model.launchingDesktop { return "Checking the local Codex server…" }
        if model.desktopRunning { return "Start a local chat in the shared profile." }
        return "Start the server and open a separate profile for replies."
    }

    private func connectionRow(_ integration: Integration) -> some View {
        let connected = model.installed.contains(integration)
        return HStack(spacing: 9) {
            ProviderIcon(provider: integration.provider, size: 19)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(integration.provider.title).font(.system(size: 13.5, weight: .semibold))
                    if connected && (integration == .codex || integration == .claude) {
                        Button { details = details == integration ? nil : integration } label: {
                            Image(systemName: "info.circle").font(.system(size: 11)).frame(width: 20, height: 17)
                        }.buttonStyle(.plain).foregroundStyle(Palette.secondary)
                            .accessibilityLabel("About " + integration.provider.title)
                    }
                }
                if !connected || (integration != .codex && integration != .claude) {
                    Text(integration.surfaces).font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                }
            }
            Spacer()
            if connected && model.needsRepair.contains(integration) {
                Button("Repair") { model.configure(integration, repair: true) }
                    .buttonStyle(IslandButton(primary: true)).disabled(model.showDemo)
                    .help("Update this integration to use the current OrbitCue app.")
            }
            Button(connected ? "Disconnect" : "Connect") {
                model.configure(integration)
                if !connected { details = integration }
            }
            .buttonStyle(IslandButton(primary: !connected)).disabled(model.showDemo)
            .accessibilityLabel((connected ? "Disconnect " : "Connect ") + integration.provider.title)
        }
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 10) {
            setting("Open on hover") {
                toggle("Open on hover", isOn: model.hoverEnabled) { model.hoverEnabled.toggle() }
            }
            divider
            setting("Completion alerts", subtitle: "Briefly show results, failed checks and overlapping edits.") {
                toggle("Completion alerts", isOn: model.dev.completionAlerts) {
                    model.dev.completionAlerts.toggle()
                    UserDefaults.standard.set(model.dev.completionAlerts, forKey: "completionAlerts")
                }
            }
            divider
            setting("Quick prompt", subtitle: model.dev.shortcutError
                    ? "This shortcut is unavailable. Choose a different one." : "Send to a connected session from any app.") {
                Picker("Quick prompt shortcut", selection: Binding(get: { model.dev.shortcut }, set: {
                    model.dev.shortcut = $0
                    UserDefaults.standard.set($0.rawValue, forKey: "promptShortcut")
                })) {
                    ForEach(PromptShortcut.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 132).disabled(model.showDemo)
            }
            divider
            setting("Local usage history", subtitle: "Build charts from token records in connected Codex and Claude logs on this Mac.") {
                toggle("Local usage history", isOn: model.collectHistory, action: model.toggleHistory)
            }
            divider
            setting("Excluded projects", subtitle: "One name or path fragment per line. Refresh after saving.") {
                Button("Edit list") { model.editExcludedProjects() }.buttonStyle(IslandButton()).disabled(model.showDemo)
            }
        }.padding(13).surface()
    }

    private func toggle(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { value in if value != isOn { action() } }))
            .toggleStyle(.switch).labelsHidden().controlSize(.small).tint(Palette.mint)
            .disabled(model.showDemo)
    }

    private func setting<Content: View>(_ name: String, subtitle: String? = nil,
                                        @ViewBuilder control: () -> Content) -> some View {
        HStack(spacing: 11) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 12.5, weight: .medium))
                if let subtitle {
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 1)
            control()
        }
    }
}
