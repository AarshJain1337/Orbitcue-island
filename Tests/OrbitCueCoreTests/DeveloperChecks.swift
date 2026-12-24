import Darwin
import Foundation
import OrbitCueCore

extension OrbitCueCoreTests {
    func testDeveloperData() throws {
        let words = try DeveloperCommand.words(#"npm run dev -- --name "hello world" 'two more' a\ b """#)
        checkEqual(words, ["npm", "run", "dev", "--", "--name", "hello world", "two more", "a b", ""])
        for bad in ["", "echo a | cat", "cd test && run", "echo $(whoami)", "echo 'unfinished",
                    "echo a\necho b", "echo oops\\", "echo --token hidden", "./local-tool"] {
            checkNil(try? DeveloperCommand.words(bad))
        }
        try withDirectory { root in
            let folder = root.resolvingSymlinksInPath()
            let file = folder.appendingPathComponent("source.swift")
            try Data("hello".utf8).write(to: file)
            let symlink = folder.appendingPathComponent("linked.swift")
            try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: file)
            checkEqual(ProjectPath.file("source.swift", under: folder.path, excluding: .init()), file)
            checkNil(ProjectPath.file("linked.swift", under: folder.path, excluding: .init()))
            checkNil(ProjectPath.file("source.swift", under: folder.path, excluding: .init(["source"])))
            checkNil(ProjectPath.relative("../other", to: folder.path))
            let store = LocalStore(root: folder.appendingPathComponent("store"))
            var config = DeveloperData()
            let project = DeveloperProject(folder: folder.path)
            try config.save(project)
            var invalid = project
            invalid.serverPort = 65536
            checkNil(try? config.save(invalid))
            invalid.serverPort = 0
            checkNil(try? config.save(invalid))
            checkNil(try? config.save(DeveloperProject(folder: folder.path)))
            let clip = SavedClip(title: "Example", text: "let word = 1", kind: .snippet)
            try config.save(clip)
            checkNil(try? config.save(SavedClip(title: "", text: "API_KEY=not-for-sharing", kind: .snippet)))
            try store.saveDeveloperData(config)
            checkEqual(try store.loadDeveloperData(), config)
            let path = store.root.appendingPathComponent("developer.json").path
            let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
            checkEqual(mode?.intValue, 0o600)
        }
    }

    func testDiagnostics() throws {
        let text = "\u{1b}[31msrc/view.tsx:14:2: error missing value\u{1b}[0m\nAuthorization: Bearer private-token\npassword=unsafe\ntrace"
        let issue = Diagnostic(command: "npm test", output: text, folder: "/projects/example")
        checkEqual(issue.location, CodeLocation(path: "src/view.tsx", line: 14, column: 2))
        check(issue.draft.contains("missing value"))
        for secret in ["private-token", "unsafe", "\u{1b}"] { checkFalse(issue.draft.contains(secret)) }
        let python = Diagnostic(command: "pytest", output: #"File "/projects/a/test.py", line 7"#, folder: "/projects/a")
        checkEqual(python.location, CodeLocation(path: "test.py", line: 7))
        let outside = Diagnostic(command: "swift build", output: "../other/secret.swift:7:2: error", folder: "/projects/a")
        checkNil(outside.location)
        checkEqual(TestOutcome.parse(command: "swift test", output: "Executed 14 tests, with 0 failures", exit: 0)?.count, 14)
        checkEqual(TestOutcome.parse(command: "npm test", output: "14 passed", exit: 1)?.success, false)
        checkNil(TestOutcome.parse(command: "echo hello", output: "14 passed", exit: 0))
        checkNil(TestOutcome.parse(command: "pytest", output: "14 passed", exit: nil))
    }

    func testPace() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = start.addingTimeInterval(3600)
        var pace = UsagePace()
        func record(_ used: Double, _ offset: Double, next: Date? = nil) -> Limit {
            let item = Limit(label: "5-hour window", used: used, reset: next ?? reset)
            let time = start.addingTimeInterval(offset)
            pace.record(Usage(limits: [item], date: time), for: .codex, now: time)
            return item
        }
        let first = record(10, 0)
        checkNil(pace.projection(for: .codex, limit: first, now: start))
        let slow = record(11, 360)
        let steady = try unwrap(pace.projection(for: .codex, limit: slow, now: start.addingTimeInterval(360)))
        checkNil(steady.depletion)
        checkEqual(steady.leftAtReset, 80)
        let fast = record(60, 600)
        let high = try unwrap(pace.projection(for: .codex, limit: fast, now: start.addingTimeInterval(600)))
        checkEqual(high.depletion, start.addingTimeInterval(1080))
        checkNil(pace.projection(for: .claude, limit: fast, now: start.addingTimeInterval(600)))
        checkNil(pace.projection(for: .codex, limit: fast, now: start.addingTimeInterval(2400)))
        try withDirectory { root in
            let store = LocalStore(root: root.appendingPathComponent("pace"))
            try store.savePace(pace)
            checkEqual(store.loadPace(), pace)
            try store.savePace(nil)
            checkEqual(store.loadPace(), UsagePace())
        }
        let changed = record(4, 800, next: reset.addingTimeInterval(3600))
        checkNil(pace.projection(for: .codex, limit: changed, now: start.addingTimeInterval(800)))
    }

    func testRealGitAndCommands() throws {
        try withDirectory { base in
            let root = base.resolvingSymlinksInPath()
            let cmd = LocalCommand()
            let output = try cmd.run(["/usr/bin/printf", "%s", "1234567890"], in: root.path, timeout: 1, limit: 5)
            checkEqual(output.text, "67890")
            check(output.truncated)
            let failure = try LocalCommand().run(["/usr/bin/false"], in: root.path, timeout: 2)
            checkEqual(failure.status, 1)
            do {
                _ = try LocalCommand().run(["/bin/sleep", "5"], in: root.path, timeout: 0.1)
                check(false)
            } catch DeveloperError.timeout {}
            func git(_ args: [String]) throws {
                try self.git(args, in: root)
            }
            let workspace = GitWorkspace(folder: root.path)
            checkNil(try? workspace.scan())
            try git(["init", "-q"])
            let file = root.appendingPathComponent("one file.swift")
            try Data("first\n".utf8).write(to: file)
            try git(["add", "--", file.lastPathComponent])
            let initial = try workspace.scan()
            checkEqual(initial.added, 1)
            checkEqual(initial.files.first?.staged, true)
            try git(["commit", "-qm", "base"])
            try Data("next\nnew\n".utf8).write(to: file)
            try git(["add", "--", file.lastPathComponent])
            try Data("next\nnew\nunstaged\n".utf8).write(to: file)
            let extra = root.appendingPathComponent("new.txt")
            try Data("added\n".utf8).write(to: extra)
            try Data("hidden\n".utf8).write(to: root.appendingPathComponent(".env"))
            let now = try workspace.scan()
            checkEqual(now.added, 3)
            checkEqual(now.removed, 1)
            checkEqual(now.files.count, 2)
            check(now.hasHiddenChanges)
            let tracked = try unwrap(now.files.first(where: { $0.staged }))
            let fresh = try unwrap(now.files.first(where: { $0.untracked }))
            let delta = try unwrap(now.delta(observed: [tracked.path, tracked.path, fresh.path], in: root.path))
            checkEqual(delta.added, 3)
            checkEqual(delta.removed, 1)
            checkNil(now.delta(observed: [fresh.path], in: root.path))
            checkNil(now.delta(observed: [tracked.path], in: "/another/project"))
            check(try workspace.patch(for: tracked, in: now).contains("+unstaged"))
            check(try workspace.patch(for: fresh, in: now).contains("+added"))
            checkNil(try? GitWorkspace(folder: root.path, excluding: .init([root.path])).scan())
        }
    }

    /// The listener and all commands below belong to this temporary directory.
    /// No actions are issued to a process found outside this test.
    func testLocalListener() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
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
        let controller = LocalCommand()
        let server = Task.detached {
            try controller.run(["python3", "-c", script],
                               in: root.path, timeout: 18)
        }
        defer { controller.stop() }
        var listener: LocalServer?
        for _ in 0..<18 {
            try await Task.sleep(for: .milliseconds(120))
            listener = try LocalServers.scan().first { $0.pid == controller.pid && $0.folder == root.path }
            if listener != nil { break }
        }
        guard let item = listener else {
            controller.stop()
            _ = try? await server.value
            throw DeveloperError.serverChanged
        }
        check(item.url?.host == "127.0.0.1")
        check(controller.owns(item.pid))
        let changed = LocalServer(pid: item.pid, birth: 1, name: item.name, port: item.port, folder: root.path, host: item.host)
        checkNil(try? LocalServers.stop(changed, excluding: .init()))
        checkFalse(try LocalServers.scan(excluding: .init([root.path])).contains(item))
        check(controller.owns(item.pid))
        try LocalServers.stop(item, excluding: .init())
        _ = try await server.value
        checkFalse(try LocalServers.scan().contains(item))
    }
}
