import Foundation
import OrbitCueCore


final class OrbitCueCoreTests {
    func testConcurrentSessionsStayIndependentAndClearRequests() throws {
        var activity = Activity()
        let codex = SessionKey(.codex, "same")
        let claude = SessionKey(.claude, "same")
        let now = Date()
        let request = PendingRequest(id: "c1", kind: .approval, route: .codex, title: "Read file", detail: "cat notes.txt")
        activity.apply(Event(key: codex, kind: .running, date: now, host: .chatgpt, directory: "/repos/one"))
        activity.apply(Event(key: claude, kind: .running, date: now, host: .superset, directory: "/repos/two"))
        activity.apply(Event(key: codex, kind: .request, date: now.addingTimeInterval(1), request: request))
        activity.apply(Event(key: claude, kind: .finished, date: now.addingTimeInterval(2)))
        activity.apply(Event(key: codex, kind: .finished, date: now.addingTimeInterval(-1)))
        checkEqual(activity.sessions[codex]?.phase, .waiting)
        checkEqual(activity.sessions[claude]?.phase, .finished)
        checkEqual(activity.sessions[codex]?.project, "one")
        activity.apply(Event(key: codex, kind: .resolved, date: now.addingTimeInterval(3), requestID: request.id))
        checkEqual(activity.sessions[codex]?.phase, .running)
        checkEqual(activity.sessions[codex]?.requests, [])
    }

    func testDisconnectAndExpiryRemoveActionability() {
        let codex = SessionKey(.codex, "c")
        let claude = SessionKey(.claude, "a")
        let now = Date()
        let c = PendingRequest(id: "x", kind: .approval, route: .codex, title: "Command", detail: "pwd")
        let a = PendingRequest(id: "y", kind: .approval, route: .claudeChannel, title: "Command", detail: "pwd",
                               expires: now.addingTimeInterval(2))
        var activity = Activity()
        activity.apply(Event(key: codex, kind: .request, date: now, request: c))
        activity.apply(Event(key: claude, kind: .request, date: now, request: a))
        activity.disconnect(.codex)
        checkEqual(activity.sessions[codex]?.requests, [])
        checkEqual(activity.sessions[claude]?.requests, [a])
        activity.expire(now: now.addingTimeInterval(3))
        checkEqual(activity.sessions[claude]?.requests, [])
        checkEqual(activity.sessions[claude]?.phase, .waiting)
    }

    func testNamedProviderPayloadsAndHostDetection() throws {
        let cases: [(Provider, String, [String: Any], [String: String], AgentHost, Event.Kind)] = [
            (.codex, "UserPromptSubmit", ["cwd": "/repos/one", "session_id": "codex"], ["ORBITCUE_HOST": "chatgpt"], .chatgpt, .running),
            (.codex, "PermissionRequest", ["cwd": "/repos/one", "session_id": "desktop", "originator": "Codex Desktop"], [:], .chatgpt, .waiting),
            (.codex, "UserPromptSubmit", ["cwd": "/repos/one", "session_id": "desktop"], ["__CFBundleIdentifier": "com.openai.codex"], .chatgpt, .running),
            (.codex, "Interrupt", ["cwd": "/repos/one", "session_id": "codex"], ["TERM_PROGRAM": "Apple_Terminal"], .terminal, .interrupted),
            (.claude, "Stop", ["cwd": "/repos/two", "session_id": "claude"], ["SUPERSET_WORKSPACE_ID": "example"], .superset, .finished),
            (.claude, "PermissionRequest", ["cwd": "/repos/two", "session_id": "claude"], ["CLAUDE_CODE_ENTRYPOINT": "claude-desktop"], .claudeDesktop, .waiting),
            (.claude, "UserPromptSubmit", ["cwd": "/repos/two", "session_id": "claude"], ["TERM_PROGRAM": "vscode"], .vscode, .running),
            (.copilot, "agentStop", ["cwd": "/repos/three", "sessionId": "copilot"], [:], .vscode, .finished),
            (.cursor, "stop", ["workspace_roots": ["/repos/four"], "conversation_id": "cursor", "status": "aborted"], [:], .cursor, .interrupted),
            (.antigravity, "PreInvocation", ["cwd": "/repos/five", "conversationId": "antigravity"], [:], .antigravity, .running)
        ]
        for (provider, name, payload, env, host, kind) in cases {
            let event = try unwrap(Adapters.hook(provider: provider, event: name, input: payload, environment: env))
            checkEqual(event.key.provider, provider)
            checkEqual(event.host, host)
            checkEqual(event.kind, kind)
            check(event.directory?.hasPrefix("/repos/") == true)
        }
        checkNil(Adapters.hook(provider: .claude, event: "Stop", input: ["session_id": "x", "cursor_version": "3"],
                                   environment: [:]))
    }

    func testUsageIsOptionalAndSourceSpecific() throws {
        check(Adapters.codexLimits([:]).isEmpty)
        let limits = Adapters.codexLimits(["rateLimits": ["primary": ["usedPercent": 22, "windowDurationMins": 300]]])
        checkEqual(limits.first?.label, "5-hour window")
        checkEqual(limits.first?.used, 22)
        checkNil(limits.first?.reset)
        let event = try unwrap(Adapters.claudeStatus([
            "session_id": "one", "rate_limits": ["seven_day": ["used_percentage": 91, "resets_at": 1_800_000_000]],
            "cost": ["total_cost_usd": 1.20], "context_window": ["total_input_tokens": 110, "total_output_tokens": 20]
        ]))
        checkEqual(event.usage?.limits.first?.label, "Weekly window")
        checkEqual(event.usage?.tokens, 130)
        checkEqual(event.usage?.estimatedCost, 1.20)
    }

    func testConfigInstallIsIdempotentAndPreservesExistingHooks() throws {
        try withDirectory { root in
            let bridge = root.appendingPathComponent("OrbitCue's Island/orbitcue-bridge")
            for integration in Integration.allCases {
                let file = root.appendingPathComponent(integration.rawValue + ".json")
                let original = Data(#"{"hooks":{"unrelated":[{"command":"keep me"}]},"other":true}"#.utf8)
                try original.write(to: file)
                try integration.configure(enabled: true, at: file, bridge: bridge)
                let configured = try Data(contentsOf: file)
                check(integration.isInstalled(at: file))
                try integration.configure(enabled: true, at: file, bridge: bridge)
                checkEqual(try Data(contentsOf: file), configured)
                checkEqual(try Data(contentsOf: file.appendingPathExtension("orbitcue-backup")), original)
                try integration.configure(enabled: false, at: file, bridge: bridge)
                checkFalse(integration.isInstalled(at: file))
                let object = try unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
                checkEqual(object["other"] as? Bool, true)
                let hooks = try unwrap(object["hooks"] as? [String: [[String: String]]])
                checkEqual(hooks["unrelated"]?.first?["command"], "keep me")
            }
        }
    }

    func testClaudeUsageWrapsAndRestoresExistingStatusLine() throws {
        try withDirectory { root in
            let file = root.appendingPathComponent("settings.json")
            let command = "test -n \"$PWD\" && echo 'hello'"
            let original = ["statusLine": ["type": "command", "command": command, "padding": 2] as [String: Any]]
            try JSONSerialization.data(withJSONObject: original).write(to: file)
            try Integration.enableClaudeUsage(at: file, bridge: root.appendingPathComponent("orbitcue-bridge"))
            try Integration.disableClaudeUsage(at: file)
            let object = try unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            let status = try unwrap(object["statusLine"] as? [String: Any])
            checkEqual(status["command"] as? String, command)
            checkEqual(status["padding"] as? Int, 2)
        }
    }

    func testPrivateSpoolRoutesActionsAndConsumesEvents() throws {
        try withDirectory { root in
            let store = LocalStore(root: root.appendingPathComponent("data"))
            let event = Event(key: .init(.codex, "a"), kind: .running)
            try store.publish(event)
            checkEqual(store.receive(), [event])
            check(store.receive().isEmpty)
            let first = UUID().uuidString
            let second = UUID().uuidString
            try store.setHeartbeat(connection: first)
            check(store.isChannelLive(first))
            checkFalse(store.isChannelLive(second))
            try store.setHeartbeat(ChannelPresence(id: second, session: "two", host: .terminal, directory: "/repos/two"))
            let presence = try unwrap(store.channelPresences().first)
            var resumed = Activity()
            resumed.attach(presence)
            checkEqual(resumed.sessions[.init(.claude, "two")]?.channel, second)
            check(store.isChannelLive(second))
            try store.send(.init(session: "one", connection: first, request: "r1", kind: .allow))
            try store.send(.init(session: "two", connection: second, request: "r2", kind: .deny))
            checkEqual(store.receiveActions(connection: first).map(\.session), ["one"])
            checkEqual(store.receiveActions(connection: second).map(\.session), ["two"])
            check(store.receiveActions(connection: first).isEmpty)
            store.removeHeartbeat(connection: first)
            checkFalse(store.isChannelLive(first))
        }
    }

    func testHoverDwellAndPinnedInteraction() {
        let island = CGRect(x: 540, y: 927, width: 290, height: 33)
        let status = CGRect(x: 1180, y: 927, width: 32, height: 33)
        for point in [CGPoint(x: 678, y: 960), CGPoint(x: 820, y: 930), CGPoint(x: 1199, y: 960)] {
            check(HoverActivation.isOverTrigger(point, island: island, statusItem: status))
        }
        checkFalse(HoverActivation.isOverTrigger(CGPoint(x: 840, y: 960), island: island, statusItem: status))
        checkFalse(HoverActivation.isOverTrigger(.zero, island: .zero, statusItem: .zero))
        var hover = HoverActivation()
        checkNil(hover.update(pointerInTrigger: true, pointerInPanel: false, time: -0.1))
        checkNil(hover.update(pointerInTrigger: false, pointerInPanel: false, time: -0.05))
        checkNil(hover.update(pointerInTrigger: true, pointerInPanel: false, time: 0))
        checkNil(hover.update(pointerInTrigger: true, pointerInPanel: false, time: 0.04))
        checkEqual(hover.update(pointerInTrigger: true, pointerInPanel: false, time: 0.08), .open)
        checkNil(hover.update(pointerInTrigger: false, pointerInPanel: true, time: 0.4))
        checkNil(hover.update(pointerInTrigger: false, pointerInPanel: false, time: 0.6))
        checkEqual(hover.update(pointerInTrigger: false, pointerInPanel: false, time: 0.94), .close)
        hover.pin()
        checkNil(hover.update(pointerInTrigger: false, pointerInPanel: false, time: 1.5))
        hover.dismiss(pointerInTrigger: true)
        checkNil(hover.update(pointerInTrigger: true, pointerInPanel: false, time: 2))
        checkNil(hover.update(pointerInTrigger: true, pointerInPanel: false, time: 3))
        checkNil(hover.update(pointerInTrigger: false, pointerInPanel: false, time: 3.1))
        checkNil(hover.update(pointerInTrigger: true, pointerInPanel: false, time: 3.2))
        checkEqual(hover.update(pointerInTrigger: true, pointerInPanel: false, time: 3.4), .open)
    }

    func testRecentSessionsKeepReportedHostAndDropPrivateReplyText() throws {
        let key = SessionKey(.codex, "test")
        var activity = Activity()
        activity.apply(Event(key: key, kind: .running, host: .terminal))
        activity.apply(Event(key: key, kind: .start, host: .vscode, title: "Test"), reportedHost: false)
        activity.apply(Event(key: key, kind: .reply, detail: "private reply"))
        let session = try unwrap(activity.sessions[key])
        checkEqual(session.host, .terminal)
        checkEqual(session.reply, "private reply")
        let records = try JSONEncoder().encode([SessionRecord(session)])
        checkFalse(String(decoding: records, as: UTF8.self).contains("private reply"))
        var restored = Activity()
        restored.restore(try JSONDecoder().decode([SessionRecord].self, from: records), liveChannel: { _ in false })
        checkEqual(restored.sessions[key]?.phase, .idle)
        checkEqual(restored.sessions[key]?.host, .terminal)
        checkNil(restored.sessions[key]?.reply)
    }

    func withDirectory(_ run: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try run(root)
    }
}

func check(_ condition: Bool, file: StaticString = #filePath, line: UInt = #line) {
    if !condition {
        FileHandle.standardError.write(Data("Check failed at \(file):\(line)\n".utf8))
        exit(1)
    }
}

func checkEqual<T: Equatable>(_ left: T, _ right: T, file: StaticString = #filePath, line: UInt = #line) {
    check(left == right, file: file, line: line)
}

func checkFalse(_ condition: Bool, file: StaticString = #filePath, line: UInt = #line) {
    check(!condition, file: file, line: line)
}

func checkNil<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) {
    check(value == nil, file: file, line: line)
}

func unwrap<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T {
    guard let value else {
        check(false, file: file, line: line)
        throw CocoaError(.coderValueNotFound)
    }
    return value
}

@main
struct RunChecks {
    static func main() async throws {
        if CommandLine.arguments.dropFirst().elementsEqual(["--git-status-fixture"]) {
            let snapshot = try GitWorkspace(folder: FileManager.default.currentDirectoryPath).scan()
            for file in snapshot.files { print(file.path) }
            return
        }
        if CommandLine.arguments.dropFirst().elementsEqual(["app-server", "proxy", "fixture"]) {
            try OrbitCueCoreTests.fixtureProxy()
            return
        }
        // Project scans honor global ignores. Keep the developer's own rules,
        // such as an ignored .env, from changing fixture results.
        setenv("GIT_CONFIG_GLOBAL", "/dev/null", 1)
        setenv("XDG_CONFIG_HOME", "/var/empty", 1)
        let checks = OrbitCueCoreTests()
        let core: [() async throws -> Void] = [
            checks.testConcurrentSessionsStayIndependentAndClearRequests,
            checks.testDisconnectAndExpiryRemoveActionability,
            checks.testNamedProviderPayloadsAndHostDetection,
            checks.testUsageIsOptionalAndSourceSpecific,
            checks.testConfigInstallIsIdempotentAndPreservesExistingHooks,
            checks.testClaudeUsageWrapsAndRestoresExistingStatusLine,
            checks.testPrivateSpoolRoutesActionsAndConsumesEvents,
            checks.testHoverDwellAndPinnedInteraction,
            checks.testRecentSessionsKeepReportedHostAndDropPrivateReplyText,
            checks.testConfigurationRepairKeepsOtherCommands,
            checks.testBrokenConfigurationStaysUntouched,
            checks.testSettingsKeyOrder,
            checks.testCommentedSettings,
            checks.testSettingsWriteFailures,
            checks.testSettingsBackups,
            checks.testCachedLimitsAndPartialUpdates,
            checks.testReplacingChannelInvalidatesApprovals,
            checks.testLateEventsAfterDisconnect,
            checks.testExcludedProjectsAndExpiry,
            checks.testSummaryDatesAndRates,
            checks.testChannelOwnershipAndOrdering,
            checks.testUpgradeAndPrivacy,
            checks.testUpgradeHooks,
            checks.testAccountFields,
            checks.testDesktopQuestions,
            checks.testUsageIndexFixtures,
            checks.testCodexConnection,
            checks.testDeveloperData,
            checks.testDiagnostics,
            checks.testPace,
            checks.testRealGitAndCommands,
            checks.testTurnActivityAndConflicts,
            checks.testTestEvidence,
            checks.testDeploymentReads,
            checks.testVersionRules,
            checks.testUpdateMetadata,
            checks.testCachedQuotaBounds,
            checks.testClaudeQuotaOrdering,
            checks.testCodexQuotaShapes,
            checks.testGitGlobalExcludes,
            checks.testGitFiltersAreInert,
            checks.testGitLFS,
            checks.testGitMixedAssets,
            checks.testCommandApprovalFields,
            checks.testClaudeCommandPreview
        ]
        var passed = 0
        for run in core {
            try await run()
            passed += 1
        }
        print("\(passed) OrbitCue checks passed")
        if CommandLine.arguments.contains("--public-project") {
            try await checks.testPublicProjectReads()
        }
        if CommandLine.arguments.contains("--local-server") {
            try await checks.testLocalListener()
            print("Localhost listener, stale owner, exclusion and stop checks passed")
        }
    }
}
