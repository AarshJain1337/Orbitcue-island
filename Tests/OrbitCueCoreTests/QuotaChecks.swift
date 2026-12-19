import Foundation
import OrbitCueCore

extension OrbitCueCoreTests {
    func testCodexQuotaShapes() throws {
        let epoch = 1_755_000_000
        let instant = Date(timeIntervalSince1970: Double(epoch))
        for plan in ["plus", "pro", "business"] {
            let codex: [String: Any] = [
                "planType": plan, "primary": ["usedPercent": 1, "resetsAt": epoch],
                "secondary": ["usedPercent": 125, "windowDurationMins": 10080, "resetsAt": epoch * 1000]
            ]
            let other: [String: Any] = ["limitId": "extra", "primary": ["usedPercent": 99]]
            let response: [String: Any] = ["rateLimits": other, "rateLimitsByLimitId": ["codex": codex, "extra": other]]
            let limits = Adapters.codexLimits(response)
            let quotas = CodexQuotas(response, at: instant)
            checkEqual(quotas.account?.plan, plan)
            checkEqual(quotas.additional.map(\.id), ["extra"])
            checkEqual(quotas.additional.first?.usage.date, instant)
            checkEqual(limits.map(\.remaining), [99, 0])
            checkEqual(limits.map(\.label), ["Primary window", "Weekly window"])
            checkEqual(limits.map(\.reset), [instant, instant])
            check(Adapters.codexLimits(["rateLimits": other]).isEmpty)
        }
        let misleading = ["limitId": "extra", "primary": ["usedPercent": 100]] as [String: Any]
        check(Adapters.codexLimits(["rateLimitsByLimitId": ["codex": misleading]]).isEmpty)
        let rollover = "2026-01-02T03:04:05"
        let legacy = Adapters.codexLimits(["rate_limits": [
            "primary": ["used_percent": 0.25, "window_duration_mins": 300, "resets_at": rollover + "Z"],
            "secondary": ["used_fraction": 0.25, "resets_at": rollover + ".000Z"]]])
        checkEqual(legacy.map(\.remaining), [99.75, 75])
        checkEqual(legacy.map(\.label), ["5-hour window", "Secondary window"])
        checkEqual(legacy.map(\.reset), Array(repeating: ISO8601DateFormatter().date(from: rollover + "Z"), count: 2))
        let ratio = Adapters.codexLimits(["primary": ["usedPercent": 0.5], "secondary": ["usedFraction": 1]])
        checkEqual(ratio.map(\.remaining), [50, 0])
        let malformed = Adapters.codexLimits(["primary": ["usedPercent": false], "secondary": ["usedPercent": Double.nan]])
        check(malformed.isEmpty)
        let partial = Adapters.codexLimits(["primary": NSNull(), "secondary": ["usedPercent": 0, "windowDurationMins": NSNull()]])
        checkEqual(partial.map(\.label), ["Secondary window"])
        checkEqual(partial.first?.remaining, 100)
    }

    func testClaudeQuotaOrdering() throws {
        let now = Date(timeIntervalSince1970: 1_755_000_000)
        func reading(_ session: String, _ stamp: Date, five: Double?, week: Double?) throws -> Event {
            var limits: [String: Any] = [:]
            if let five { limits["five_hour"] = ["used_percentage": five, "resets_at": now.addingTimeInterval(-15 * 3600).timeIntervalSince1970] }
            if let week { limits["seven_day"] = ["used_percentage": week, "resets_at": now.addingTimeInterval(3600).timeIntervalSince1970] }
            return try unwrap(Adapters.claudeStatus(["session_id": session, "timestamp": stamp.timeIntervalSince1970, "rate_limits": limits]))
        }
        let last = now.addingTimeInterval(-19 * 3600)
        var activity = Activity()
        activity.apply(try reading("parent", last, five: 93, week: 40))
        activity.apply(try reading("child", last.addingTimeInterval(-60), five: 19, week: 18))
        let initial = try unwrap(activity.usage[.claude])
        checkEqual(initial.limits.map(\.used), [93, 40])
        checkEqual(initial.date, last)
        let reset = initial.observation(for: initial.limits[0], now: now)
        check(reset.hasReset && reset.isStale)
        checkNil(reset.remaining)
        let staleWeek = initial.observation(for: initial.limits[1], now: now)
        checkEqual(staleWeek.age, "19h ago")
        check(staleWeek.isStale && !staleWeek.hasReset)
        checkEqual(staleWeek.remaining, 60)
        activity.apply(try reading("child", now, five: nil, week: 44))
        activity.apply(try reading("parent", last, five: 93, week: 40))
        let updated = try unwrap(activity.usage[.claude])
        checkEqual(updated.limits.map(\.used), [93, 44])
        checkEqual(updated.date, now)
        checkEqual(updated.observation(for: updated.limits[0], now: now), reset)
        checkFalse(updated.observation(for: updated.limits[1], now: now).isStale)
        checkEqual(updated.observation(for: updated.limits[1], now: now).age, "now")
        try withDirectory { root in
            let store = LocalStore(root: root.appendingPathComponent("private"))
            try store.saveUsage([.claude: updated])
            checkEqual(store.loadUsage(now: now)[.claude], updated)
            checkEqual(store.loadUsage(now: last.addingTimeInterval(7 * 86400))[.claude]?.limits.map(\.used), [44])
        }
        check(activity.sessions.isEmpty)
    }

    func testCachedQuotaBounds() throws {
        // Decoding an older cache must preserve the same invariant as a new limit.
        let bytes = Data(#"[{"label":"A","used":145},{"label":"B","used":-2}]"#.utf8)
        let limits = try JSONDecoder().decode([Limit].self, from: bytes)
        checkEqual(limits.map(\.used), [100, 0])
        checkEqual(limits.map(\.remaining), [0, 100])
        let start = Date(timeIntervalSince1970: 1_755_000_000)
        let limit = Limit(label: "Session", used: 22.5, reset: start.addingTimeInterval(1800))
        let usage = Usage(limits: [limit], date: start)
        checkEqual(usage.observation(for: limit, now: start).remaining, 77.5)
        checkFalse(usage.observation(for: limit, now: start.addingTimeInterval(899)).isStale)
        check(usage.observation(for: limit, now: start.addingTimeInterval(900)).isStale)
        checkNil(usage.observation(for: limit, now: start.addingTimeInterval(1800)).remaining)
        let status = Adapters.claudeStatus(["session_id": "test", "rate_limits": [
            "five_hour": ["used_percentage": 0.5], "seven_day": ["used_percentage": 151]]], receivedAt: start)
        checkEqual(status?.usage?.limits.map(\.remaining), [99.5, 0])
        checkEqual(status?.usage?.date, start)
        checkNil(Adapters.claudeStatus(["session_id": "test", "timestamp": start.timeIntervalSince1970 + 500],
                                       receivedAt: start))
    }
}
