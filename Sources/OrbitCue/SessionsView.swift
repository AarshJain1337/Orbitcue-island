import OrbitCueCore
import SwiftUI

struct SessionsView: View {
    @ObservedObject var model: AppModel
    let close: () -> Void
    @ViewState private var search = ""

    var body: some View {
        VStack(spacing: 0) {
            if model.sessions.count > 5 || !search.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary)
                    TextField("Find a project, agent or session", text: $search)
                        .textFieldStyle(.plain).font(.system(size: 12.5))
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.secondary)
                        }.buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }.padding(.horizontal, 11).frame(height: 33).surface(radius: 11)
                    .padding(.horizontal, 15).padding(.bottom, 7)
            }
            if model.sessions.isEmpty || matching(model.sessions).isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: search.isEmpty ? "square.stack.3d.up" : "magnifyingglass")
                        .font(.system(size: 24)).foregroundStyle(Palette.secondary)
                    Text(search.isEmpty ? "No recent sessions" : "No matches")
                        .font(.system(size: 16, weight: .semibold))
                    if search.isEmpty {
                        Text("Start a turn in a connected tool.").foregroundStyle(Palette.secondary)
                        Button("Integrations") { model.selectedTab = .integrations }.buttonStyle(IslandButton())
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 22)
            } else {
                ScrollView {
                    TimelineView(.periodic(from: .now, by: 15)) { context in
                        VStack(spacing: 10) {
                            section("Needs you", entries: matching(model.waiting), now: context.date, tint: Palette.amber)
                            if search.isEmpty && !model.dev.conflicts.isEmpty {
                                ConflictCard(model: model, conflicts: model.dev.conflicts)
                            }
                            section("Running", entries: matching(model.running), now: context.date, tint: Palette.mint)
                            section("Ready to message", entries: matching(model.ready), now: context.date, tint: Palette.codex)
                            section("Recent", entries: matching(model.recent), now: context.date, recent: true)
                        }.dashboardPadding()
                    }
                }.scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    private func matching(_ sessions: [Session]) -> [Session] {
        if search.isEmpty { return sessions }
        return sessions.filter {
            [$0.project, $0.title ?? "", Display.source($0), $0.id.id].contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    @ViewBuilder
    private func section(_ title: String, entries: [Session], now: Date, tint: Color = Palette.secondary,
                         recent: Bool = false) -> some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(title).foregroundStyle(tint)
                    Text(entries.count.formatted()).foregroundStyle(Palette.secondary).monospacedDigit()
                    Spacer()
                    if recent && search.isEmpty {
                        Button("Clear recent") { model.clearRecent() }.buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.secondary)
                            .help("Hide these entries in OrbitCue. Your chats stay in their original apps.")
                    }
                }.font(.system(size: 12, weight: .semibold)).padding(.horizontal, 7).frame(height: 23)
                VStack(spacing: 0) {
                    ForEach(entries) { session in
                        HStack(spacing: 5) {
                            Button { model.selectedSession = session.id } label: {
                                HStack(spacing: 10) {
                                    ProviderIcon(provider: session.id.provider, size: 19)
                                        .frame(width: 28, height: 28)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(session.title ?? session.project)
                                            .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                        Text(caption(session))
                                            .font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                                            .foregroundStyle(Palette.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    status(session, now: now)
                                }
                                .padding(.horizontal, 8).frame(height: 51)
                            }.buttonStyle(SessionRowStyle()).accessibilityHint("Open session details")
                            IconAction(symbol: "arrow.up.right", label: model.sourceLabel(session), size: 11) {
                                model.openSource(session)
                                if !model.showDemo { close() }
                            }.padding(.trailing, 6)
                        }
                        if session.id != entries.last?.id {
                            Rectangle().fill(Palette.rule).frame(height: 0.5).padding(.leading, 45).padding(.trailing, 7)
                        }
                    }
                }.padding(4).surface(tint: recent ? nil : tint, radius: 16)
            }
        }
    }

    private func caption(_ session: Session) -> String {
        if let detail = session.detail, session.phase == .waiting {
            return Display.source(session) + " · " + (session.requests.first?.questions.first?.title ?? detail)
        }
        if let command = session.work.taskLabel {
            return [session.project, command, session.work.tests?.label ?? session.detail].compactMap { $0 }.joined(separator: " · ")
        }
        if session.work.tests != nil || session.work.fileLabel != nil {
            return [Display.source(session), session.project, session.work.fileLabel, session.work.tests?.label]
                .compactMap { $0 }.joined(separator: " · ")
        }
        if let title = session.title, title != session.project { return Display.source(session) + " · " + session.project }
        return Display.source(session) + " · " + String(session.id.id.suffix(6))
    }

    private func status(_ session: Session, now: Date) -> some View {
        HStack(spacing: 5) {
            if session.phase == .waiting {
                Text(session.requests.first.map { $0.kind == .approval ? "Review" : "Respond" } ?? "Open")
                    .foregroundStyle(Palette.amber).padding(.vertical, 4).padding(.horizontal, 8)
                    .background(Palette.amber.opacity(0.11), in: Capsule())
            } else {
                if session.phase == .running { SignalBars() }
                if session.phase == .failed {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.red).accessibilityLabel("Failed")
                } else if session.phase == .interrupted {
                    Image(systemName: "stop.circle").accessibilityLabel("Interrupted")
                }
                if session.reply != nil { Image(systemName: "bubble.left.fill").foregroundStyle(Palette.codex) }
                else if session.phase != .running, model.canMessage(session) {
                    Image(systemName: "bubble.left").foregroundStyle(Palette.codex).accessibilityLabel("Ready to message")
                }
                Text(Display.age(session.updated, now: now))
            }
        }.font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(Palette.secondary)
    }
}

struct SessionDetail: View {
    @ObservedObject var model: AppModel
    let session: Session
    let close: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                IconAction(symbol: "chevron.left", label: "Back") { model.selectedSession = nil }
                ProviderIcon(provider: session.id.provider, size: 19)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.project).font(.system(size: 15, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Text(Display.source(session)).font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                }
                Spacer(minLength: 2)
                Button(model.sourceLabel(session)) {
                    model.openSource(session)
                    if !model.showDemo { close() }
                }
                .buttonStyle(IslandButton())
            }.padding(.horizontal, 2).frame(minHeight: 40)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let title = session.title, title != session.project {
                        Text(title).font(.system(size: 15, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    ForEach(session.requests) { request in
                        RequestView(model: model, session: session, request: request, close: close)
                    }
                    if session.requests.isEmpty {
                        HStack(spacing: 7) {
                            if session.phase == .running { SignalBars() }
                            else {
                                Image(systemName: phaseSymbol).foregroundStyle(session.phase == .waiting ? Palette.amber : Palette.secondary)
                            }
                            Text(session.detail ?? phaseText)
                            Spacer()
                            Text(session.updated.formatted(date: .omitted, time: .shortened)).foregroundStyle(Palette.secondary)
                        }
                        .font(.system(size: 12, weight: .medium)).padding(13).surface(radius: 13)
                    }
                    if session.requests.isEmpty { TurnInspector(model: model, session: session) }
                    if let text = session.reply {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                CardTitle(session.id.provider.title + " replied", "bubble.left")
                                Spacer()
                                IconAction(symbol: "doc.on.doc", label: "Copy reply") { model.copyReply(session) }
                            }
                            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(13).surface(tint: Palette.tint(session.id.provider), radius: 13)
                    }
                    if let usage = model.history.sessions[session.id], usage.totals.tokens > 0 {
                        sessionUsage(usage)
                    }
                    if let directory = session.directory,
                       !session.requests.contains(where: { $0.canAllowOnce && $0.cwd == directory }) {
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                            Text(directory).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            IconAction(symbol: "doc.on.doc", label: "Copy project path") { model.copyProjectPath(session) }
                        }.font(.system(size: 11.5)).foregroundStyle(Palette.secondary).padding(.horizontal, 3)
                    }
                    if !model.canMessage(session), !model.showDemo, session.requests.isEmpty,
                       !model.codexLoaded.contains(session.id.id), !model.channelLive(session) {
                        if session.id.provider == .codex || session.id.provider == .claude {
                            Button {
                                model.selectedSession = nil
                                model.selectedTab = .integrations
                            } label: {
                                Label("Set up inline replies for new sessions", systemImage: "arrow.up.right.circle")
                            }.font(.system(size: 12, weight: .medium)).buttonStyle(PressStyle())
                                .foregroundStyle(Palette.codex).padding(.horizontal, 3)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 5)
            }.scrollBounceBehavior(.basedOnSize)
            if model.canMessage(session) {
                composer
            }
        }.dashboardPadding()
    }

    private func sessionUsage(_ usage: SessionUsage) -> some View {
        let total = usage.totals
        return VStack(spacing: 10) {
            HStack {
                CardTitle("Session usage", "chart.bar.fill")
                Spacer()
                if let name = usage.model {
                    Text(Display.model(name)).foregroundStyle(Palette.tint(session.id.provider))
                        .font(.system(size: 12, weight: .medium)).lineLimit(1)
                }
            }
            HStack(spacing: 18) {
                statistic("Input", Display.quantity(total.input))
                statistic("Cached input", Display.quantity(total.cached))
                statistic("Output", Display.quantity(total.output))
                if total.hasPrice { statistic("API estimate", Display.dollars(total.value)) }
            }
        }.padding(13).surface(radius: 14)
    }

    private func statistic(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value).font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).lineLimit(1).minimumScaleFactor(0.80)
    }

    private var phaseText: String {
        switch session.phase {
        case .waiting: "Check the pending request in the source app."
        case .running: "Working"
        case .failed: "Turn failed"
        case .finished: "Turn complete"
        case .idle: model.canMessage(session) ? "Ready for a message" : "Last active"
        case .disconnected: "Session closed"
        case .interrupted: "Interrupted"
        }
    }

    private var phaseSymbol: String {
        switch session.phase {
        case .waiting, .failed: "exclamationmark.circle"
        case .finished: "checkmark.circle"
        case .interrupted: "stop.circle"
        default: "clock"
        }
    }

    private var composer: some View {
        let tooLong = model.message.utf8.count > 12_000
        let disabled = model.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            tooLong || model.sending.contains(session.id)
        return VStack(alignment: .leading, spacing: 5) {
            if tooLong { Text("Shorten this message to 12,000 UTF-8 bytes.").font(.caption).foregroundStyle(Palette.amber) }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message " + session.id.provider.title, text: $model.message, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...4).padding(.vertical, 6)
                    .onSubmit { if !disabled { send() } }
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 27, height: 27).background(Color.white, in: Circle())
                }.buttonStyle(PressStyle()).disabled(disabled)
                    .accessibilityLabel("Send").keyboardShortcut(.return, modifiers: .command)
            }.padding(.leading, 12).padding(.trailing, 7).padding(.vertical, 7).surface(radius: 14)
        }
    }

    private func send() {
        _ = model.sendMessage(model.message, session: session)
    }
}

private struct RequestView: View {
    @ObservedObject var model: AppModel
    let session: Session
    let request: PendingRequest
    let close: () -> Void

    private var copyToDesktop: Bool {
        request.route == .desktopPrompt && !model.canSendFollowUp(request, session: session)
    }

    private var submitLabel: String {
        if copyToDesktop { return "Copy answer & open Codex" }
        if request.route == .desktopPrompt { return "Send as message" }
        return request.questions.count > 1 ? "Send answers" : "Send answer"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(request.title, systemImage: request.kind == .approval ? "shield.lefthalf.filled" : "questionmark.bubble")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.amber)
            if request.kind == .approval {
                CommandReview(request: request, copyFolder: request.cwd != nil && request.cwd == session.directory
                              ? { model.copyProjectPath(session) } : nil)
            } else if !request.detail.isEmpty {
                Text(request.detail)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(11).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 9))
            }
            if model.canAct(request, session: session) {
                if request.kind == .approval {
                    HStack(spacing: 7) {
                        Spacer()
                        Button("Decline") { model.decide(request, session: session, allow: false) }
                            .buttonStyle(IslandButton())
                        Button("Allow once") { model.decide(request, session: session, allow: true) }
                            .buttonStyle(IslandButton(primary: true)).disabled(!request.canAllowOnce)
                    }
                } else {
                    ForEach(request.questions) { question in
                        let key = request.id + "/" + question.id
                        let binding = Binding(get: { model.responses[key] ?? "" }, set: { model.responses[key] = $0 })
                        QuestionField(question: question, answer: binding)
                    }
                    if copyToDesktop {
                        Text("This chat uses a private connection. Paste and submit your answer in Codex.")
                            .font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        if request.route == .claudeQuestion {
                            Button("Answer in Claude") {
                                model.sendClaudeAnswers(request, session: session)
                                if !model.showDemo { close() }
                            }.buttonStyle(IslandButton())
                        }
                        Spacer(minLength: 0)
                        if let expiry = request.expires, request.route == .claudeQuestion {
                            Text(expiry, style: .timer).monospacedDigit().font(.system(size: 11))
                                .foregroundStyle(Palette.secondary)
                        }
                        Button(submitLabel) {
                            let replies = Dictionary(uniqueKeysWithValues: request.questions.map {
                                ($0.id, model.responses[request.id + "/" + $0.id] ?? "")
                            })
                            model.answer(request, session: session, responses: replies)
                            if copyToDesktop && !model.showDemo { close() }
                        }.buttonStyle(IslandButton(primary: true))
                            .disabled(request.questions.contains {
                                !$0.accepts(model.responses[request.id + "/" + $0.id, default: ""])
                            })
                    }
                }
            } else {
                Text(model.isAwaiting(request, session: session) ? "Sending…" : "Respond in the source app.")
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.secondary)
            }
        }.padding(13).frame(maxWidth: .infinity, alignment: .leading).surface(tint: Palette.amber, radius: 14)
    }
}

private struct CommandReview: View {
    let request: PendingRequest
    let copyFolder: (() -> Void)?

    var body: some View {
        let explanation = request.agentExplanation
        if !explanation.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(request.route == .codex ? "Codex says" : "Claude says")
                    .fontWeight(.medium).fixedSize()
                Text(verbatim: "“" + explanation + "”").italic()
                    .lineLimit(3).textSelection(.enabled)
            }
            .font(.system(size: 12)).foregroundStyle(Palette.secondary)
        }
        VStack(alignment: .leading, spacing: 7) {
            if request.canAllowOnce, let command = request.command {
                if let environment = request.environmentID { context("Environment", environment) }
                HStack(spacing: 6) {
                    context(request.route == .claudeChannel ? "Channel folder" : "Working directory",
                            request.cwd ?? "Not supplied")
                    if let copyFolder {
                        Spacer(minLength: 0)
                        IconAction(symbol: "doc.on.doc", label: "Copy project path", action: copyFolder)
                    }
                }
                Divider()
                Label("Command", systemImage: "terminal")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.secondary)
                Text(verbatim: command)
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else {
                Label("Full command unavailable. Review in the source app.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11).background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
    }

    private func context(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.secondary).fixedSize()
            Text(verbatim: value).font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct QuestionField: View {
    let question: Question
    @Binding var answer: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(question.title).font(.system(size: 13, weight: .medium))
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if question.multiple == true {
                Text("Select all that apply").foregroundStyle(Palette.secondary).font(.system(size: 11.5))
            }
            ForEach(question.options, id: \.self) { option in
                let values = answer.components(separatedBy: Question.separator)
                let selected = values.contains(option)
                let symbol = question.multiple == true ? "square" : "circle"
                Button {
                    if question.multiple == true {
                        answer = question.options.filter { $0 == option ? !selected : values.contains($0) }
                            .joined(separator: Question.separator)
                    } else {
                        answer = option
                    }
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: selected ? "checkmark." + symbol + ".fill" : symbol)
                            .foregroundStyle(selected ? Palette.amber : Palette.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option).font(.system(size: 12.5, weight: .medium))
                            if let description = question.descriptions?[option], !description.isEmpty {
                                Text(description).font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                            }
                        }.fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }.padding(9).background(selected ? Palette.amber.opacity(0.12) : .black.opacity(0.36),
                                             in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
                }.buttonStyle(PressStyle()).accessibilityAddTraits(selected ? .isSelected : [])
            }
            if question.allowsText {
                TextField(question.options.isEmpty ? "Your answer" : "Or type your own answer", text: Binding(
                    get: { question.options.contains(answer) ? "" : answer },
                    set: { answer = $0 }
                ), axis: .vertical)
                .lineLimit(1...5).textFieldStyle(.plain).padding(10)
                .background(.black.opacity(0.56), in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }
}
