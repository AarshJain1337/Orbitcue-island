#if DEBUG
import AppKit
import Foundation
import OrbitCueCore

/// End-to-end checks for the actual app model, its private local store, Git,
/// a watched command and a disposable server. Never starts an agent or opens
/// the person's projects, settings, clipboard or deployment credentials.
@MainActor
enum DeveloperVerification {
    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ reason: String) { description = reason }
    }

    private static func require(_ test: @autoclosure () throws -> Bool, _ name: String) throws {
        guard try test() else { throw Failure(name) }
    }

    private static func wait(_ name: String, until condition: () -> Bool) async throws {
        for _ in 0..<125 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(80))
        }
        throw Failure("Timed out waiting for " + name)
    }

    static func run() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repo = base.appendingPathComponent("Store demo", isDirectory: true)
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let root = repo.resolvingSymlinksInPath().path
        let store = LocalStore(root: base.appendingPathComponent("store", isDirectory: true))
        try store.prepare()
        #if !ORBITCUE_SPARKLE
        try await verifyUpdateReminders(store: store)
        #endif
        let model = AppModel(store: store)
        let hub = model.dev
        hub.start(store: store, filter: ProjectFilter())
        hub.completionAlerts = true
        defer { hub.stop(); model.dismissCue() }
        let initGit = try LocalCommand().run(["/usr/bin/git", "init", "-q"], in: root, timeout: 5,
                                              environment: ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null",
                                                            "GIT_CONFIG_NOSYSTEM": "1"])
        try require(initGit.status == 0, "Initialize repo")
        let problem = "print('app.py:9:2: error expected a value')\nprint('password=synthetic-value')\nraise SystemExit(7)\n"
        try Data(problem.utf8).write(to: repo.appendingPathComponent("check.py"))
        try Data("print(42)\n".utf8).write(to: repo.appendingPathComponent("app.py"))
        var p = DeveloperProject(folder: root)
        p.checks = "python3 check.py"
        // http.server resolves its host name after binding and before listening.
        // A slow resolver can hold that up for longer than these checks wait.
        let script = """
        import http.server, socketserver
        class Server(http.server.ThreadingHTTPServer):
            def server_bind(self):
                socketserver.TCPServer.server_bind(self)
                self.server_name, self.server_port = self.server_address[:2]
        Server(("127.0.0.1", 0), http.server.SimpleHTTPRequestHandler).serve_forever()
        """
        let serve = base.appendingPathComponent("serve.py").path
        try Data(script.utf8).write(to: URL(fileURLWithPath: serve))
        p.server = "python3 '\(serve)'"
        try hub.saveProject(p, credentials: [:], clear: [])
        try require(hub.project == p, "Selected project")
        try await wait("Git scan") { !hub.gitBusy }
        guard let item = hub.changes?.files.first(where: { $0.path == "app.py" }) else {
            throw Failure(hub.gitError ?? "Git result missing")
        }
        hub.inspect(item)
        try await wait("read patch") { !hub.gitBusy }
        try require(hub.patch?.contains("+print(42)") == true, "Untracked patch")
        hub.overview()
        let clip = SavedClip(title: "Review", text: "Review these files", kind: .prompt)
        try hub.saveClip(clip)
        let local = try store.loadDeveloperData()
        try require(local.projects == [p] && local.clips == [clip], "Persistent settings")
        hub.removeClip(clip.id)
        try require(try store.loadDeveloperData().clips.isEmpty, "Remove clip")
        print("Dev project, read-only Git inspection and clip save/load/remove passed")

        let key = DeveloperHub.JobKey(projectID: p.id, type: .checks)
        hub.startJob(p, type: .checks)
        try require(hub.jobs[key] != nil, "Checks started")
        try await wait("check command") { hub.jobs[key] == nil && model.cue != nil }
        guard let alert = model.cue, let report = hub.lastCompletion,
              let issue = report.work.diagnostic else { throw Failure("No error report") }
        try require(alert.failed && report.phase == .failed && report.detail == "Exit 7", "Failure status")
        try require(issue.location == CodeLocation(path: "app.py", line: 9, column: 2), "Failure location")
        try require(!issue.draft.contains("synthetic-value") && issue.draft.contains("expected a value"), "Redaction")
        model.showCue(alert)
        try require(model.selection?.id == report.id && model.cue == nil, "Open alert")
        model.beginPrompt(text: issue.draft, folder: root, provider: .codex, diagnostic: true)
        guard let draft = model.prompt else { throw Failure("No prompt") }
        try require(draft.isDiagnostic && draft.text == issue.draft && draft.destination == nil, "Review step")
        model.sendPrompt(draft)
        try require(model.prompt === draft, "No fallback to an unrelated agent")
        model.parkPrompt()
        model.beginPrompt()
        try require(model.prompt === draft, "Resume draft")
        model.prompt = nil
        p.checks = "/usr/bin/true"
        try hub.saveProject(p, credentials: [:], clear: [])
        hub.startJob(p, type: .checks)
        try await wait("successful check") { hub.jobs[key] == nil && model.cue != nil }
        try require(hub.lastCompletion?.phase == .finished && model.cue?.failed == false, "Success alert")
        model.dismissCue()
        print("Real exit 7 and exit 0, completion alerts, file location, redaction, prompt review and draft resume passed")

        let serverKey = DeveloperHub.JobKey(projectID: p.id, type: .server)
        hub.startJob(p, type: .server)
        guard let first = hub.jobs[serverKey] else { throw Failure("Server did not start") }
        defer { first.runner.stop() }
        hub.startJob(p, type: .server)
        try require(hub.jobs[serverKey]?.id == first.id, "Duplicate server prevention")
        func listener(_ job: DeveloperHub.Job) async throws -> LocalServer {
            for _ in 0..<40 {
                hub.refreshServers()
                try await wait("listener snapshot") { !hub.scanning }
                if let item = hub.preview(for: root), job.runner.owns(item.pid), hub.owner(of: item) == serverKey {
                    return item
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            // Report only this fixture. Other listeners belong to the person.
            let found = hub.servers.filter { ProjectPath.contains($0.folder, in: root) }
                .map { "\($0.name) port \($0.port) owned \(job.runner.owns($0.pid))" }
            let active = hub.jobs[serverKey]?.id == job.id
            throw Failure("No owned listener. Job active \(active), process running \(job.runner.pid != nil), "
                + "scan error \(hub.serverError != nil), fixture listeners \(found), other listeners "
                + "\(hub.servers.count - found.count), completion \(hub.lastCompletion?.detail ?? "none"), "
                + "notice \(model.failure ?? "none")")
        }
        func read(_ item: LocalServer) async throws {
            guard let url = item.url?.appendingPathComponent("app.py"), url.host == "127.0.0.1" else {
                throw Failure("Invalid loopback address")
            }
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let (body, _) = try await session.data(for: URLRequest(url: url, timeoutInterval: 3))
            try require(body == Data("print(42)\n".utf8), "Wrong preview contents")
        }
        let address = try await listener(first)
        try await read(address)
        let other = base.appendingPathComponent("Other", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        var collision = DeveloperProject(folder: other.resolvingSymlinksInPath().path)
        collision.server = "/usr/bin/touch unexpected-server-start"
        collision.serverPort = address.port
        try hub.saveProject(collision, credentials: [:], clear: [])
        try require(hub.portConflict(for: collision) == address && hub.preview(for: collision.folder) == nil,
                    "Conflicting listener is identified without being selected")
        let conflictKey = DeveloperHub.JobKey(projectID: collision.id, type: .server)
        hub.startJob(collision, type: .server)
        try await wait("port preflight") { hub.jobs[conflictKey] == nil }
        try require(model.failure == DeveloperError.portOccupied(address.port).localizedDescription &&
                    !fm.fileExists(atPath: other.appendingPathComponent("unexpected-server-start").path),
                    "Port conflict blocks command execution")
        try await read(address)
        hub.removeProject(collision)
        hub.select(p)
        print("Port conflict identified, second command blocked and original server preserved")
        hub.stopJob(serverKey, restart: true)
        try await wait("restart") { hub.jobs[serverKey].map { $0.id != first.id } == true }
        guard let second = hub.jobs[serverKey] else { throw Failure("No restarted server") }
        defer { second.runner.stop() }
        let restarted = try await listener(second)
        try require(address.pid != restarted.pid && !first.runner.owns(address.pid), "New owner after restart")
        try await read(restarted)
        hub.confirmStop(restarted)
        try await wait("confirmed stop") { hub.jobs[serverKey] == nil }
        hub.refreshServers()
        try await wait("final scan") { !hub.scanning }
        try require(!hub.servers.contains(restarted), "Stop removed listener")
        print("Managed localhost started, fetched, restarted on a new process, fetched again and stopped")

        // Exercise the launcher/worker relationship used by package managers.
        let worker = """
        import subprocess, sys
        subprocess.run([sys.executable, "\(serve)"])
        """
        try Data(worker.utf8).write(to: repo.appendingPathComponent("launcher.py"))
        p.server = "python3 launcher.py"
        try hub.saveProject(p, credentials: [:], clear: [])
        hub.startJob(p, type: .server)
        guard let launcher = hub.jobs[serverKey] else { throw Failure("No server launcher") }
        defer { launcher.runner.stop() }
        let nested = try await listener(launcher)
        try require(nested.pid != launcher.runner.pid, "Server owned through process group")
        hub.finishJobs()
        try await wait("graceful shutdown") { !hub.hasJobs }
        try require(!LocalServers.scan().contains(nested), "Shutdown removed the worker")
        print("Quit stopped the managed launcher and its child listener")

        try await Task.sleep(for: .milliseconds(740))
        try require(store.loadHistory().count == 2, "Recent sessions saved")
        let recent = try String(contentsOf: store.root.appendingPathComponent("recent.json"), encoding: .utf8)
        try require(!recent.contains("expected a value") && !recent.contains("check.py"), "No output or command in history")
        hub.changeFilter(.init([root]))
        try require(hub.data.projects.isEmpty && hub.changes == nil && hub.servers.isEmpty, "Exclusion clears UI")
        hub.startJob(p, type: .checks)
        try require(!hub.hasJobs, "Excluded project cannot run")
        hub.changeFilter(.init())
        hub.removeProject(p)
        try require(try store.loadDeveloperData().projects.isEmpty, "Project removal")
        try require(fm.fileExists(atPath: repo.appendingPathComponent("app.py").path), "Files preserved")
        print("History privacy, project exclusions and removal passed")
        try await checkDeployments(folder: root, store: store)
        try checkPromptRouting(store: store)
    }

    private final class Fixture: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [IntegrationService: String] = [:]
        private var finished = false

        func read(_ service: IntegrationService) -> String? { lock.withLock { values[service] } }
        func write(_ token: String?, to service: IntegrationService) throws {
            if service == .vercel && token == "simulate-write-error" { throw DeveloperError.noAccess }
            lock.withLock { values[service] = token }
        }
        func complete() { lock.withLock { finished = true } }
        func fetch(_ service: IntegrationService, credential: String?) throws -> [Deployment] {
            guard credential == read(service) else { throw DeveloperError.noAccess }
            let phase: Deployment.Phase = service == .github ? (lock.withLock { finished } ? .failed : .running) : .ready
            return [Deployment(id: "job", provider: service, title: "Test", phase: phase, link: SourceUpdates.home)]
        }
    }

    private static func checkDeployments(folder: String, store: LocalStore) async throws {
        let fixture = Fixture()
        let client = DeploymentClient(read: { service, _, _ in fixture.read(service) },
                                      write: { value, service, _ in try fixture.write(value, to: service) },
                                      fetch: { service, _, credential in try fixture.fetch(service, credential: credential) })
        let hub = DeveloperHub(client: client)
        hub.start(store: store, filter: .init())
        defer { hub.stop() }
        var notices: [IslandCue] = []
        hub.announce = { notices.append($0) }
        var project = DeveloperProject(folder: folder)
        project.github = "sample/demo"
        project.vercel = "demo"
        try hub.saveProject(project, credentials: [.github: "previous-one", .vercel: "previous-two"], clear: [])
        try await wait("first deployment fetch") { !hub.feedBusy }
        try require(hub.feeds[.github]?.first?.phase == .running && hub.feeds[.vercel]?.first?.phase == .ready,
                    "Read both providers")
        try require(notices.isEmpty, "Do not alert for old results")
        fixture.complete()
        hub.refreshDeployments()
        try await wait("second deployment fetch") { !hub.feedBusy }
        try require(notices.count == 1 && notices.first?.failed == true, "Single failure notice")
        hub.refreshDeployments()
        try await wait("repeat deployment fetch") { !hub.feedBusy }
        try require(notices.count == 1, "No duplicate failure notice")
        var draft = project
        draft.label = "Changed"
        do {
            try hub.saveProject(draft, credentials: [.github: "new-one", .vercel: "simulate-write-error"], clear: [])
            throw Failure("Unexpected mock credential success")
        } catch DeveloperError.noAccess {}
        try require(fixture.read(.github) == "previous-one" && fixture.read(.vercel) == "previous-two", "Restore tokens")
        try require(try store.loadDeveloperData().projects == [project], "Restore project settings")
        let storedText = try String(contentsOf: store.root.appendingPathComponent("developer.json"), encoding: .utf8)
        try require(!storedText.contains("previous-"), "Deployment tokens do not appear in saved settings")
        try hub.saveProject(draft, credentials: [:], clear: [.github])
        try require(fixture.read(.github) == nil && fixture.read(.vercel) == "previous-two", "Clear individual token")
        draft.vercel = ""
        hub.removeProject(draft)
        try require(fixture.read(.vercel) == nil, "Remove all saved tokens regardless of unsaved draft")
        print("Simulated GitHub and Vercel status transitions, credential rollback and removal passed")
    }

    private static func checkPromptRouting(store: LocalStore) throws {
        let model = AppModel(store: store)
        model.setDemo(true)
        guard let live = model.running.first(where: { $0.id.provider == .codex }) else { throw Failure("No sample Codex") }
        var launch = DeveloperProject(folder: "/Projects/storefront")
        let all = model.sessions
        try require(model.dev.launchSessions(for: launch, from: all).isEmpty, "Launcher requires an opt-in")
        launch.openAgent = true
        try require(model.dev.launchSessions(for: launch, from: all).map(\.id.provider) == [.codex], "Latest matching session")
        launch.launchEachAgent = true
        try require(model.dev.launchSessions(for: launch, from: all).map(\.id.provider) == [.codex, .claude],
                    "One matching session per provider")
        model.beginPrompt(text: "Example", target: .init(.codex, "gone"))
        try require(model.prompt?.destination == nil, "Do not send a disconnected draft to another chat")
        model.beginPrompt(text: "Example", folder: "/Projects/Other", provider: .codex, diagnostic: true)
        try require(model.prompt?.destination == nil, "Do not cross projects")
        model.beginPrompt(text: "Example", folder: live.directory, provider: .claude, diagnostic: true)
        try require(model.prompt?.destination == nil, "Do not cross providers")
        model.beginPrompt(text: "Example", folder: live.directory, provider: .codex, diagnostic: true)
        guard let draft = model.prompt else { throw Failure("Missing draft") }
        try require(draft.destination == live.id, "Select a unique matching destination")
        model.sendPrompt(draft)
        try require(model.selection?.id == live.id && model.prompt == nil, "Open matching session after send")
        print("Quick prompt destination, disconnected chat and provider/project isolation passed")
    }

    #if !ORBITCUE_SPARKLE
    private static func verifyUpdateReminders(store: LocalStore) async throws {
        let suite = "dev.orbitcue.tests." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite),
              let installed = SourceUpdates.Release(version: "0.3.0", build: "4"),
              let next = SourceUpdates.Release(version: "0.3.1", build: "5"),
              let later = SourceUpdates.Release(version: "0.3.1", build: "6")
        else { throw Failure("Update fixtures") }
        defer { defaults.removePersistentDomain(forName: suite) }
        var result: Result<SourceUpdates.Release, Error> = .success(next)
        var reads = 0
        func checker(_ current: SourceUpdates.Release) -> AppUpdates {
            AppUpdates(defaults: defaults, installed: current) {
                reads += 1
                return try result.get()
            }
        }
        let first = checker(installed)
        let model = AppModel(store: store, updates: first)
        model.dev.completionAlerts = false
        model.expanded = true
        first.start()
        first.check()
        try await wait("initial update") { !first.checking }
        try require(first.automatic && first.available == next && reads == 1, "Coalesced automatic check")
        let now = Date()
        first.checkIfDue(now: now.addingTimeInterval(1800))
        try require(!first.checking, "Throttle automatic reads")
        model.checkUpdateNotice(now: now)
        try require(model.cue == nil && first.reminder() == next, "Preserve expanded island")
        model.expanded = false
        model.cue = IslandCue(target: .conflict, provider: nil, title: "Conflict", line: "File", failed: false)
        model.checkUpdateNotice(now: now)
        try require(model.cue?.target == .conflict, "Keep existing completion")
        model.dismissCue()
        let key = SessionKey(.custom, "test-prompt")
        model.dev.publish?(Event(key: key, kind: .waiting))
        model.checkUpdateNotice(now: now)
        try require(!model.waiting.isEmpty && model.cue == nil, "Do not cover a pending input")
        model.dev.publish?(Event(key: key, kind: .finished))
        model.checkUpdateNotice(now: now)
        guard let notice = model.cue, notice.target == .update(next) else { throw Failure("Missing update alert") }
        model.remindTomorrow(notice, now: now)
        try require(model.cue == nil && first.reminder(now: now) == nil, "Snooze")
        first.stop()

        let resumed = checker(installed)
        resumed.start()
        try require(!resumed.checking && reads == 1 && resumed.available == next, "Reuse fresh verified metadata")
        try require(resumed.reminder(now: now.addingTimeInterval(12 * 3600)) == nil, "Snooze across restart")
        try require(resumed.reminder(now: now.addingTimeInterval(26 * 3600)) == next, "Remind next day")
        result = .success(later)
        resumed.checkIfDue(now: now.addingTimeInterval(3601))
        try await wait("new build") { !resumed.checking }
        try require(resumed.reminder() == later && reads == 2, "New version bypasses previous snooze")
        resumed.didPresent(later)
        resumed.stop()
        let afterRestart = checker(installed)
        afterRestart.start()
        try require(afterRestart.reminder() == nil && afterRestart.available == later, "No repeat after restart")
        result = .failure(DeveloperError.badResponse)
        afterRestart.check()
        try await wait("offline") { !afterRestart.checking }
        try require(afterRestart.available == later && afterRestart.reminder() == nil, "Retain known version offline")
        afterRestart.toggleChecks()
        afterRestart.stop()
        let disabled = checker(installed)
        disabled.start()
        disabled.checkIfDue(now: .distantFuture)
        try require(!disabled.automatic && !disabled.checking && disabled.reminder() == nil, "Respect opt-out")
        result = .success(installed)
        disabled.check()
        try await wait("manual check") { !disabled.checking }
        try require(disabled.available == nil && reads == 4, "Manual check and withdrawn update")
        disabled.toggleChecks()
        disabled.stop()
        try require(!disabled.checking && disabled.reminder() == nil, "Cancel on stop")
        print("Update timing, alert priority, snooze, restart, newer builds, offline state and opt-out passed")
    }
    #endif
}
#endif
