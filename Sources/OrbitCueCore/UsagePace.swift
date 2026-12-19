import Foundation

/// A projection of plan percentages reported by the provider. Token counts
/// and subscription costs do not predict plan limits.
public struct UsagePace: Equatable, Codable {
    public struct Projection: Equatable {
        public let perHour: Double
        public let span: TimeInterval
        public let depletion: Date?
        public let leftAtReset: Double
    }

    private struct Sample: Equatable, Codable {
        let date: Date
        let used: Double
    }
    private struct Window: Equatable, Codable {
        let reset: Date
        var samples: [Sample]
    }

    private var windows: [String: Window] = [:]
    public init() {}

    private func key(_ provider: Provider, _ limit: Limit) -> String {
        provider.rawValue + "/" + limit.label
    }

    public mutating func remove(_ provider: Provider) {
        windows = windows.filter { !$0.key.hasPrefix(provider.rawValue + "/") }
    }

    public mutating func record(_ usage: Usage, for provider: Provider, now: Date = Date()) {
        windows = windows.filter { $0.value.reset > now }
        for limit in usage.limits {
            let date = limit.sampledAt ?? usage.date
            guard date <= now.addingTimeInterval(60), now.timeIntervalSince(date) < 7 * 86400,
                  let reset = limit.reset, reset > now, reset > date, reset.timeIntervalSince(now) <= 31 * 86400,
                  (0...100).contains(limit.used) else { continue }
            let slot = key(provider, limit)
            let weekly = limit.label == "Weekly window"
            var window = windows[slot] ?? Window(reset: reset, samples: [])
            if let last = window.samples.last {
                guard date > last.date else { continue }
                if abs(reset.timeIntervalSince(window.reset)) > 60 || limit.used < last.used {
                    window = Window(reset: reset, samples: [])
                } else if date.timeIntervalSince(last.date) < (weekly ? 600 : 60), limit.used == last.used {
                    continue
                }
            }
            window.samples.append(Sample(date: date, used: limit.used))
            let horizon: TimeInterval = weekly ? 36 * 3600 : 90 * 60
            window.samples = Array(window.samples.filter { date.timeIntervalSince($0.date) <= horizon }.suffix(260))
            windows[slot] = window
        }
    }

    public func projection(for provider: Provider, limit: Limit, now: Date = Date()) -> Projection? {
        let weekly = limit.label == "Weekly window"
        guard let window = windows[key(provider, limit)], let reset = limit.reset, reset > now,
              abs(reset.timeIntervalSince(window.reset)) <= 60, limit.used < 100,
              let first = window.samples.first, let last = window.samples.last, last.used == limit.used,
              last.date <= now.addingTimeInterval(60), now.timeIntervalSince(last.date) < (weekly ? 10800 : 900),
              last.used > first.used else { return nil }
        let span = last.date.timeIntervalSince(first.date)
        guard span >= (weekly ? 1800 : 300) else { return nil }
        let perHour = 3600 * (last.used - first.used) / span
        let predicted = last.date.addingTimeInterval(3600 * limit.remaining / perHour)
        guard perHour.isFinite, predicted > now else { return nil }
        return Projection(perHour: perHour, span: span, depletion: predicted < reset ? predicted : nil,
                          leftAtReset: max(0, limit.remaining - reset.timeIntervalSince(last.date) * perHour / 3600))
    }
}
