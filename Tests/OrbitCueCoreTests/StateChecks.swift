import Foundation
import OrbitCueCore

extension OrbitCueCoreTests {
    func testLateEventsAfterDisconnect() {
        let key = SessionKey(.claude, "still-open")
        let status = Event(key: key, kind: .usage, usage: Usage(tokens: 100))
        let request = Event(key: key, kind: .request, request: PendingRequest(id: "pending", kind: .approval,
                                                                            route: .claudeChannel, title: "Run", detail: "pwd"))
        let all = ConnectedTools([.claude, .codex], claudeUsage: true)
        let limitsOff = ConnectedTools([.claude, .codex], claudeUsage: false)
        let disconnected = ConnectedTools([.codex], claudeUsage: true)
        check(all.accepts(status))
        check(all.accepts(request))
        checkFalse(limitsOff.accepts(status))
        check(limitsOff.accepts(request))
        checkFalse(disconnected.accepts(status))
        checkFalse(disconnected.accepts(request))
        checkFalse(disconnected.accepts(Event(key: key, kind: .channelConnected, connection: "stale")))
        check(disconnected.accepts(Event(key: .init(.codex, "active"), kind: .running)))
        check(disconnected.accepts(Event(key: .init(.custom, "manual"), kind: .running)))
    }

    func testConfigurationRepairKeepsOtherCommands() throws {
        try withDirectory { root in
            let old = root.appendingPathComponent("Old Location/orbitcue-bridge")
            let new = root.appendingPathComponent("Today's build/orbitcue-bridge")
            for integration in Integration.allCases {
                let file = root.appendingPathComponent(integration.rawValue + ".json")
                try integration.configure(enabled: true, at: file, bridge: old)
                check(integration.isInstalled(at: file, bridge: old))
                checkFalse(integration.isInstalled(at: file, bridge: new))
                try integration.configure(enabled: true, at: file, bridge: new)
                check(integration.isInstalled(at: file, bridge: new))
                checkFalse(try String(contentsOf: file).contains("Old Location"))
            }
            let settings = root.appendingPathComponent("mixed.json")
            let original = #"{"hooks":{"Stop":[{"matcher":"Bash","hooks":[{"type":"command","command":"ORBITCUE_HOOK=1 old hook"},{"type":"command","command":"keep this"}]}]},"statusLine":{"type":"command","command":"printf 'user status'","padding":2}}"#
            try Data(original.utf8).write(to: settings)
            try Integration.claude.configure(enabled: true, at: settings, bridge: old)
            try Integration.enableClaudeUsage(at: settings, bridge: old)
            try Integration.enableClaudeUsage(at: settings, bridge: new)
            check(Integration.claudeUsageIsInstalled(at: settings, bridge: new))
            checkFalse(Integration.claudeUsageIsInstalled(at: settings, bridge: old))
            try Integration.disableClaudeUsage(at: settings)
            try Integration.claude.configure(enabled: false, at: settings, bridge: new)
            let object = try unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any])
            let hooks = try unwrap(object["hooks"] as? [String: [[String: Any]]])
            let stop = try unwrap(hooks["Stop"]?.first)
            checkEqual(stop["matcher"] as? String, "Bash")
            checkEqual((stop["hooks"] as? [[String: String]])?.map { $0["command"] }, ["keep this"])
            checkEqual((object["statusLine"] as? [String: Any])?["command"] as? String, "printf 'user status'")
            checkEqual(try Data(contentsOf: settings.appendingPathExtension("orbitcue-backup")), Data(original.utf8))
        }
    }

    func testBrokenConfigurationStaysUntouched() throws {
        try withDirectory { root in
            let file = root.appendingPathComponent("config.json")
            for text in ["{", #"{"hooks":[]}"#, #"{"hooks":{"Stop":"not an array"}}"#] {
                let raw = Data(text.utf8)
                try raw.write(to: file)
                do {
                    try Integration.codex.configure(enabled: true, at: file, bridge: root)
                    check(false)
                } catch {
                    checkEqual(try Data(contentsOf: file), raw)
                }
            }
        }
    }

    func testCachedLimitsAndPartialUpdates() throws {
        let now = Date()
        let key = SessionKey(.claude, "claude")
        let limit = Limit(label: "Weekly window", used: 92, reset: now.addingTimeInterval(3600))
        let initial = Usage(limits: [limit], date: now.addingTimeInterval(-1200))
        var activity = Activity()
        activity.apply(Event(key: key, kind: .usage, usage: initial))
        activity.apply(Event(key: key, kind: .usage, usage: Usage(tokens: 100, estimatedCost: 1.5, date: now)))
        let updated = try unwrap(activity.usage[.claude])
        checkEqual(updated.tokens, 100)
        checkEqual(updated.limits, [limit])
        checkEqual(updated.date, initial.date)
        check(activity.sessions.isEmpty)
        try withDirectory { root in
            let store = LocalStore(root: root.appendingPathComponent("private"))
            try store.saveUsage([.claude: updated, .codex: Usage(date: now.addingTimeInterval(-604801)),
                                 .custom: Usage(date: now.addingTimeInterval(120))])
            checkEqual(store.loadUsage(now: now), [.claude: updated])
            check(store.loadUsage(now: now.addingTimeInterval(700000)).isEmpty)
            try Data("bad data".utf8).write(to: store.root.appendingPathComponent("usage.json"))
            check(store.loadUsage().isEmpty)
        }
        let limits = Adapters.codexLimits(["primary": ["used_percent": 62, "window_minutes": 300, "resets_at": 1900000000],
                                         "secondary": ["used_percent": 450, "window_minutes": 10080]])
        checkEqual(limits.map(\.label), ["5-hour window", "Weekly window"])
        checkEqual(limits.map(\.used), [62, 100])
        checkEqual(limits.first?.reset, Date(timeIntervalSince1970: 1900000000))
    }

    func testReplacingChannelInvalidatesApprovals() throws {
        var activity = Activity()
        let key = SessionKey(.claude, "shared-session")
        let request = PendingRequest(id: "one", kind: .approval, route: .claudeChannel, title: "Run", detail: "pwd")
        let now = Date()
        activity.apply(Event(key: key, kind: .request, date: now, request: request, connection: "old"))
        activity.attach(ChannelPresence(id: "new", session: key.id, host: .terminal, directory: "/repos/test"))
        checkEqual(activity.sessions[key]?.requests, [])
        checkEqual(activity.sessions[key]?.channel, "new")
        activity.apply(Event(key: key, kind: .channelDisconnected, date: now.addingTimeInterval(1), connection: "old"))
        checkEqual(activity.sessions[key]?.channel, "new")
        activity.apply(Event(key: key, kind: .finished, date: now.addingTimeInterval(2)))
        activity.apply(Event(key: key, kind: .resolved, date: now.addingTimeInterval(3), requestID: request.id))
        checkEqual(activity.sessions[key]?.phase, .finished)
        checkEqual(activity.sessions[key]?.updated, now.addingTimeInterval(2))
    }

    func testExcludedProjectsAndExpiry() throws {
        try withDirectory { root in
            let store = LocalStore(root: root.appendingPathComponent("store"))
            try store.prepare()
            try "# My exclusions\n Secret Repo \n/private/example\n".write(to: store.exclusionFile, atomically: true, encoding: .utf8)
            let filter = store.projectFilter()
            check(filter.excludes("/repos/secret repo/App"))
            checkFalse(filter.excludes("/repos/allowed"))
            checkFalse(filter.excludes(nil))
            let id = SessionKey(.custom, "fixture")
            try store.publish(Event(key: id, kind: .running, directory: "/private/example/work"))
            try store.publish(Event(key: id, kind: .waiting, date: Date().addingTimeInterval(-86401)))
            try store.publish(Event(key: id, kind: .waiting, date: Date().addingTimeInterval(120)))
            let visible = Event(key: id, kind: .running, directory: "/repos/open")
            try store.publish(visible)
            checkEqual(store.receive(), [visible])
            var activity = Activity()
            activity.apply(visible)
            activity.expire(now: Date().addingTimeInterval(86401))
            check(activity.sessions.isEmpty)
        }
    }
}
