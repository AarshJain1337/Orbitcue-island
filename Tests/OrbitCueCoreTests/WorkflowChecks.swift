import Foundation
import OrbitCueCore

extension OrbitCueCoreTests {
    func testTestEvidence() {
        for input in ["pytest", "python3 -m unittest", "go test ./...", "/bin/zsh -lc 'swift test'",
                      "npm run test:unit", "pnpm test", "npx playwright test", "cargo test", "xcodebuild -scheme Demo test",
                      "uv run pytest", "poetry run pytest -q", "uv run python -m pytest tests"] {
            let outcome = TestOutcome.parse(command: input, output: "4 passed", exit: 0)
            checkEqual(outcome?.count, 4)
            checkEqual(TestOutcome.parse(command: input, output: "", exit: 1)?.success, false)
            checkNil(TestOutcome.parse(command: input, output: "4 passed", exit: nil))
        }
        for input in ["test -d folder", "echo npm test", "false && swift test", "npm test || true",
                      "npm test | tail -20", "swift test --help", "git commit -m 'test something'",
                      "npm run check", "cat test", "npm run test | cat", "pytest --collect-only",
                      "bash -lc 'pytest || echo ignored'", "git diff -- test", "uv run python app.py", "uv sync", "uv run",
                      "uv run pytest --collect-only", "uv run pytest || true", "poetry install", "poetry run ruff check"] {
            checkNil(TestOutcome.parse(command: input, output: "4 passed", exit: 0))
        }
        checkNil(TestOutcome.parse(command: "npm test", output: "No tests found", exit: 0))
        checkNil(WorkUpdate.codex(["type": "agentMessage", "phase": "commentary", "text": "Working"], folder: "/repo"))
        checkNil(WorkUpdate.codex(["type": "commandExecution", "command": "swift test",
                                    "aggregatedOutput": "4 passed"], folder: "/repo"))
        let failed = WorkUpdate.codex(["type": "commandExecution", "command": "npm test", "status": "failed",
                                       "aggregatedOutput": "app.ts:17:2: error wrong type"], folder: "/repo")
        checkEqual(failed?.tests?.success, false)
        checkEqual(failed?.diagnostic?.location?.line, 17)
    }

    func testTurnActivityAndConflicts() throws {
        let folder = "/Projects/Example"
        let date = Date()
        let a = SessionKey(.codex, "codex-demo")
        let b = SessionKey(.claude, "claude-demo")
        let c = SessionKey(.codex, "another")
        var activity = Activity()
        func event(_ key: SessionKey, _ kind: Event.Kind, _ time: Double, _ work: WorkUpdate? = nil,
                   directory: String? = nil) {
            activity.apply(Event(key: key, kind: kind, date: date.addingTimeInterval(time),
                                 directory: directory ?? folder, work: work))
        }
        func conflicts() -> [EditConflict] { EditConflict.detect(Array(activity.sessions.values)) }
        let input: [String: Any] = ["session_id": b.id, "cwd": folder, "tool_name": "Edit",
                                    "tool_input": ["file_path": folder + "/src/main.ts", "old_string": "private sample"]]
        let changed = try unwrap(Adapters.hook(provider: .claude, event: "PostToolUse", input: input, environment: [:]))
        checkEqual(changed.work?.files, ["src/main.ts"])
        checkNil(WorkUpdate.hook("posttoolusefailure", input: input, directory: folder))
        let patch = WorkUpdate.hook("posttooluse", input: ["tool_name": "apply_patch",
                         "tool_input": ["input": "*** Update File: src/main.ts\n*** Add File: .env.test\n*** Add File: ../other.ts"]],
                                    directory: folder)
        checkEqual(patch?.files, ["src/main.ts"])
        let files = WorkUpdate.codex(["type": "fileChange", "status": "completed",
                                      "changes": [["path": folder + "/src/main.ts"], ["path": "src/second.ts"],
                                                  ["path": "/outside"], ["path": "auth.json"]]], folder: folder)
        checkEqual(files?.files, ["src/main.ts", "src/second.ts"])
        let tests = WorkUpdate.hook("posttooluse", input: ["tool_name": "Bash", "tool_input": ["command": "pytest"],
                      "tool_response": ["stdout": "11 passed", "interrupted": false]], directory: folder)
        checkEqual(tests?.tests?.count, 11)
        event(a, .running, 0, files)
        event(a, .work, 1, files)
        checkEqual(activity.sessions[a]?.work.files.count, 2)
        event(b, .running, 2, changed.work)
        event(c, .running, 3, patch, directory: "/Projects/Other")
        checkEqual(conflicts().first?.sessions, [b, a])
        checkEqual(conflicts().count, 1)
        check(EditConflict.detect(Array(activity.sessions.values), excluding: .init(["example"])).isEmpty)
        event(b, .waiting, 4)
        checkEqual(conflicts().count, 1)
        event(b, .running, 5, tests)
        event(a, .work, 6, WorkUpdate(files: ["src/main.ts"]), directory: folder)
        event(c, .running, 6, patch, directory: folder)
        checkEqual(conflicts().first?.sessions.count, 3)
        event(c, .finished, 7)
        event(b, .finished, 7, WorkUpdate.message("Completed changes.\nprivate sample", folder: folder))
        check(conflicts().isEmpty)
        let ended = try unwrap(activity.sessions[b])
        checkEqual(ended.work.summary, "Completed changes.")
        checkEqual(ended.work.tests?.count, 11)
        let record = String(decoding: try JSONEncoder().encode(SessionRecord(ended)), as: UTF8.self)
        checkFalse(record.contains("main.ts") || record.contains("Completed changes") || record.contains("private sample"))
        event(b, .running, 8)
        event(b, .work, 6, changed.work)
        checkEqual(activity.sessions[b]?.work.files, [])
        checkNil(activity.sessions[b]?.work.tests)
        checkNil(activity.sessions[b]?.work.summary)
        check(conflicts().isEmpty)
    }

    func testDeploymentReads() throws {
        var p = DeveloperProject(folder: "/Projects/Example")
        p.github = "sample/one"
        p.team = "team_example"
        p.vercel = "prj_example"
        let gh = try DeploymentFeed.request(for: .github, project: p, credential: nil)
        checkEqual(gh.httpMethod, "GET")
        checkEqual(gh.url?.absoluteString, "https://api.github.com/repos/sample/one/actions/runs?per_page=5")
        checkNil(gh.value(forHTTPHeaderField: "Authorization"))
        let v = try DeploymentFeed.request(for: .vercel, project: p, credential: "sample")
        checkEqual(v.url?.host, "api.vercel.com")
        check(v.url?.query?.contains("projectId=prj_example") == true)
        check(v.url?.query?.contains("teamId=team_example") == true)
        checkEqual(v.value(forHTTPHeaderField: "Authorization"), "Bearer sample")
        checkNil(try? DeploymentFeed.request(for: .vercel, project: p, credential: nil))
        checkNil(try? DeploymentFeed.request(for: .github, project: p, credential: "bad\nheader"))
        let data = Data(#"""
        {"workflow_runs":[
         {"id":1,"conclusion":null,"status":"in_progress","head_branch":"main","name":"test","updated_at":"2026-10-02T12:00:00Z"},
         {"id":2,"conclusion":"failure","html_url":"https://invalid.example/run"},
         {"id":3,"conclusion":"success"},{"id":3,"conclusion":"failure"},{"id":4,"conclusion":"cancelled"}]}
        """#.utf8)
        let runs = try DeploymentFeed.decode(data, provider: .github, project: p)
        checkEqual(runs.map(\.phase), [.running, .failed, .passed, .cancelled])
        check(runs[0].timestamp != nil)
        check(runs.allSatisfy { $0.link.host == "github.com" })
        let vercel = Data(#"""
        {"deployments":[
         {"uid":"a","readyState":"READY","target":"production","createdAt":1800000000000,
          "meta":{"githubCommitRef":"main"},"inspectorUrl":"https://vercel.com/team/demo/a"},
         {"uid":"b","state":"ERROR","inspectorUrl":"https://vercel.com.invalid.example/team"},
         {"uid":"c","state":"BUILDING","inspectorUrl":"https://account@vercel.com/private"}]}
        """#.utf8)
        let releases = try DeploymentFeed.decode(vercel, provider: .vercel, project: p)
        checkEqual(releases.map(\.phase), [.ready, .failed, .running])
        checkEqual(releases.first?.branch, "main")
        checkEqual(releases.first?.timestamp?.timeIntervalSince1970, 1_800_000_000)
        check(releases.allSatisfy { $0.link.host == "vercel.com" && $0.link.user == nil })
        checkNil(try? DeploymentFeed.decode(Data("{}".utf8), provider: .github, project: p))
        p.vercel = "demo"
        let query = try DeploymentFeed.request(for: .vercel, project: p, credential: "sample")
        check(query.url?.query?.contains("app=demo") == true)
        for invalid in ["..", "sample/../repo", "sample/..", "sample//x", "evil:x", "sample/owner?token=info", "@org/repo"] {
            p.github = invalid
            checkFalse(DeploymentFeed.valid(p))
        }
    }

    func testVersionRules() {
        check(SourceUpdates.newer("0.10.0", than: "0.9.20"))
        check(SourceUpdates.newer("v1.0", than: "0.99.123"))
        checkFalse(SourceUpdates.newer("0.3", than: "0.3.0"))
        checkFalse(SourceUpdates.newer("0.2.2", than: "0.3"))
        for invalid in ["1", "1.0.0.1", "1.0-beta", "1.x", "2. 3", "-1.0", "2.0\n", "1..3", "1.1000000"] {
            checkNil(SourceUpdates.version(invalid))
        }
    }

    func testUpdateMetadata() throws {
        func plist(version: String = "0.3.1", build: Any = "5", app: String = "dev.orbitcue.mac") throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: [
                "CFBundleIdentifier": app, "CFBundleShortVersionString": version, "CFBundleVersion": build,
                "SUFeedURL": "https://invalid.example/fake", "CFBundleExecutable": "ignored"
            ], format: .xml, options: 0)
        }
        let installed = try SourceUpdates.release(from: plist())
        checkEqual(installed.id, "0.3.1+5")
        checkEqual(SourceUpdates.Release(id: installed.id), installed)
        let rebuild = try SourceUpdates.release(from: plist(build: "6"))
        check(rebuild.newer(than: installed))
        checkEqual(rebuild.label(comparedTo: installed), "0.3.1 (build 6)")
        checkFalse(installed.newer(than: installed))
        checkFalse(installed.newer(than: rebuild))
        checkFalse(try SourceUpdates.release(from: plist(version: "0.3.0", build: "99")).newer(than: installed))
        check(try SourceUpdates.release(from: plist(version: "0.10.0", build: "1")).newer(than: installed))
        for invalid in try [plist(app: "other.app"), plist(version: "1.0 beta"), plist(build: 6),
                            plist(build: "6\n"), plist(build: "-3"), plist(build: "1234567890"),
                            Data(repeating: 65, count: 65_536), Data("not a plist".utf8)] {
            checkNil(try? SourceUpdates.release(from: invalid))
        }
        let notice = SourceUpdates.notice(automatic: true)
        for detail in ["hourly", "doesn’t install", "Download", "source"] { check(notice.contains(detail)) }
        check(SourceUpdates.notice(automatic: false).contains("doesn’t install"))
        checkFalse(SourceUpdates.notice(automatic: false).contains("hourly"))
        checkEqual(SourceUpdates.guide.host, "github.com")
        checkEqual(SourceUpdates.guide.scheme, "https")
    }

    func testPublicProjectReads() async throws {
        let version = try await SourceUpdates.latest()
        check(SourceUpdates.version(version) != nil)
        var project = DeveloperProject(folder: "/sample")
        project.github = SourceUpdates.repository
        let runs = try await DeploymentFeed.fetch(.github, project: project, credential: nil)
        check(runs.allSatisfy { $0.provider == .github && $0.link.host == "github.com" })
        print("Public OrbitCue source version \(version), \(runs.count) workflow runs")
    }
}
