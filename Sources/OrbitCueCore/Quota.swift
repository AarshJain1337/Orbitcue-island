import Foundation

/// A passed reset invalidates the percentage. It is not evidence that the
/// account can make another request, or that its new window is unused.
public struct QuotaObservation: Equatable {
    public static let staleAfter: TimeInterval = 15 * 60
    public let date: Date
    public let isStale: Bool
    public let remaining: Double?
    public let age: String
    public var hasReset: Bool { remaining == nil }

    init(_ limit: Limit, fallback: Date, now: Date) {
        date = limit.sampledAt ?? fallback
        let elapsed = max(0, now.timeIntervalSince(date))
        isStale = elapsed >= Self.staleAfter
        remaining = limit.reset.map { $0 <= now } == true ? nil : limit.remaining
        if elapsed < 60 { age = "now" }
        else if elapsed < 3600 { age = "\(Int(elapsed / 60))m ago" }
        else if elapsed < 86400 { age = "\(Int(elapsed / 3600))h ago" }
        else { age = "\(Int(min(elapsed / 86400, 99_999)))d ago" }
    }
}

public extension Usage {
    func observation(for limit: Limit, now: Date) -> QuotaObservation {
        QuotaObservation(limit, fallback: date, now: now)
    }

    /// Check the retention bound per window as well as per snapshot.
    func retained(at now: Date) -> Usage? {
        func recent(_ stamp: Date) -> Bool {
            stamp <= now.addingTimeInterval(60) && now.timeIntervalSince(stamp) < 7 * 86400
        }
        guard recent(date) else { return nil }
        var copy = self
        copy.limits.removeAll { !recent($0.sampledAt ?? date) }
        return copy
    }

    internal func merging(_ incoming: Usage, for provider: Provider) -> Usage {
        if limits.isEmpty {
            return incoming.limits.isEmpty && incoming.date < date ? self : incoming
        }
        if incoming.limits.isEmpty {
            // Session totals are independent of when limits were observed.
            guard incoming.date >= date else { return self }
            var copy = self
            copy.tokens = incoming.tokens ?? tokens
            copy.estimatedCost = incoming.estimatedCost ?? estimatedCost
            return copy
        }
        guard provider == .claude else { return incoming.date < date ? self : incoming }
        var result = incoming.date > date ? incoming : self
        var latest: [String: Limit] = [:]
        for sample in [self, incoming] {
            for var limit in sample.limits {
                let stamp = limit.sampledAt ?? sample.date
                if let prior = latest[limit.label], (prior.sampledAt ?? result.date) >= stamp { continue }
                if stamp != result.date { limit.sampledAt = stamp }
                latest[limit.label] = limit
            }
        }
        result.limits = latest.values.sorted { $0.label < $1.label }
        return result
    }
}
