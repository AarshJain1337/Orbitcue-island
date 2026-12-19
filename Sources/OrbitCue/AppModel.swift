import AppKit
import Combine
import Foundation
import OrbitCueCodex
import OrbitCueCore
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    let dev = DeveloperHub()
    let updates: AppUpdates
    @Published var prompt: PromptDraft?
    @Published var cue: IslandCue?
    @Published private(set) var pace = UsagePace()
    private var parkedPrompt: PromptDraft?
    private var devSubscription: AnyCancellable?
    private var cueTimeout: Task<Void, Never>?
    var requestFocus: (() -> Void)?
    var cueHovered = false

    init(store: LocalStore = LocalStore(), updates: AppUpdates? = nil) {
        self.store = store
        self.updates = updates ?? AppUpdates()
        self.updates.changed = { [weak self] in self?.objectWillChange.send() }
        devSubscription = dev.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        dev.report = { [weak self] message, error in self?.showNote(message, isError: error) }
        dev.publish = { [weak self] event in self?.apply([event]) }
        dev.announce = { [weak self] cue in self?.announce(cue) }
        dev.focusDev = { [weak self] in self?.navigate(.dev); self?.requestFocus?() }
    }

    @Published private(set) var activity = Activity()
    @Published private(set) var installed: Set<Integration> = []
    @Published private(set) var needsRepair: Set<Integration> = []
    @Published private(set) var daemonConnected = false
    @Published private(set) var codexLoaded: Set<String> = []
    @Published private(set) var actionableChannels: Set<String> = []
    @Published private(set) var failure: String?
    @Published private(set) var notice: String?
    private var previousTab: IslandTab = .usage
    @Published var selectedTab: IslandTab = .usage {
        didSet {
            if selectedTab == .integrations && oldValue != .integrations { previousTab = oldValue }
        }
    }
    func leaveIntegrations() { if selectedTab == .integrations { selectedTab = previousTab } }
    @Published private(set) var history = UsageHistory()
    @Published private(set) var summary = UsageSummary(history: UsageHistory(), period: 30)
    @Published private(set) var indexing = false
    @Published private(set) var refreshed: Date?
    @Published private(set) var launchingDesktop = false
    @Published private(set) var desktopRunning = false
    @Published private(set) var sending: Set<SessionKey> = []
    @Published var period: Int = 30 {
        didSet {
            summary = UsageSummary(history: history, period: period)
            if !showDemo { UserDefaults.standard.set(period, forKey: "period") }
        }
    }
    @Published var collectHistory = true
    @Published var hoverEnabled = true {
        didSet { if !showDemo { UserDefaults.standard.set(hoverEnabled, forKey: "hoverEnabled") } }
    }
    @Published var expanded = false
    @Published var revealed = false
    @Published var layout = IslandLayout()
    @Published var selectedSession: SessionKey? {
        didSet {
            if oldValue != selectedSession {
                responses = [:]
                if let oldValue { drafts[oldValue] = message.isEmpty ? nil : message }
                message = selectedSession.flatMap { drafts[$0] } ?? ""
            }
        }
    }
    @Published var responses: [String: String] = [:]
    @Published var message = ""
    @Published private(set) var showDemo = false
    @Published private(set) var claudeUsageEnabled = false
    @Published private(set) var claudePlan: String?
    @Published private(set) var codexAccount: CodexAccountActivity?
    @Published private(set) var codexMeters: [CodexQuotas.Meter] = []
    @Published private(set) var hooksToReview: Int?
    @Published private(set) var codexLiveEnabled = false
    @Published private(set) var inlineQuestions = true
    @Published private(set) var desktopQuestions = true
    private struct PendingKey: Hashable {
        let session: SessionKey
        let id: String
    }
    @Published private var awaiting: Set<PendingKey> = []

    let store: LocalStore
    private var live = Activity()
    private let codex = CodexConnection()
    private var monitor: Task<Void, Never>?
    private var lastRefresh = Date.distantPast
    private var lastHeartbeatCheck = Date.distantPast
    private var lastThreadRefresh = Date.distantPast
    private var noticeID = UUID()
    private var historyWrite: Task<Void, Never>?
    private var drafts: [SessionKey: String] = [:]
    private let usageIndex = UsageIndex()
    private let promptIndex = UsageIndex()
    private var promptTask: Task<Void, Never>?
    private var prompts: [Event] = []
    private var answered: Set<PendingKey> = []
    private var receivingClaude = false
    private var planTask: Task<Void, Never>?
    private var lastPlanCheck = Date.distantPast
    private var indexingTask: Task<Void, Never>?
    private var lastIndex = Date.distantPast
    private var excludedIDs: Set<SessionKey> = []
    private var dismissed: Set<SessionKey> = []
    private var filter = ProjectFilter()
    private var connectedTools = ConnectedTools([], claudeUsage: false)
    private var isRunning = false
    private var previewOnly = false

    var bridge: URL {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("orbitcue-bridge")
            ?? URL(fileURLWithPath: "/usr/local/bin/orbitcue-bridge")
    }

    var waiting: [Session] { sorted.filter { $0.phase == .waiting } }
    var running: [Session] { sorted.filter { $0.phase == .running } }
    var needsSetup: Bool { installed.isEmpty && !showDemo && activity.sessions.isEmpty && dev.data.projects.isEmpty }
    var selection: Session? { selectedSession.flatMap { activity.sessions[$0] }.map(withName) }
    var sessions: [Session] { waiting + running + ready + recent }
    var ready: [Session] {
        sorted.filter { $0.phase != .running && $0.phase != .waiting && canMessage($0) }
    }
    var recent: [Session] {
        sorted.filter { session in
            guard session.phase != .waiting && session.phase != .running && !canMessage(session) else { return false }
            // Some hosts create short-lived helper IDs that never become openable threads.
            if session.id.provider == .codex, session.host == .chatgpt, history.indexedCodexThreads,
               session.title == nil, session.reply == nil, history.sessions[session.id] == nil,
               !codexLoaded.contains(session.id.id), session.updated.timeIntervalSinceNow < -120 { return false }
            return true
        }
    }
    private func withName(_ original: Session) -> Session {
        var session = original
        if session.title == nil, let name = history.sessions[session.id]?.name, !name.isEmpty { session.title = name }
        return session
    }
    private var sorted: [Session] {
        activity.sessions.values.map(withName).sorted {
            if $0.updated == $1.updated { return $0.id.id < $1.id.id }
            return $0.updated > $1.updated
        }
    }
    var desktopLinked: Bool {
        daemonConnected && live.sessions.values.contains {
            $0.host == .chatgpt && $0.id.provider == .codex && codexLoaded.contains($0.id.id)
        }
    }

    func usage(for provider: Provider) -> Usage? {
        var reading = activity.usage[provider]
        if provider == .codex, let indexed = history.lastCodexUsage,
           reading?.limits.isEmpty != false || indexed.date > (reading?.date ?? .distantPast) { reading = indexed }
        reading = reading?.retained(at: Date())
        if !showDemo, provider == .claude, let claudePlan { reading?.plan = claudePlan }
        return reading
    }

    private func updatePlan(force: Bool = false) {
        guard isRunning, !showDemo, installed.contains(.claude), claudeUsageEnabled else {
            planTask?.cancel()
            planTask = nil
            lastPlanCheck = .distantPast
            claudePlan = nil
            return
        }
        guard planTask == nil, force || Date().timeIntervalSince(lastPlanCheck) > 900 else { return }
        lastPlanCheck = Date()
        planTask = Task { [weak self] in
            let plan = await ClaudeAccount.readPlan()
            guard let self, !Task.isCancelled else { return }
            self.claudePlan = plan
            self.planTask = nil
        }
    }

    func start(demo: Bool) {
        if demo {
            previewOnly = true
            setDemo(true)
            return
        }
        isRunning = true
        let defaults = UserDefaults.standard
        do { try InstallationUpgrade.adoptIfNeeded(store: store) } catch {
            isRunning = false
            failure = "Couldn’t restore project exclusions. Check the private data folder and restart OrbitCue."
            return
        }
        defaults.register(defaults: ["period": 30, "collectHistory": true, "hoverEnabled": true,
                                     "inlineQuestions": true, "desktopQuestions": true])
        collectHistory = defaults.bool(forKey: "collectHistory")
        inlineQuestions = defaults.bool(forKey: "inlineQuestions")
        desktopQuestions = defaults.bool(forKey: "desktopQuestions")
        hoverEnabled = defaults.bool(forKey: "hoverEnabled")
        let savedPeriod = defaults.integer(forKey: "period")
        period = [7, 30, 90].contains(savedPeriod) ? savedPeriod : 30
        do { try store.prepare() } catch {
            isRunning = false
            failure = "Couldn’t open the private event store. Check OrbitCue’s folder permissions."
            return
        }
        filter = store.projectFilter()
        dev.start(store: store, filter: filter)
        if collectHistory { pace = store.loadPace() }
        codex.projectFilter = filter
        reloadIntegrations()
        let stored = store.loadHistory().filter { record in
            guard connectedTools.includes(record.key.provider) else { return false }
            if filter.excludes(record.directory) { excludedIDs.insert(record.key); return false }
            return true
        }
        live.restore(stored, liveChannel: { store.isChannelLive($0) })
        for (provider, usage) in store.loadUsage() where connectedTools.includesUsage(provider) {
            live.apply(Event(key: .init(provider, "account"), kind: .usage, usage: usage))
        }
        refreshVisible()
        codex.onEvent = { [weak self] event in self?.apply([event], reportedHost: false) }
        codex.onAccountActivity = { [weak self] account in self?.codexAccount = account }
        codex.onAdditionalQuotas = { [weak self] meters in self?.codexMeters = meters }
        codex.onHookReviewCount = { [weak self] count in self?.hooksToReview = count }
        codex.onStatus = { [weak self] live in self?.daemonConnected = live }
        codex.onLoadedChange = { [weak self] keys in self?.codexLoaded = keys }
        codex.onReadyToSteer = { [weak self] in self?.objectWillChange.send() }
        codex.onDisconnect = { [weak self] in
            guard let self else { return }
            self.live.disconnect(.codex)
            self.refreshVisible()
        }
        if installed.contains(.codex), codexLiveEnabled { codex.start() }
        refreshHistory()
        updates.start()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                self?.poll()
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        dev.stop()
        updates.stop()
        dismissCue()
        monitor?.cancel()
        planTask?.cancel()
        resetQuestions()
        indexingTask?.cancel()
        historyWrite?.cancel()
        writeHistory()
        try? store.saveUsage(live.usage)
        codex.stop()
    }

    func reloadIntegrations() {
        installed = Set(Integration.allCases.filter { $0.isInstalled(at: $0.location()) })
        claudeUsageEnabled = Integration.claudeUsageIsInstalled(at: Integration.claude.location())
        connectedTools = ConnectedTools(installed, claudeUsage: claudeUsageEnabled)
        let removed = Set(live.sessions.keys.filter { !connectedTools.includes($0.provider) })
        if !removed.isEmpty {
            live.forget(removed)
            if let selectedSession, removed.contains(selectedSession) { self.selectedSession = nil }
            drafts = drafts.filter { !removed.contains($0.key) }
            awaiting = awaiting.filter { !removed.contains($0.session) }
            writeHistory()
        }
        if !installed.contains(.claude) { actionableChannels.removeAll() }
        let stale = live.usage.keys.filter { !connectedTools.includesUsage($0) }
        if !stale.isEmpty {
            for provider in stale { live.removeUsage(provider) }
            try? store.saveUsage(live.usage)
        }
        updatePace()
        refreshVisible()
        needsRepair = installed.filter { !$0.isInstalled(at: $0.location(), bridge: bridge) }
        if claudeUsageEnabled && !Integration.claudeUsageIsInstalled(at: Integration.claude.location(), bridge: bridge) {
            needsRepair.insert(.claude)
        }
        codexLiveEnabled = UserDefaults.standard.bool(forKey: "codexLive")
        resetQuestions()
        updatePlan()
    }

    func toggleQuestions(_ provider: Provider) {
        guard !showDemo else { return }
        if provider == .claude {
            inlineQuestions.toggle()
            UserDefaults.standard.set(inlineQuestions, forKey: "inlineQuestions")
        } else if provider == .codex {
            desktopQuestions.toggle()
            UserDefaults.standard.set(desktopQuestions, forKey: "desktopQuestions")
        }
        resetQuestions()
    }

    private var watchDesktop: Bool {
        isRunning && !showDemo && desktopQuestions && collectHistory && installed.contains(.codex)
    }

    private func resetQuestions() {
        updateReceiver()
        promptTask?.cancel()
        promptTask = nil
        if !watchDesktop {
            prompts = []
            answered.removeAll()
            Task { await promptIndex.clearDesktopQuestions() }
        }
        refreshVisible()
    }

    private func updateReceiver() {
        let active = isRunning && !showDemo && inlineQuestions && installed.contains(.claude)
        guard active || receivingClaude else { return }
        do {
            try store.setQuestionReceiver(active)
            receivingClaude = active
        } catch {
            receivingClaude = false
        }
    }

    private func pollQuestions() {
        updateReceiver()
        guard watchDesktop, promptTask == nil else { return }
        promptTask = Task(priority: .utility) { [weak self, promptIndex, filter] in
            let events = await promptIndex.desktopQuestions(excluding: filter)
            guard let self, !Task.isCancelled else { return }
            self.promptTask = nil
            guard self.watchDesktop, self.filter == filter, let events else { return }
            self.prompts = events
            self.answered.formIntersection(events.compactMap { event in
                event.request.map { PendingKey(session: event.key, id: $0.id) }
            })
            self.refreshVisible()
        }
    }

    func configure(_ integration: Integration, repair: Bool = false) {
        guard !showDemo, FileManager.default.isExecutableFile(atPath: bridge.path) else {
            showNote("Use the packaged app to connect integrations.", isError: true)
            return
        }
        let enabled = repair || !installed.contains(integration)
        do {
            try integration.configure(enabled: enabled, at: integration.location(), bridge: bridge)
            if enabled && integration == .claude && claudeUsageEnabled {
                try Integration.enableClaudeUsage(at: integration.location(), bridge: bridge)
            }
            if integration == .codex && !enabled { codex.stop() }
            if !enabled && integration == .claude && claudeUsageEnabled {
                try Integration.disableClaudeUsage(at: integration.location())
            }
            reloadIntegrations()
            refreshHistory()
            if enabled && integration == .codex && codexLiveEnabled { codex.start() }
            showNote(enabled ? integration.hint : integration.provider.title + " disconnected.")
        } catch {
            reloadIntegrations()
            showNote("Couldn’t update " + integration.file + ". " + error.localizedDescription, isError: true)
        }
    }

    func toggleCodexLive() {
        guard !showDemo else { return }
        let enabled = !codexLiveEnabled
        UserDefaults.standard.set(enabled, forKey: "codexLive")
        codexLiveEnabled = enabled
        if enabled { codex.start() } else { codex.stop() }
    }

    func openSharedDesktop(thread: String? = nil) {
        guard !showDemo, !launchingDesktop, installed.contains(.codex) else { return }
        launchingDesktop = true
        Task {
            defer { launchingDesktop = false }
            do {
                try await SharedDesktop.launch(startDaemon: !daemonConnected, thread: thread)
                if !codexLiveEnabled { toggleCodexLive() }
                if !daemonConnected { codex.stop(); codex.start() }
                for _ in 0..<24 {
                    if daemonConnected, SharedDesktop.running != nil { break }
                    try await Task.sleep(for: .milliseconds(400))
                }
                desktopRunning = SharedDesktop.running != nil
                if daemonConnected && desktopRunning {
                    showNote(desktopLinked ? "Shared Desktop connected." : "Start a local chat in the new Desktop window.")
                } else {
                    showNote("Check that Desktop opened and the Codex server is running.", isError: true)
                }
            } catch { showNote(error.localizedDescription, isError: true) }
        }
    }

    func clearRecent() {
        let keys = Set(recent.map(\.id))
        if showDemo { activity.forget(keys); return }
        dismissed.formUnion(keys)
        live.forget(keys)
        drafts = drafts.filter { !keys.contains($0.key) }
        refreshVisible()
        writeHistory()
    }

    func editExcludedProjects() {
        guard !showDemo else { return }
        do {
            if !FileManager.default.fileExists(atPath: store.exclusionFile.path) {
                try Data("# One project name or path fragment per line. Save, then refresh OrbitCue.\n".utf8)
                    .write(to: store.exclusionFile, options: .withoutOverwriting)
            }
            NSWorkspace.shared.open(store.exclusionFile)
        } catch { showNote("Couldn’t open the exclusions file.", isError: true) }
    }

    func toggleHistory() {
        guard !showDemo else { return }
        collectHistory.toggle()
        if !collectHistory { pace = UsagePace(); try? store.savePace(nil) }
        UserDefaults.standard.set(collectHistory, forKey: "collectHistory")
        resetQuestions()
        refreshHistory()
    }

    func copyClaudeCommand() {
        let command = Integration.quote(bridge.path) + " claude"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        showNote("Claude channel command copied.")
    }

    func copyProjectPath(_ session: Session) {
        guard let path = session.directory, !excludedIDs.contains(session.id) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        showNote("Project path copied.")
    }

    func copyReply(_ session: Session) {
        guard let reply = session.reply, !excludedIDs.contains(session.id) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(reply, forType: .string)
        showNote("Reply copied.")
    }

    func toggleClaudeUsage() {
        guard !showDemo else { return }
        do {
            if claudeUsageEnabled {
                try Integration.disableClaudeUsage(at: Integration.claude.location())
            } else {
                try Integration.enableClaudeUsage(at: Integration.claude.location(), bridge: bridge)
            }
            reloadIntegrations()
            showNote(claudeUsageEnabled ? "Reopen Claude Code to receive usage." : "Claude usage disconnected.")
        } catch {
            showNote("Couldn’t update the Claude status line. " + error.localizedDescription, isError: true)
        }
    }

    func refreshUsage() {
        guard !showDemo else { return }
        reloadIntegrations()
        updatePlan(force: true)
        let newFilter = store.projectFilter()
        if filter != newFilter {
            filter = newFilter
            dev.changeFilter(newFilter)
            prompt = nil
            parkedPrompt = nil
            dismissCue()
            prompts.removeAll()
            resetQuestions()
            codex.projectFilter = filter
            excludedIDs = Set(live.sessions.values.filter { filter.excludes($0.directory) }.map(\.id))
            live.forget(excludedIDs)
            if let key = selectedSession, excludedIDs.contains(key) { selectedSession = nil }
            drafts = drafts.filter { !excludedIDs.contains($0.key) }
            codex.stop()
            updateHistory(UsageHistory())
            refreshVisible()
            writeHistory()
        }
        refreshHistory()
        if selectedTab == .dev { dev.refresh() }
        if installed.contains(.codex), codexLiveEnabled {
            codex.start()
            codex.refreshUsage(force: true)
        } else { codex.stop() }
    }

    private func updateHistory(_ result: UsageHistory) {
        history = result
        summary = UsageSummary(history: result, period: period)
        if !showDemo { updatePace() }
    }

    private func refreshHistory() {
        indexingTask?.cancel()
        guard !showDemo else { return }
        let providers = collectHistory ? Set(installed.map(\.provider)).intersection([.codex, .claude]) : []
        indexing = !providers.isEmpty
        if providers.isEmpty { updateHistory(UsageHistory()) }
        lastIndex = Date()
        indexingTask = Task(priority: .utility) { [weak self, usageIndex, filter] in
            let result = await usageIndex.load(providers: providers, excluding: filter)
            guard let self, !Task.isCancelled, !self.showDemo else { return }
            self.indexing = false
            self.updateHistory(result)
            self.refreshed = Date()
        }
    }

    func openSource(_ session: Session) {
        if showDemo { showNote("Sample session"); return }
        if session.id.provider == .codex, session.host == .chatgpt, codexLoaded.contains(session.id.id),
           SharedDesktop.running != nil {
            openSharedDesktop(thread: session.id.id)
            return
        }
        if session.id.provider == .codex, session.host == .chatgpt,
           UUID(uuidString: session.id.id) != nil,
           let url = URL(string: "codex://threads/" + session.id.id),
           NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
            return
        }
        let host = session.host ?? defaultHost(for: session.id.provider)
        if let url = applicationURL(host), let bundle = Bundle(url: url)?.bundleIdentifier {
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first {
                running.activate(options: [])
            } else {
                NSWorkspace.shared.openApplication(at: url, configuration: .init()) { [weak self] _, error in
                    guard error != nil else { return }
                    Task { @MainActor in self?.showNote("Couldn’t open " + host.title + ".", isError: true) }
                }
            }
            return
        }
        if let folder = session.directory, FileManager.default.fileExists(atPath: folder) {
            NSWorkspace.shared.open(URL(fileURLWithPath: folder))
        } else {
            showNote("The source app couldn’t be located.", isError: true)
        }
    }

    func sourceLabel(_ session: Session) -> String {
        if session.id.provider == .codex, session.host == .chatgpt { return "Open in Codex" }
        return "Open in " + (session.host ?? defaultHost(for: session.id.provider)).title
    }

    func isAwaiting(_ request: PendingRequest, session: Session) -> Bool {
        awaiting.contains(PendingKey(session: session.id, id: request.id))
    }

    func canAct(_ request: PendingRequest, session: Session) -> Bool {
        if showDemo { return true }
        guard !excludedIDs.contains(session.id), activity.sessions[session.id]?.requests.contains(request) == true,
              !isAwaiting(request, session: session) else { return false }
        if let expires = request.expires, expires <= Date() { return false }
        switch request.route {
        case .codex: return codex.canRespond(to: request, on: session.id)
        case .claudeChannel: return channelLive(session)
        case .claudeQuestion:
            return receivingClaude && session.id.provider == .claude && request.kind == .questions &&
                UUID(uuidString: request.id) != nil && store.hasQuestionReceiver()
        case .desktopPrompt:
            return watchDesktop && session.id.provider == .codex && request.kind == .questions &&
                prompts.contains { $0.key == session.id && $0.request == request }
        }
    }

    func channelLive(_ session: Session) -> Bool {
        connectedTools.includes(.claude) && session.id.provider == .claude && session.channel == activity.sessions[session.id]?.channel
            && (session.channel.map(actionableChannels.contains) ?? false)
    }

    func decide(_ request: PendingRequest, session: Session, allow: Bool) {
        guard request.kind == .approval, !allow || request.canAllowOnce, canAct(request, session: session) else { return }
        if showDemo {
            resolveDemo(request, session: session)
            return
        }
        switch request.route {
        case .claudeQuestion, .desktopPrompt: return
        case .codex:
            guard codex.decide(request, on: session.id, allow: allow) else {
                showNote("The request is no longer available. Check Codex.", isError: true)
                return
            }
        case .claudeChannel:
            guard let connection = session.channel, store.isChannelLive(connection, session: session.id.id) else {
                showNote("The Claude channel closed. Review this request in Claude Code.", isError: true)
                return
            }
            do {
                try store.send(ClaudeAction(session: session.id.id, connection: connection,
                                            request: request.id, kind: allow ? .allow : .deny))
            } catch {
                showNote("Couldn’t reach Claude Code.", isError: true)
                return
            }
        }
        markSending(PendingKey(session: session.id, id: request.id))
    }

    func answer(_ request: PendingRequest, session: Session, responses: [String: String]) {
        guard request.kind == .questions, canAct(request, session: session),
              !request.questions.isEmpty, request.questions.count == responses.count,
              request.questions.allSatisfy({ $0.accepts(responses[$0.id] ?? "") }) else { return }
        if showDemo {
            resolveDemo(request, session: session)
        } else if request.route == .claudeQuestion {
            sendClaudeAnswers(request, session: session, answers: responses)
        } else if request.route == .desktopPrompt {
            let text = request.questions.map { question in
                question.title + "\n" + question.formattedAnswer(responses[question.id] ?? "")
            }.joined(separator: "\n\n")
            if canSendFollowUp(request, session: session) {
                let pending = PendingKey(session: session.id, id: request.id)
                awaiting.insert(pending)
                codex.sendMessage(text, to: session.id) { [weak self] sent in
                    guard let self else { return }
                    self.awaiting.remove(pending)
                    if sent {
                        self.answered.insert(pending)
                        self.refreshVisible()
                        self.showNote("Sent your answer as a message to Codex.")
                    } else {
                        self.showNote("Couldn’t send to Codex. Your answer is still here.", isError: true)
                    }
                }
            } else {
                let answer = request.questions.count == 1 ? responses[request.questions[0].id] ?? text : text
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.setString(answer, forType: .string) else {
                    showNote("Couldn’t copy your answer.", isError: true)
                    return
                }
                showNote("Copied. Paste your answer in Codex and submit it there.")
                openSource(session)
            }
        } else if request.route == .codex && codex.answer(request, on: session.id, responses: responses) {
            markSending(PendingKey(session: session.id, id: request.id))
        } else {
            showNote("Couldn’t send this answer. Check Codex.", isError: true)
        }
    }

    func canSendFollowUp(_ request: PendingRequest, session: Session) -> Bool {
        request.route == .desktopPrompt && request.id.hasPrefix("async:") && codex.canMessage(session.id)
    }

    func sendClaudeAnswers(_ request: PendingRequest, session: Session, answers: [String: String]? = nil) {
        guard request.route == .claudeQuestion, canAct(request, session: session) else { return }
        if showDemo { resolveDemo(request, session: session); return }
        do {
            try store.send(ClaudeAction(session: session.id.id, connection: request.id, request: request.id,
                                        kind: answers == nil ? .handoff : .answers, answers: answers))
            markSending(PendingKey(session: session.id, id: request.id))
            if answers == nil { openSource(session) }
        } catch { showNote("Couldn’t reach Claude Code.", isError: true) }
    }

    func canMessage(_ session: Session) -> Bool {
        if showDemo { return session.phase == .running && session.id.provider == .codex }
        guard !excludedIDs.contains(session.id), let current = activity.sessions[session.id],
              current.phase != .waiting else { return false }
        return channelLive(session) || codex.canMessage(session.id)
    }

    func sendMessage(_ message: String, session: Session) -> Bool {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 12_000, !sending.contains(session.id),
              !excludedIDs.contains(session.id), canMessage(session) else { return false }
        if showDemo {
            activity.apply(Event(key: session.id, kind: .reply, detail: "Sample reply received."))
            self.message = ""
            return true
        }
        if session.id.provider == .codex {
            sending.insert(session.id)
            if selectedSession == session.id { self.message = "" }
            codex.sendMessage(text, to: session.id) { [weak self] sent in
                self?.sending.remove(session.id)
                if sent {
                    self?.showNote("Message sent to Codex.")
                } else {
                    if self?.selectedSession == session.id {
                        if self?.message.isEmpty == true { self?.message = message }
                    } else if self?.drafts[session.id] == nil { self?.drafts[session.id] = message }
                    self?.showNote("Codex couldn't accept the message. Open the session to continue.", isError: true)
                }
            }
            return true
        }
        guard !text.isEmpty, text.utf8.count <= 12_000, let connection = session.channel,
              store.isChannelLive(connection, session: session.id.id) else {
            showNote("The Claude channel closed. Your draft is still here.", isError: true)
            return false
        }
        do {
            try store.send(ClaudeAction(session: session.id.id, connection: connection, request: nil, kind: .message, text: text))
            if selectedSession == session.id { self.message = "" }
            showNote("Message queued for Claude Code.")
            return true
        } catch {
            showNote("Couldn’t reach Claude Code.", isError: true)
            return false
        }
    }

    func setDemo(_ enabled: Bool) {
        guard !enabled || !dev.hasJobs else {
            showNote("Stop managed tasks before entering preview.", isError: true)
            return
        }
        prompt = nil
        parkedPrompt = nil
        dismissCue()
        dev.setDemo(enabled)
        if isRunning {
            if enabled { updates.stop() } else { updates.start() }
        }
        selectedSession = nil
        notice = nil
        failure = nil
        showDemo = enabled
        resetQuestions()
        updatePlan()
        selectedTab = .usage
        activity = enabled ? examples() : live
        if enabled {
            indexingTask?.cancel()
            indexing = false
            updateHistory(Self.previewHistory())
        } else if previewOnly {
            previewOnly = false
            history = UsageHistory()
            summary = UsageSummary(history: history, period: period)
            start(demo: false)
        } else {
            updateHistory(UsageHistory())
            period = UserDefaults.standard.integer(forKey: "period")
            refreshHistory()
        }
    }

    private func apply(_ events: [Event], reportedHost: Bool = true) {
        let old = live.sessions
        let usage = live.usage
        for event in events where connectedTools.accepts(event) {
            if filter.excludes(event.directory) { excludedIDs.insert(event.key); continue }
            guard !excludedIDs.contains(event.key) else { continue }
            // Clearing a recent session should not silence account quota updates.
            if event.kind != .usage, dismissed.contains(event.key) {
                guard [.running, .waiting, .request, .reply].contains(event.kind) else { continue }
                dismissed.remove(event.key)
            }
            let previous = live.sessions[event.key]?.requests ?? []
            live.apply(event, reportedHost: reportedHost)
            let current = Set(live.sessions[event.key]?.requests.map(\.id) ?? [])
            for request in previous where !current.contains(request.id) {
                awaiting.remove(PendingKey(session: event.key, id: request.id))
            }
            if event.kind == .reply, !showDemo { notice = nil }
        }
        refreshVisible()
        if live.usage != usage {
            try? store.saveUsage(live.usage)
            updatePace()
        }
        if old != live.sessions {
            dev.updateSessions(live, old: old)
            historyWrite?.cancel()
            historyWrite = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                self?.writeHistory()
            }
        }
    }

    private func writeHistory() {
        let records = live.sessions.values.sorted { $0.updated > $1.updated }.prefix(40).map(SessionRecord.init)
        try? store.saveHistory(records)
    }

    private func poll() {
        let events = store.receive()
        if !events.isEmpty { apply(events) }
        let now = Date()
        if now.timeIntervalSince(lastHeartbeatCheck) > 1.5 {
            lastHeartbeatCheck = now
            dev.tick(now: now, visible: expanded && selectedTab == .dev)
            pollQuestions()
            var current = Set<String>()
            let presences = connectedTools.includes(.claude) ? store.channelPresences(now: now) : []
            for presence in presences where !filter.excludes(presence.directory) {
                let key = SessionKey(.claude, presence.session)
                guard !excludedIDs.contains(key), !dismissed.contains(key) else { continue }
                live.attach(presence)
                if live.sessions[key]?.channel == presence.id { current.insert(presence.id) }
            }
            if current != actionableChannels {
                for session in live.sessions.values {
                    guard let channel = session.channel, actionableChannels.contains(channel), !current.contains(channel) else { continue }
                    live.apply(Event(key: session.id, kind: .channelDisconnected, connection: channel))
                }
                actionableChannels = current
            }
            let previousKeys = Set(live.sessions.keys)
            live.expire(now: now, loadedCodex: codexLoaded)
            if previousKeys.count != live.sessions.count {
                drafts = drafts.filter { live.sessions[$0.key] != nil }
                writeHistory()
            }
            if expanded && selectedTab == .integrations {
                let running = SharedDesktop.running != nil
                if desktopRunning != running { desktopRunning = running }
            }
            refreshVisible()
            checkUpdateNotice(now: now)
        }
        if expanded, !indexing, collectHistory, !showDemo, now.timeIntervalSince(lastIndex) > 45 {
            refreshHistory()
        }
        if installed.contains(.codex), codexLiveEnabled {
            codex.maintain()
            if daemonConnected, now.timeIntervalSince(lastThreadRefresh) >= 4 {
                lastThreadRefresh = now
                codex.refreshThreads()
            }
        }
        if now.timeIntervalSince(lastRefresh) >= 45 {
            lastRefresh = now
            updates.checkIfDue(now: now)
            updatePlan()
            if installed.contains(.codex), codexLiveEnabled {
                codex.refreshUsage()
            }
        }
    }

    private func refreshVisible() {
        guard !showDemo else { return }
        var visible = live
        for event in prompts {
            guard let prompt = event.request, (prompt.expires ?? .distantFuture) > Date(),
                  !excludedIDs.contains(event.key), !filter.excludes(event.directory),
                  !answered.contains(PendingKey(session: event.key, id: prompt.id)),
                  live.sessions[event.key]?.requests.contains(where: { $0.kind == .questions && $0.route == .codex }) != true
            else { continue }
            var overlay = event
            overlay.date = max(event.date, visible.sessions[event.key]?.updated ?? .distantPast)
            visible.apply(overlay, reportedHost: true)
        }
        if activity.sessions != visible.sessions || activity.usage != visible.usage {
            if activity.sessions != visible.sessions {
                dev.reconcile(visible)
                if let cue {
                    switch cue.target {
                    case .session(let id):
                        if ![Phase.finished, .failed].contains(visible.sessions[id]?.phase ?? .idle) { dismissCue() }
                    case .conflict: if dev.conflicts.isEmpty { dismissCue() }
                    case .deployment, .update: break
                    }
                }
            }
            activity = visible
            if let key = selectedSession, activity.sessions[key] == nil { selectedSession = nil }
            if let selection, !responses.isEmpty {
                let fields = Set(selection.requests.flatMap { request in
                    request.questions.map { request.id + "/" + $0.id }
                })
                responses = responses.filter { fields.contains($0.key) }
            }
        }
    }

    private func markSending(_ id: PendingKey) {
        awaiting.insert(id)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.awaiting.remove(id) != nil else { return }
            self.showNote("Check the request in the source app.")
        }
    }

    private func resolveDemo(_ request: PendingRequest, session: Session) {
        activity.apply(Event(key: session.id, kind: .resolved, requestID: request.id))
        selectedSession = nil
        showNote("Sample request resolved.")
    }

    func showNote(_ text: String, isError: Bool = false) {
        let id = UUID()
        noticeID = id
        if isError { failure = text; notice = nil } else { notice = text; failure = nil }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, self.noticeID == id else { return }
            self.notice = nil
            self.failure = nil
        }
    }

    private func defaultHost(for provider: Provider) -> AgentHost {
        switch provider {
        case .copilot: .vscode
        case .cursor: .cursor
        case .antigravity: .antigravity
        default: .terminal
        }
    }

    private func applicationURL(_ host: AgentHost) -> URL? {
        for bundle in host.bundleIdentifiers {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) { return url }
        }
        let name = host == .claudeDesktop ? "Claude" : host == .vscode ? "Visual Studio Code" : host.title
        return ["/Applications", FileManager.default.homeDirectoryForCurrentUser.path + "/Applications"]
            .map { URL(fileURLWithPath: $0).appendingPathComponent(name + ".app") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    #if DEBUG
    // Let the offscreen renderer inspect stale and partial readings without a
    // connected account or a persistent quota store.
    func previewUsage(_ reading: Usage, for provider: Provider) {
        guard showDemo else { return }
        activity.removeUsage(provider)
        activity.apply(Event(key: .init(provider, "sample"), kind: .usage, usage: reading))
    }

    func previewLegacyApproval() {
        guard showDemo else { return }
        let key = SessionKey(.claude, "sample-claude")
        let legacy = PendingRequest(id: "demo-approval", kind: .approval, route: .claudeChannel,
                                    title: "Run shell command", detail: "Check tests.\n\nCommand\n/bin/echo harmless")
        activity.apply(Event(key: key, kind: .request, request: legacy))
        selectedTab = .activity
        selectedSession = key
    }
    #endif

    private func examples() -> Activity {
        let now = Date()
        let key = SessionKey(.claude, "sample-claude")
        let request = PendingRequest(id: "demo-approval", kind: .approval, route: .claudeChannel, title: "Run shell command",
                                     detail: "Run the unit tests for the checkout flow.",
                                     command: "pnpm test --filter checkout", cwd: "/Projects/checkout")
        let choices = ["Staging", "Local preview"]
        let question = Question(id: "environment", title: "Where should I run the smoke tests?", options: choices,
                                descriptions: ["Staging": "Use the shared test environment.",
                                               "Local preview": "Run against the local development server."])
        let prompt = PendingRequest(id: "demo-question", kind: .questions, route: .codex, title: "Codex has a question",
                                    detail: "", questions: [question])
        var result = Activity()
        for event in [
            Event(key: key, kind: .request, date: now.addingTimeInterval(-46), host: .terminal,
                  directory: "/Projects/checkout", title: "Verify checkout refactor", request: request),
            Event(key: .init(.codex, "sample-question"), kind: .request, date: now.addingTimeInterval(-75),
                  host: .chatgpt, directory: "/Projects/storefront", title: "Check the new product page", request: prompt),
            Event(key: .init(.codex, "sample-codex"), kind: .running, date: now.addingTimeInterval(-195),
                  host: .chatgpt, directory: "/Projects/OrbitCue", title: "Build the activity panel",
                  work: WorkUpdate(files: ["Sources/Panel.swift", "Tests/PanelTests.swift"])),
            Event(key: .init(.codex, "sample-codex"), kind: .reply, date: now.addingTimeInterval(-190),
                  detail: "The activity grid is ready. I’m checking how it looks on smaller displays."),
            Event(key: .init(.cursor, "sample-cursor"), kind: .running, date: now.addingTimeInterval(-420),
                  host: .cursor, directory: "/Projects/api-gateway", title: "Update integration tests"),
            Event(key: .init(.claude, "sample-tests"), kind: .finished, date: now.addingTimeInterval(-155),
                  host: .terminal, directory: "/Projects/storefront", title: "Apply checkout discounts",
                  work: WorkUpdate(files: ["src/checkout/Cart.tsx", "src/checkout/discount.ts", "src/checkout/Cart.test.tsx"],
                                   tests: TestOutcome(success: true, count: 24), summary: "Fixed discount rounding at checkout.")),
            Event(key: .init(.custom, "sample-build"), kind: .failed, date: now.addingTimeInterval(-515),
                  host: .terminal, directory: "/Projects/OrbitCue", title: "Build OrbitCue", detail: "Exit 1",
                  work: WorkUpdate.command("swift build", output: "Sources/Panel.swift:42:17: error: cannot find 'panelHeight' in scope\n    height: panelHeight\n            ^",
                                           exit: 1, folder: "/Projects/OrbitCue", watched: true)),
            Event(key: .init(.copilot, "sample-copilot"), kind: .finished, date: now.addingTimeInterval(-720),
                  host: .vscode, directory: "/Projects/docs-site", title: "Refresh the quickstart"),
            Event(key: .init(.codex, "sample-account"), kind: .usage,
                  usage: Usage(limits: [Limit(label: "5-hour window", used: 27, reset: now.addingTimeInterval(6800)),
                                        Limit(label: "Weekly window", used: 56, reset: now.addingTimeInterval(320000))], tokens: 418_200, plan: "Plus")),
            Event(key: key, kind: .usage,
                  usage: Usage(limits: [Limit(label: "5-hour window", used: 14, reset: now.addingTimeInterval(11000)),
                                        Limit(label: "Weekly window", used: 68, reset: now.addingTimeInterval(75600))],
                               tokens: 118_720, estimatedCost: 1.24, plan: "Pro"))
        ] { result.apply(event) }
        return result
    }

    private static func previewHistory() -> UsageHistory {
        let now = Date()
        var history = UsageHistory()
        let projects = ["Checkout", "API gateway", "Docs", "OrbitCue"]
        let levels = [6, 9, 3, 1, 0, 10, 7, 8, 4, 2, 6, 5, 3, 11, 9, 5, 4, 8, 3, 1, 2, 7, 9, 5, 6, 2, 7, 8, 12, 5]
        for offset in 0..<91 {
            guard let date = Calendar.current.date(byAdding: .day, value: -offset, to: now) else { continue }
            for provider in [Provider.claude, .codex] {
                let weight = provider == .codex ? (offset * 11 % 17) + 3 : (offset * 7 % 19) + 4
                let amount = levels[offset % levels.count] * weight
                let model = provider == .codex ? "gpt-6.2-sol" : offset % 4 == 0 ? "claude-sonnet-5-5" : "claude-opus-5-5"
                let counts = TokenCounts(input: amount * 134_500, cached: amount * 120_000, output: amount * 870)
                history.add(counts, date: date, provider: provider, model: model, project: projects[weight % projects.count])
                if offset == 0 {
                    var session = UsageTotals()
                    session.add(counts, model: model)
                    history.sessions[SessionKey(provider, "sample-" + provider.rawValue)] =
                        SessionUsage(name: nil, model: model, totals: session)
                }
            }
        }
        return history
    }
}

enum IslandTab: String {
    case activity = "Sessions"
    case usage = "Usage"
    case dev = "Dev"
    case integrations = "Integrations"

}

struct IslandLayout: Equatable {
    var width: CGFloat = 552
    var height: CGFloat = 520
    var notchHeight: CGFloat = 0
    var notchWidth: CGFloat = 0
    var collapsedWidth: CGFloat = 0
    var shoulder: CGFloat { notchHeight > 0 ? 11 : 0 }
}

extension AppModel {
    func navigate(_ tab: IslandTab) {
        parkPrompt()
        selectedSession = nil
        selectedTab = tab
        if tab == .dev { dev.tick(now: Date(), visible: true) }
    }

    private func updatePace() {
        guard collectHistory, isRunning, !showDemo else { return }
        var copy = pace
        for provider in [Provider.codex, .claude] {
            if let value = usage(for: provider), connectedTools.includesUsage(provider) {
                copy.record(value, for: provider)
            } else if !connectedTools.includesUsage(provider) { copy.remove(provider) }
        }
        guard pace != copy else { return }
        pace = copy
        try? store.savePace(copy)
    }

    func destinations(for draft: PromptDraft) -> [Session] {
        sessions.filter { session in canMessage(session) && draft.accepts(session) }
    }

    func beginPrompt(text: String = "", target: SessionKey? = nil, folder: String? = nil,
                     provider: Provider? = nil, diagnostic: Bool = false) {
        guard !filter.excludes(folder) else { return }
        let draft: PromptDraft
        if text.isEmpty, target == nil, let parkedPrompt {
            draft = parkedPrompt
        } else {
            draft = PromptDraft(text: text, destination: target ?? (diagnostic ? nil : selectedSession), folder: folder,
                                provider: provider, diagnostic: diagnostic)
            let live = destinations(for: draft)
            if draft.destination == nil {
                if live.count == 1 { draft.destination = live.first?.id }
            } else if !live.contains(where: { $0.id == draft.destination }) {
                // Do not silently reroute a targeted message when a chat closes.
                draft.destination = nil
            }
        }
        parkedPrompt = nil
        dismissCue()
        selectedSession = nil
        prompt = draft
        requestFocus?()
    }

    func parkPrompt() {
        if let prompt {
            if !prompt.text.isEmpty { parkedPrompt = prompt }
            self.prompt = nil
        }
    }

    func sendPrompt(_ draft: PromptDraft) {
        guard prompt === draft, let target = destinations(for: draft).first(where: { $0.id == draft.destination }),
              sendMessage(draft.text, session: target) else { return }
        prompt = nil
        parkedPrompt = nil
        selectedTab = .activity
        selectedSession = target.id
    }

    func reviewChanges(for folder: String) {
        navigate(.dev)
        dev.review(folder: folder)
        requestFocus?()
    }

    func announce(_ event: IslandCue) {
        guard dev.completionAlerts, !showDemo, !expanded else { return }
        presentCue(event)
    }

    func checkUpdateNotice(now: Date = Date()) {
        guard !showDemo else { return }
        if case .update(let shown) = cue?.target, !updates.automatic || updates.available != shown {
            dismissCue()
        }
        guard let version = updates.reminder(now: now), let installed = updates.installed, prompt == nil else { return }
        if expanded {
            if selectedTab == .integrations && selectedSession == nil { updates.didPresent(version) }
            return
        }
        guard cue == nil, waiting.isEmpty else { return }
        updates.didPresent(version)
        presentCue(.update(version, installed: installed), seconds: 12)
    }

    func remindTomorrow(_ event: IslandCue, now: Date = Date()) {
        guard cue?.id == event.id, case .update(let version) = event.target else { return }
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86400)
        updates.didPresent(version, remindAfter: tomorrow)
        dismissCue()
    }

    private func presentCue(_ event: IslandCue, seconds: Int = 6) {
        dismissCue()
        cue = event
        if case .session(let id) = event.target, let finished = activity.sessions[id] {
            dev.prepareCompletion(finished)
            if finished.work.diagnostic == nil { dev.refreshServers() }
        }
        cueTimeout = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled, self?.cue?.id == event.id {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                if self?.cueHovered == false { ticks += 1 }
                if ticks >= seconds * 2 { break }
            }
            if self?.cue?.id == event.id { self?.dismissCue() }
        }
    }

    func dismissCue() {
        dev.clearCompletionDelta()
        cueTimeout?.cancel()
        cueTimeout = nil
        cueHovered = false
        if cue != nil { cue = nil }
    }

    func showCue(_ cue: IslandCue) {
        dismissCue()
        switch cue.target {
        case .update:
            navigate(.integrations)
        case .session(let id):
            navigate(.activity)
            if activity.sessions[id] != nil { selectedSession = id }
        case .conflict:
            navigate(.dev)
            dev.overview()
        case .deployment(let id):
            navigate(.dev)
            if let project = dev.data.projects.first(where: { $0.id == id }), dev.project?.id != id { dev.select(project) }
            dev.page = .deployments
        }
        requestFocus?()
    }
}
