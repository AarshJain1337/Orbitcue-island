import Foundation

/// The app-server can send a full map, a legacy snapshot or a single update.
/// The plan identifies a subscription, not which meter represents the account.
package struct CodexQuotas {
    package struct Meter: Identifiable, Equatable {
        package let id: String
        package let name: String
        package let usage: Usage
    }

    package let account: Usage?
    package let additional: [Meter]

    package init(_ value: [String: Any], at date: Date = Date()) {
        typealias Object = [String: Any]
        var meters: [String: Meter] = [:]
        func read(_ raw: Object, key: String? = nil) {
            let rawID = raw["limitId"] ?? raw["limit_id"]
            guard rawID == nil || rawID is NSNull || rawID is String else { return }
            let id = (rawID as? String) ?? key ?? "codex"
            guard !id.isEmpty, id.utf8.count <= 256, key == nil || key == id else { return }
            let limits = ["primary", "secondary"].compactMap { part -> Limit? in
                guard let window = raw[part] as? Object else { return nil }
                return Self.window(window, primary: part == "primary")
            }
            guard !limits.isEmpty else { return }
            let plan = Adapters.string(raw, ["planType", "plan_type"]) ?? meters[id]?.usage.plan
            let name = Adapters.string(raw, ["limitName", "limit_name"]) ?? id
            meters[id] = Meter(id: id, name: name, usage: Usage(limits: limits, date: date, plan: plan))
        }

        // Read the compatibility view first. A valid keyed snapshot takes precedence.
        read((value["rateLimits"] ?? value["rate_limits"]) as? Object ?? value)
        if let map = (value["rateLimitsByLimitId"] ?? value["rate_limits_by_limit_id"]) as? Object {
            for case let (key, item as Object) in map { read(item, key: key) }
        }
        account = meters.removeValue(forKey: "codex")?.usage
        additional = meters.values.sorted { $0.id < $1.id }
    }

    private static func window(_ window: [String: Any], primary: Bool) -> Limit? {
        let used: Double
        if let percent = Adapters.number(window["usedPercent"]) {
            // The app-server specifies an integer percentage (1 means 1%).
            // Some compatibility clients send a non-integer ratio instead.
            used = percent > 0 && percent < 1 ? percent * 100 : percent
        } else if let percent = Adapters.number(window["used_percent"]) {
            // Rollouts support true fractional percentages, including below 1%.
            used = percent
        } else if let fraction = Adapters.number(window["usedFraction"] ?? window["used_fraction"]) {
            used = min(1, max(0, fraction)) * 100
        } else { return nil }

        let duration = Adapters.number(window["windowDurationMins"] ?? window["window_minutes"] ?? window["window_duration_mins"])
        let label: String
        switch duration.flatMap(Int.init(exactly:)) {
        case 300: label = "5-hour window"
        case 10080: label = "Weekly window"
        case let minutes? where minutes > 0:
            label = minutes.isMultiple(of: 60) ? "\(minutes / 60)-hour window" : "\(minutes)-minute window"
        default: label = primary ? "Primary window" : "Secondary window"
        }
        return Limit(label: label, used: used, reset: Adapters.date(window["resetsAt"] ?? window["resets_at"]))
    }
}
