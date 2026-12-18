import Foundation
import OrbitCueCore

extension OrbitCueCoreTests {
    func testUpgradeAndPrivacy() throws {
        try withDirectory { root in
            let old = LocalStore(root: root.appendingPathComponent("previous"))
            let new = LocalStore(root: root.appendingPathComponent("updated"))
            let suite = "orbitcue.tests." + UUID().uuidString
            let settings = try unwrap(UserDefaults(suiteName: suite))
            defer { settings.removePersistentDomain(forName: suite) }
            settings.set(90, forKey: "period")
            try old.prepare()
            try Data("do-not-index".utf8).write(to: old.exclusionFile)
            try old.saveHistory([])
            try old.saveUsage([.claude: Usage(tokens: 1234)])
            try old.setQuestionReceiver(true)
            let channel = UUID().uuidString
            try old.setHeartbeat(connection: channel)
            try old.send(ClaudeAction(session: "old", connection: channel, request: "stale", kind: .allow))
            try old.publish(Event(key: .init(.claude, "old"), kind: .waiting))
            let choices: [String: Any] = ["codexLive": true, "hoverEnabled": false, "collectHistory": false,
                                          "period": 7, "unrelated": "must stay behind"]
            try InstallationUpgrade.adopt(from: old.root, into: new, defaults: settings, preferences: choices)
            check(new.projectFilter().excludes("/projects/do-not-index"))
            checkEqual(new.loadUsage()[.claude]?.tokens, 1234)
            check(new.receive().isEmpty)
            check(new.receiveActions(connection: channel).isEmpty)
            checkFalse(new.isChannelLive(channel))
            checkFalse(new.hasQuestionReceiver())
            check(settings.bool(forKey: "codexLive"))
            checkFalse(settings.bool(forKey: "hoverEnabled"))
            checkFalse(settings.bool(forKey: "collectHistory"))
            checkEqual(settings.integer(forKey: "period"), 90)
            checkNil(settings.object(forKey: "unrelated"))
            try Data("updated-rule".utf8).write(to: new.exclusionFile)
            try new.saveUsage([:])
            try InstallationUpgrade.adopt(from: old.root, into: new, defaults: settings, preferences: choices)
            check(new.projectFilter().excludes("/projects/updated-rule"))
            check(new.loadUsage().isEmpty)
            let now = Date()
            try new.setQuestionReceiver(true, now: now)
            check(new.hasQuestionReceiver(now: now))
            checkFalse(new.hasQuestionReceiver(now: now.addingTimeInterval(7)))
            try new.setQuestionReceiver(false)
            checkFalse(new.hasQuestionReceiver())
        }
    }

    func testUpgradeHooks() throws {
        try withDirectory { root in
            let manager = FileManager.default
            let bridge = root.appendingPathComponent("OrbitCue.app/Contents/MacOS/orbitcue-bridge")
            let former = root.appendingPathComponent("old-location")
            let original = #"{"hooks":{"unrelated":[{"command":"keep me"}]}}"#
            for tool in Integration.allCases {
                let target = tool.location(home: root, environment: [:])
                let url = tool == .copilot
                    ? target.deletingLastPathComponent().appendingPathComponent(InstallationUpgrade.previousAgent + ".json")
                    : target
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(original.utf8).write(to: url)
                try tool.configure(enabled: true, at: url, bridge: former)
                if tool == .claude { try Integration.enableClaudeUsage(at: url, bridge: former) }
                let legacy = try String(contentsOf: url, encoding: .utf8)
                    .replacingOccurrences(of: "ORBITCUE_HOOK=1 ", with: InstallationUpgrade.previousHook)
                    .replacingOccurrences(of: "ORBITCUE_STATUS=1 ", with: InstallationUpgrade.previousStatus)
                    .replacingOccurrences(of: #""orbitcue""#, with: "\"" + InstallationUpgrade.previousAgent + "\"")
                if tool == .claude {
                    var doc = try unwrap(JSONSerialization.jsonObject(with: Data(legacy.utf8)) as? [String: Any])
                    var hooks = try unwrap(doc["hooks"] as? [String: Any])
                    for name in ["PreToolUse", "StopFailure", "Interrupt"] { hooks[name] = nil }
                    doc["hooks"] = hooks
                    try JSONSerialization.data(withJSONObject: doc).write(to: url)
                } else {
                    try Data(legacy.utf8).write(to: url)
                }
                check(tool.isInstalled(at: target))
                checkFalse(tool.isInstalled(at: target, bridge: bridge))
                try tool.configure(enabled: true, at: target, bridge: bridge)
                if tool == .claude {
                    try Integration.enableClaudeUsage(at: target, bridge: bridge)
                    check(Integration.claudeUsageIsInstalled(at: target, bridge: bridge))
                }
                check(tool.isInstalled(at: target, bridge: bridge))
                let cleaned = try String(contentsOf: url, encoding: .utf8)
                check(cleaned.contains("keep me"))
                checkFalse(cleaned.contains(InstallationUpgrade.previousHook))
                checkFalse(cleaned.contains("old-location"))
                try tool.configure(enabled: false, at: target, bridge: bridge)
                checkFalse(tool.isInstalled(at: target))
                checkFalse(try String(contentsOf: target, encoding: .utf8).contains("ORBITCUE_HOOK=1 "))
            }
        }
    }

    func testAccountFields() {
        func plan(_ text: String) -> String? { ClaudeAccount.plan(from: Data(text.utf8)) }
        checkEqual(plan(#"{"loggedIn":true,"subscriptionType":"pro","email":"ignored"}"#), "Pro")
        checkEqual(plan(#"{"loggedIn":true,"subscriptionType":"max","planTier":"max_5x"}"#), "Max 5×")
        checkNil(plan(#"{"loggedIn":false,"subscriptionType":"pro"}"#))
        checkNil(plan(#"{"loggedIn":true,"planTier":"private information"}"#))
        checkNil(plan("unavailable"))
        checkNil(CodexAccountActivity(["summary": ["lifetimeTokens": -1]]))
        checkEqual(CodexAccountActivity(["summary": ["peakDailyTokens": 0]])?.peakDailyTokens, 0)
    }
}
