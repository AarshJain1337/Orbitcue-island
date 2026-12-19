import AppKit
import Combine
import Foundation
import OrbitCueCore

enum DevPage: Equatable {
    case overview, changes, patch(ChangeFile), project(DeveloperProject), clips, editClip(SavedClip)
    case servers, builds, deployments, stop(LocalServer), remove(DeveloperProject)
}

struct IslandCue: Identifiable, Equatable {
    enum Target: Equatable {
        case session(SessionKey), conflict, deployment(UUID), update(SourceUpdates.Release)
    }
    let id = UUID()
    let target: Target
    let provider: Provider?
    let title: String
    let line: String
    let failed: Bool

    static func update(_ version: SourceUpdates.Release, installed: SourceUpdates.Release) -> Self {
        let name = version.label(comparedTo: installed)
        let current = installed.label(comparedTo: version)
        return Self(target: .update(version), provider: nil, title: "OrbitCue \(name) is available",
                    line: "You’re running \(current).", failed: false)
    }
}

@MainActor
final class DeveloperHub: ObservableObject {
    private let client: DeploymentClient
    init(client: DeploymentClient = .init()) { self.client = client }

    @Published var page: DevPage = .overview
    var projectSection: ProjectSection = .launch

    func edit(_ entry: DeveloperProject, section: ProjectSection = .launch) {
        projectSection = section
        page = .project(entry)
    }
    @Published private(set) var data = DeveloperData()
    @Published private(set) var servers: [LocalServer] = []
    @Published private(set) var serverError: String?
    @Published private(set) var scanning = false
    @Published private(set) var changes: Changes?
    @Published private(set) var gitError: String?
    @Published private(set) var patch: String?
    @Published private(set) var patchError: String?
    @Published private(set) var gitBusy = false
    @Published private(set) var conflicts: [EditConflict] = []
    @Published private(set) var feeds: [IntegrationService: [Deployment]] = [:]
    @Published private(set) var feedErrors: [IntegrationService: String] = [:]
    @Published private(set) var feedBusy = false
    @Published private(set) var feedDate: Date?
    @Published private(set) var inspected: DeveloperProject?
    @Published private(set) var demo = false
    @Published private(set) var lastCompletion: Session?
    @Published private(set) var completionDelta: Changes.Delta?
    @Published private(set) var jobs: [JobKey: Job] = [:]
    @Published var pickingFolder = false
    @Published var setupError: String?
    @Published var completionAlerts = true
    @Published var shortcut: PromptShortcut = .optionSpace
    @Published var shortcutError = false

    enum JobType: String { case server, checks }
    struct JobKey: Hashable {
        let projectID: UUID
        let type: JobType
    }
    struct Job {
        let id = UUID()
        let runner = LocalCommand()
        let command: String
        let directory: String
        var stopping = false
        var restart = false
    }

    var report: ((String, Bool) -> Void)?
    var publish: ((Event) -> Void)?
    var announce: ((IslandCue) -> Void)?
    var focusDev: (() -> Void)?
    var filter = ProjectFilter()
    private var store = LocalStore()
    private var saved = DeveloperData()
    private var storageReady = false
    private var running = false
    private var shuttingDown = false
    private var gitTask: Task<Void, Never>?
    private var completionTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var deploymentTask: Task<Void, Never>?
    private var lastGit = Date.distantPast
    private var lastScan = Date.distantPast
    private var lastDeployment = Date.distantPast

    var project: DeveloperProject? {
        inspected ?? data.projects.first { $0.id == data.selected } ?? data.projects.first
    }
    var hasJobs: Bool { !jobs.isEmpty }
    var visibleServers: [LocalServer] {
        servers.filter { server in
            server.isDeveloperTool || owner(of: server) != nil || server.port == project?.serverPort ||
                data.projects.contains { ProjectPath.contains(server.folder, in: $0.folder) }
        }.sorted { a, b in
            if let port = project?.serverPort, (a.port == port) != (b.port == port) { return a.port == port }
            let here = project?.folder ?? ""
            let left = ProjectPath.contains(a.folder, in: here)
            let right = ProjectPath.contains(b.folder, in: here)
            return left == right ? (a.port, a.pid) < (b.port, b.pid) : left
        }
    }

    func start(store: LocalStore, filter: ProjectFilter) {
        running = true
        shuttingDown = false
        self.store = store
        self.filter = filter
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["completionAlerts": true])
        completionAlerts = defaults.bool(forKey: "completionAlerts")
        shortcut = PromptShortcut(rawValue: defaults.string(forKey: "promptShortcut") ?? "") ?? .optionSpace
        do {
            saved = try store.loadDeveloperData()
            storageReady = true
            restoreVisible()
        } catch { setupError = "Couldn’t load local project settings. The original file has been preserved." }
    }

    func stop() {
        running = false
        cancelReaders()
        for job in jobs.values { job.runner.stop() }
        jobs.removeAll()
    }

    func finishJobs() {
        shuttingDown = true
        for key in Array(jobs.keys) {
            jobs[key]?.restart = false
            stopJob(key)
        }
    }

    func changeFilter(_ new: ProjectFilter) {
        guard new != filter else { return }
        filter = new
        for (key, job) in jobs where new.excludes(job.directory) { stopJob(key) }
        cancelReaders()
        restoreVisible()
    }

    func setDemo(_ value: Bool) {
        cancelReaders()
        demo = value
        if value { examples() } else { restoreVisible() }
    }

    private func cancelReaders() {
        clearCompletionDelta()
        gitTask?.cancel()
        scanTask?.cancel()
        deploymentTask?.cancel()
        scanTask = nil
        gitTask = nil
        deploymentTask = nil
        scanning = false
        gitBusy = false
        feedBusy = false
        inspected = nil
        lastCompletion = nil
        conflicts = []
        servers = []
        changes = nil
        feeds = [:]
        feedErrors = [:]
        feedDate = nil
        gitError = nil
        serverError = nil
        patch = nil
        lastScan = .distantPast
        lastGit = .distantPast
        lastDeployment = .distantPast
        page = .overview
    }

    private func restoreVisible() {
        var visible = saved
        visible.projects.removeAll { filter.excludes($0.folder) }
        if !visible.projects.contains(where: { $0.id == visible.selected }) { visible.selected = visible.projects.first?.id }
        data = visible
    }

    private func persist(_ value: DeveloperData) throws {
        guard !demo && storageReady else { throw DeveloperError.invalidProject }
        try store.saveDeveloperData(value)
        saved = value
        restoreVisible()
    }

    func chooseFolder() {
        guard !demo, !pickingFolder else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        picker.prompt = "Choose project"
        picker.message = "OrbitCue reads Git changes for the folder you choose."
        pickingFolder = true
        NSApp.activate(ignoringOtherApps: true)
        picker.begin { [weak self] result in
            guard let self else { return }
            self.pickingFolder = false
            self.focusDev?()
            guard result == .OK, let url = picker.url else { return }
            self.editFolder(url.path)
        }
    }

    func editFolder(_ path: String) {
        guard !demo, let root = ProjectPath.folder(path, excluding: filter) else {
            report?(DeveloperError.invalidProject.localizedDescription, true)
            return
        }
        let project = data.projects.first { $0.folder == root } ?? DeveloperProject(folder: root)
        page = .project(project)
    }

    func saveProject(_ project: DeveloperProject, credentials: [IntegrationService: String],
                     clear: Set<IntegrationService>) throws {
        guard !demo, ProjectPath.folder(project.folder, excluding: filter) == project.folder else {
            throw DeveloperError.invalidProject
        }
        var modified = saved
        try modified.save(project)
        let old = saved.projects.first { $0.id == project.id }
        var edits: [(IntegrationService, String?)] = []
        for provider in IntegrationService.allCases {
            let removed = provider == .github
                ? project.github.isEmpty && old?.github.isEmpty == false
                : project.vercel.isEmpty && old?.vercel.isEmpty == false
            let credential = credentials[provider]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if removed || clear.contains(provider) {
                edits.append((provider, nil))
            } else if !credential.isEmpty {
                _ = try DeploymentFeed.request(for: provider, project: project, credential: credential)
                edits.append((provider, credential))
            }
        }
        try commit(modified, projectID: project.id, edits: edits)
        switchProject()
        report?("Project saved.", false)
    }

    /// Save only after both credentials have been validated. If the second
    /// Keychain write or the atomic file replacement fails, restore prior keys.
    private func commit(_ modified: DeveloperData, projectID: UUID,
                        edits: [(IntegrationService, String?)]) throws {
        guard storageReady, !demo else { throw DeveloperError.invalidProject }
        var previous: [(IntegrationService, String?)] = []
        do {
            for (provider, token) in edits {
                let old = try client.read(provider, projectID, true)
                guard token != old else { continue }
                try client.write(token, provider, projectID)
                previous.append((provider, old))
            }
            try persist(modified)
        } catch {
            for (provider, token) in previous.reversed() {
                do { try client.write(token, provider, projectID) }
                catch { setupError = "Check your deployment tokens in Keychain. A previous value couldn’t be restored." }
            }
            throw error
        }
    }

    func removeProject(_ project: DeveloperProject) {
        guard !demo, let existing = data.projects.first(where: { $0.id == project.id }) else { return }
        guard !jobs.keys.contains(where: { $0.projectID == project.id }) else {
            report?("Stop this project’s tasks first.", true)
            return
        }
        do {
            var edits: [(IntegrationService, String?)] = []
            if !existing.github.isEmpty { edits.append((.github, nil)) }
            if !existing.vercel.isEmpty { edits.append((.vercel, nil)) }
            var modified = saved
            modified.projects.removeAll { $0.id == project.id }
            if modified.selected == project.id { modified.selected = nil }
            try commit(modified, projectID: project.id, edits: edits)
            switchProject()
        } catch { report?(error.localizedDescription, true) }
    }

    func select(_ project: DeveloperProject) {
        guard data.projects.contains(where: { $0.id == project.id }) else { return }
        if demo { data.selected = project.id; page = .overview; return }
        var modified = saved
        modified.selected = project.id
        do { try persist(modified); switchProject() }
        catch { report?(error.localizedDescription, true) }
    }

    private func switchProject(inspecting transient: DeveloperProject? = nil) {
        inspected = transient
        gitTask?.cancel()
        deploymentTask?.cancel()
        feedBusy = false
        gitBusy = false
        changes = nil
        gitError = nil
        patch = nil
        patchError = nil
        feeds = [:]
        feedErrors = [:]
        feedDate = nil
        lastDeployment = .distantPast
        page = .overview
        refresh()
    }

    func review(folder: String) {
        if demo { page = .changes; return }
        guard let root = ProjectPath.folder(folder, excluding: filter) else {
            report?(DeveloperError.invalidProject.localizedDescription, true)
            return
        }
        if let known = data.projects.first(where: { $0.folder == root }) { select(known) }
        else { switchProject(inspecting: DeveloperProject(folder: root)) }
        page = .changes
    }

    func overview() {
        if inspected != nil { switchProject() } else { page = .overview }
    }

    func saveClip(_ clip: SavedClip) throws {
        var modified = saved
        try modified.save(clip)
        try persist(modified)
        page = .clips
    }

    func removeClip(_ id: UUID) {
        var modified = saved
        modified.clips.removeAll { $0.id == id }
        do { try persist(modified); page = .clips }
        catch { report?(error.localizedDescription, true) }
    }

    func copy(_ text: String, note: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(text, forType: .string) { report?(note, false) }
    }

    func clipboardText() -> String? {
        guard !demo else { return nil }
        let board = NSPasteboard.general
        guard board.types?.contains(where: {
            ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"].contains($0.rawValue)
        }) != true, let text = board.string(forType: .string),
              SavedClip(title: "", text: text, kind: .snippet).isValid else {
            report?("Use plain text without credentials, up to 12 KB.", true)
            return nil
        }
        return text
    }

    func tick(now: Date, visible: Bool) {
        guard running, !demo else { return }
        if visible {
            if now.timeIntervalSince(lastScan) >= 5 { refreshServers() }
            if now.timeIntervalSince(lastGit) >= 6, page == .changes || page == .overview { refreshGit() }
        }
        if now.timeIntervalSince(lastDeployment) >= 180 { refreshDeployments() }
    }

    func refresh() {
        guard !demo else { return }
        refreshServers()
        refreshGit()
        refreshDeployments()
    }

    func refreshServers() {
        guard !scanning, !demo else { return }
        scanning = true
        lastScan = Date()
        scanTask = Task { [weak self, filter] in
            let result = await Task.detached(priority: .utility) { Result { try LocalServers.scan(excluding: filter) } }.value
            guard let self, !Task.isCancelled else { return }
            self.scanning = false
            switch result {
            case .success(let servers):
                if self.servers != servers { self.servers = servers }
                self.serverError = nil
            case .failure:
                self.servers = []
                self.serverError = "Couldn’t read local listeners. Try refreshing."
            }
        }
    }

    func preview(for folder: String?) -> LocalServer? {
        guard let folder else { return nil }
        let root = (folder as NSString).standardizingPath
        let expected = data.projects.first(where: { $0.folder == root })?.serverPort
        let options = visibleServers.filter { ProjectPath.contains($0.folder, in: root) }
        if let expected { return options.first(where: { $0.port == expected }) }
        return options.first(where: { owner(of: $0) != nil }) ?? options.first(where: \.isDeveloperTool)
    }

    func portConflict(for project: DeveloperProject) -> LocalServer? {
        guard let port = project.serverPort else { return nil }
        return servers.first { $0.port == port && !ProjectPath.contains($0.folder, in: project.folder) }
    }

    func owner(of server: LocalServer) -> JobKey? {
        guard !demo else { return nil }
        return jobs.first(where: { $0.key.type == .server && $0.value.runner.owns(server.pid) })?.key
    }

    func open(_ server: LocalServer) {
        guard !demo, !filter.excludes(server.folder), servers.contains(server), let url = server.url else { return }
        NSWorkspace.shared.open(url)
    }

    func confirmStop(_ server: LocalServer) {
        guard !demo, !filter.excludes(server.folder), servers.contains(server) else { return }
        page = .servers
        if let key = owner(of: server) { stopJob(key); return }
        Task { [weak self, filter] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try LocalServers.stop(server, excluding: filter)
                }.value
                self?.report?("Stop requested for port \(server.port).", false)
                try await Task.sleep(for: .milliseconds(350))
            } catch { self?.report?(error.localizedDescription, true) }
            self?.refreshServers()
        }
    }

    func refreshGit() {
        guard !demo, !gitBusy, let project else { return }
        if case .patch = page { return }
        gitBusy = true
        lastGit = Date()
        let workspace = GitWorkspace(folder: project.folder, excluding: filter)
        gitTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { Result { try workspace.scan() } }.value
            guard let self, !Task.isCancelled, self.project?.id == project.id else { return }
            self.gitBusy = false
            switch result {
            case .success(let value):
                if self.changes != value { self.changes = value }
                self.gitError = nil
            case .failure(let error):
                self.changes = nil
                self.gitError = error.localizedDescription
            }
        }
    }

    func inspect(_ file: ChangeFile) {
        guard let project, let changes else { return }
        patchError = nil
        page = .patch(file)
        if demo {
            patch = "@@ -18,3 +18,4 @@\n-    return cart.total\n+    let subtotal = cart.total\n+    return subtotal - discount"
            return
        }
        gitTask?.cancel()
        gitBusy = true
        patch = nil
        let workspace = GitWorkspace(folder: project.folder, excluding: filter)
        gitTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try workspace.patch(for: file, in: changes) }
            }.value
            guard let self, !Task.isCancelled, self.project?.id == project.id else { return }
            self.gitBusy = false
            switch result {
            case .success(let text): self.patch = text
            case .failure(let error): self.patchError = error.localizedDescription
            }
        }
    }

    func refreshDeployments() {
        guard !demo, !feedBusy, let project, project.hasTracking, !filter.excludes(project.folder),
              DeploymentFeed.valid(project) else { return }
        lastDeployment = Date()
        feedBusy = true
        deploymentTask = Task { [weak self, client] in
            for provider in IntegrationService.allCases {
                guard !Task.isCancelled else { return }
                if provider == .github && project.github.isEmpty || provider == .vercel && project.vercel.isEmpty { continue }
                do {
                    let token = try await Task.detached(priority: .utility) {
                        try client.read(provider, project.id, false)
                    }.value
                    try Task.checkCancellation()
                    let rows = try await client.fetch(provider, project, token)
                    guard let self, !Task.isCancelled, self.project?.id == project.id else { return }
                    let old = self.feeds[provider]
                    self.feeds[provider] = rows
                    self.feedErrors[provider] = nil
                    if let old, let new = rows.first(where: { run in
                        guard [.failed, .passed, .ready].contains(run.phase) else { return false }
                        if let previous = old.first(where: { $0.id == run.id }) { return previous.phase.active }
                        return (run.timestamp ?? .distantPast) >= (self.feedDate ?? self.lastDeployment)
                    }) {
                        self.announce?(IslandCue(target: .deployment(project.id), provider: nil, title: project.name,
                                                line: "\(new.title) · \(new.phase.rawValue)", failed: new.phase == .failed))
                    }
                } catch {
                    guard let self, !Task.isCancelled, self.project?.id == project.id else { return }
                    self.feedErrors[provider] = (error as? DeveloperError)?.localizedDescription ?? "Connection failed. Retry when online."
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.feedBusy = false
            self.feedDate = Date()
        }
    }

    func startJob(_ project: DeveloperProject, type: JobType) {
        guard running, !shuttingDown, !demo, data.projects.contains(project),
              ProjectPath.folder(project.folder, excluding: filter) == project.folder else { return }
        let key = JobKey(projectID: project.id, type: type)
        guard jobs[key] == nil else { return }
        let command = type == .server ? project.server : project.checks
        let words: [String]
        do {
            words = try DeveloperCommand.words(command)
            _ = try DeveloperCommand.resolve(words)
        } catch { report?(error.localizedDescription, true); return }
        let job = Job(command: command, directory: project.folder)
        jobs[key] = job
        let session = SessionKey(.custom, "job-" + job.id.uuidString)
        let title = type == .server ? "Development server" : "Project checks"
        if type == .checks {
            publish?(Event(key: session, kind: .running, directory: project.folder, title: title,
                           work: WorkUpdate(taskLabel: command)))
        }
        let runner = job.runner
        Task { [weak self, filter] in
            let result = await Task.detached(priority: .utility) {
                Result {
                    if type == .server, let port = project.serverPort,
                       try LocalServers.scan(excluding: filter).contains(where: { $0.port == port }) {
                        throw DeveloperError.portOccupied(port)
                    }
                    return try runner.run(words, in: project.folder, timeout: type == .checks ? 3600 : nil)
                }
            }.value
            guard let self, self.running, self.jobs[key]?.id == job.id,
                  let completed = self.jobs.removeValue(forKey: key) else { return }
            self.lastScan = .distantPast
            if self.demo || self.filter.excludes(project.folder) { return }
            if completed.restart, let current = self.data.projects.first(where: { $0.id == project.id }) {
                self.startJob(current, type: type)
                return
            }
            let kind: Event.Kind
            let detail: String
            let update: WorkUpdate?
            switch result {
            case .success(let out):
                kind = out.stopped ? .interrupted : out.status == 0 ? .finished : .failed
                detail = out.stopped ? "Stopped" : "Exit \(out.status)"
                update = out.stopped ? nil : WorkUpdate.command(command, output: out.text, exit: Int(out.status),
                                                               folder: project.folder, watched: true)
            case .failure(let error):
                if case DeveloperError.portOccupied = error {
                    self.report?(error.localizedDescription, true)
                    self.refreshServers()
                    return
                }
                if completed.stopping || error is CancellationError {
                    kind = .interrupted
                    detail = "Stopped"
                    update = nil
                } else {
                    kind = .failed
                    detail = error.localizedDescription
                    update = WorkUpdate.command(command, output: detail, exit: 1, folder: project.folder, watched: true)
                }
            }
            if type == .checks || kind == .failed {
                self.publish?(Event(key: session, kind: kind, directory: project.folder, title: title,
                                    detail: detail, work: update))
            } else { self.report?("Server stopped.", false) }
            self.refreshServers()
            self.refreshGit()
        }
        if type == .server {
            report?("Starting \(project.name)…", false)
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(850))
                self?.refreshServers()
            }
        }
    }

    func stopJob(_ key: JobKey, restart: Bool = false) {
        guard var job = jobs[key], !job.stopping else { return }
        job.stopping = true
        job.restart = restart
        jobs[key] = job
        job.runner.stop()
    }

    func reconcile(_ activity: Activity) {
        guard !demo else { return }
        if let last = lastCompletion, activity.sessions[last.id] != last {
            let current = activity.sessions[last.id]
            lastCompletion = current?.phase == last.phase ? current : nil
        }
        let collisions = EditConflict.detect(Array(activity.sessions.values), excluding: filter)
        let first = collisions.first { !conflicts.contains($0) }
        if collisions != conflicts { conflicts = collisions }
        if let first {
            announce?(IslandCue(target: .conflict, provider: nil, title: "Overlapping edits",
                                line: "\(first.sessions.count) sessions edited \((first.path as NSString).lastPathComponent)", failed: true))
        }
    }

    func clearCompletionDelta() {
        completionTask?.cancel()
        completionTask = nil
        if completionDelta != nil { completionDelta = nil }
    }

    func prepareCompletion(_ session: Session) {
        clearCompletionDelta()
        guard let directory = session.directory, !session.work.files.isEmpty else { return }
        if demo {
            completionDelta = changes?.delta(observed: session.work.files, in: directory)
            return
        }
        guard let folder = ProjectPath.folder(directory, excluding: filter),
              data.projects.contains(where: { $0.folder == folder }) else { return }
        let workspace = GitWorkspace(folder: folder, excluding: filter)
        let paths = session.work.files
        completionTask = Task { [weak self] in
            let delta = await Task.detached(priority: .utility) {
                try? workspace.scan().delta(observed: paths, in: folder)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.completionDelta = delta
        }
    }

    func updateSessions(_ activity: Activity, old: [SessionKey: Session]) {
        guard !demo else { return }
        let finished = activity.sessions.values.filter { current in
            guard [.finished, .failed].contains(current.phase),
                  current.updated.timeIntervalSinceNow > -25, old[current.id]?.phase != current.phase else { return false }
            return current.id.provider == .custom || old[current.id]?.phase == .running || old[current.id]?.phase == .waiting ||
                current.work.started != nil || current.work.summary != nil
        }.max { $0.updated < $1.updated }
        guard let finished else { return }
        lastCompletion = finished
        if finished.phase == .failed || finished.work.diagnostic != nil { lastGit = .distantPast }
        let line = finished.work.summary ?? finished.work.diagnostic?.excerpt.split(separator: "\n").first.map(String.init)
            ?? finished.detail ?? finished.title ?? (finished.phase == .failed ? "Turn failed" : "Work complete")
        announce?(IslandCue(target: .session(finished.id), provider: finished.id.provider, title: finished.project,
                            line: line, failed: finished.phase == .failed || finished.work.tests?.success == false))
    }

    func launch(_ project: DeveloperProject, sessions: [Session], openSession: (Session) -> Void) {
        guard !demo, data.projects.contains(project),
              let folder = ProjectPath.folder(project.folder, excluding: filter), folder == project.folder else {
            if !demo { report?(DeveloperError.invalidProject.localizedDescription, true) }
            return
        }
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        openInEditor(url, editor: project.editor)
        if project.openTerminal { openApplication("com.apple.Terminal", with: url) }
        if project.launchServer && !project.server.isEmpty {
            let key = JobKey(projectID: project.id, type: .server)
            if jobs[key] == nil && preview(for: folder) == nil { startJob(project, type: .server) }
        }
        for session in launchSessions(for: project, from: sessions) { openSession(session) }
    }

    func launchSessions(for project: DeveloperProject, from sessions: [Session]) -> [Session] {
        guard project.openAgent, !filter.excludes(project.folder) else { return [] }
        var opened = Set<Provider>()
        var matches: [Session] = []
        for row in sessions.sorted(by: { $0.updated > $1.updated }) where row.id.provider != .custom {
            guard !opened.contains(row.id.provider), let dir = row.directory, !filter.excludes(dir),
                  (dir as NSString).standardizingPath == project.folder else { continue }
            matches.append(row)
            opened.insert(row.id.provider)
            if project.launchEachAgent != true { break }
        }
        return matches
    }

    func openFile(_ file: String, root: String, at line: Int? = nil, column: Int? = nil) {
        guard !demo, !ProjectPath.sensitive(file),
              let url = ProjectPath.file(file, under: root, excluding: filter) else {
            if !demo { report?(DeveloperError.forbiddenFile.localizedDescription, true) }
            return
        }
        let project = data.projects.filter { ProjectPath.contains(url.path, in: $0.folder) }
            .max { $0.folder.count < $1.folder.count }
        let fallback: DeveloperProject.Editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode") != nil
            ? .code : .finder
        openInEditor(url, editor: project?.editor ?? fallback, line: line, column: column)
    }

    private func openInEditor(_ file: URL, editor: DeveloperProject.Editor, line: Int? = nil, column: Int? = nil) {
        let bundle: String
        switch editor {
        case .finder:
            if file.hasDirectoryPath { NSWorkspace.shared.open(file) }
            else { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            return
        case .code: bundle = "com.microsoft.VSCode"
        case .cursor: bundle = "com.todesktop.230313mzl4w4u92"
        case .zed: bundle = "dev.zed.Zed"
        case .xcode: bundle = "com.apple.dt.Xcode"
        }
        if let line, editor == .code || editor == .cursor {
            var link = URLComponents()
            link.scheme = editor == .code ? "vscode" : "cursor"
            link.host = "file"
            link.path = file.path + ":\(line)" + (column.map { ":\($0)" } ?? "")
            if let url = link.url, let app = NSWorkspace.shared.urlForApplication(toOpen: url),
               Bundle(url: app)?.bundleIdentifier == bundle {
                NSWorkspace.shared.open(url)
                return
            }
        }
        openApplication(bundle, with: file)
    }

    private func openApplication(_ bundle: String, with file: URL) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
            report?("App unavailable. Showing the item in Finder.", true)
            return
        }
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init()) { [weak self] _, error in
            if error != nil { Task { @MainActor in self?.report?("Couldn’t open the selected application.", true) } }
        }
    }

    private func examples() {
        var project = DeveloperProject(folder: "/Projects/storefront")
        project.server = "npm run dev"
        project.checks = "npm test"
        project.editor = .code
        project.openTerminal = true
        project.github = "sample/storefront"
        project.vercel = "storefront"
        var sample = DeveloperData()
        try? sample.save(project)
        try? sample.save(SavedClip(title: "Review a change", text: "Check this change for accessibility regressions.", kind: .prompt))
        try? sample.save(SavedClip(title: "Run the checkout suite", text: "pnpm test --filter checkout", kind: .command))
        data = sample
        servers = [
            LocalServer(pid: 1001, birth: 1, name: "node", port: 3000, folder: project.folder, host: "127.0.0.1"),
            LocalServer(pid: 1002, birth: 2, name: "Python", port: 8080, folder: "/Projects/api-gateway", host: "127.0.0.1")
        ]
        changes = Changes(root: project.folder, branch: "feat/cart", files: [
            ChangeFile(path: "src/checkout/Cart.tsx", state: " M", added: 34, removed: 12),
            ChangeFile(path: "src/checkout/discount.ts", state: "M ", added: 17, removed: 3),
            ChangeFile(path: "src/checkout/Cart.test.tsx", state: "A ", added: 42, removed: 0)
        ])
        feeds[.github] = [Deployment(id: "ci", provider: .github, title: "Unit tests", branch: "feat/cart",
                                    phase: .passed, link: SourceUpdates.home, timestamp: Date().addingTimeInterval(-155))]
        feeds[.vercel] = [Deployment(id: "preview", provider: .vercel, title: "Preview", branch: "feat/cart",
                                    phase: .ready, link: SourceUpdates.home, timestamp: Date().addingTimeInterval(-96))]
        feedDate = Date()
    }
}
