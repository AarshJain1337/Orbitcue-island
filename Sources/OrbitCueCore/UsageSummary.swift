import Foundation

/// Input includes cache hits and writes. Output includes reasoning tokens.
public struct TokenCounts: Equatable {
    public let input: Int
    public let cached: Int
    public let written: Int
    public let longWrites: Int
    public let output: Int

    public var total: Int { input + output }

    public init(input: Int, cached: Int = 0, written: Int = 0, longWrites: Int = 0, output: Int) {
        self.input = max(0, min(input, 1_000_000_000_000))
        self.output = max(0, min(output, 1_000_000_000_000))
        self.cached = max(0, min(cached, self.input))
        self.written = max(0, min(written, self.input - self.cached))
        self.longWrites = max(0, min(longWrites, self.written))
    }

    func increase(since previous: Self) -> Self {
        Self(input: input - previous.input, cached: cached - previous.cached,
             written: written - previous.written, longWrites: longWrites - previous.longWrites,
             output: output - previous.output)
    }

    // Standard USD per million tokens, December 2026. Applied to one request
    // (the delta of cumulative Codex counters), never the full thread total.
    // Unknown models still contribute to every token-based metric.
    public func estimate(model: String) -> Double? {
        let rates: (input: Double, output: Double, cache: Double)
        let key = model.lowercased()
        switch key {
        case "gpt-6.3-astra", "gpt-6.2-astra": rates = (8, 40, 0.40)
        case "gpt-6-astra": rates = (10, 50, 1)
        case "gpt-6.2-sol", "gpt-6.1-sol": rates = (2, 10, 0.10)
        case "gpt-6-sol": rates = (2, 10, 0.20)
        case "gpt-6.1-terra": rates = (1, 5, 0.05)
        case "gpt-6-luna": rates = (0.10, 0.50, 0.01)
        case "gpt-5.6-sol", "gpt-5.5": rates = (5, 30, 0.5)
        case "gpt-5.6-terra": rates = (2, 12, 0.2)
        case "gpt-5.6-luna": rates = (0.2, 1.2, 0.02)
        case "gpt-5.4": rates = (2.5, 15, 0.25)
        case "claude-opus-5-6", "claude-opus-5-5": rates = (4, 20, 0.2)
        case "claude-sonnet-5-6", "claude-sonnet-5-5": rates = (2, 10, 0.1)
        case "claude-haiku-5-5":
            rates = input > 100_000 ? (0.5, 2.5, 0.05) : (0.1, 0.5, 0.01)
        case "claude-opus-5", "claude-opus-4-8", "claude-opus-4-7",
             "claude-opus-4-6", "claude-opus-4-5": rates = (5, 25, 0.5)
        case "claude-fable-5-2", "claude-mythos-5-2": rates = (8, 40, 0.2)
        case "claude-fable-5-1", "claude-mythos-5-1": rates = (10, 50, 0.25)
        case "claude-fable-5", "claude-mythos-5": rates = (10, 50, 1)
        case "claude-sonnet-4-6", "claude-sonnet-4-5": rates = (3, 15, 0.3)
        case "claude-haiku-4-5": rates = (1, 5, 0.1)
        default: return nil
        }
        let regular = Double(input - cached - written)
        let short = Double(written - longWrites) * 1.25
        let long = Double(longWrites) * (key.hasPrefix("gpt-") ? 2.5 : 2)
        let cost = (regular + short + long) * rates.input + Double(cached) * rates.cache
        if input > 272_000, ["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-sol",
                             "gpt-6.1-terra", "gpt-6-luna", "gpt-5.5", "gpt-5.4"].contains(key) {
            return (2 * cost + 1.5 * Double(output) * rates.output) / 1_000_000
        }
        return (cost + Double(output) * rates.output) / 1_000_000
    }
}

public struct UsageTotals: Equatable {
    public private(set) var tokens = 0
    public private(set) var input = 0
    public private(set) var cached = 0
    public private(set) var value: Double = 0
    public private(set) var unpriced = 0
    public var output: Int { tokens - input }
    public var hasPrice: Bool { tokens > unpriced }

    public init() {}

    public mutating func add(_ counts: TokenCounts, model: String) {
        tokens += counts.total
        input += counts.input
        cached += counts.cached
        if let estimate = counts.estimate(model: model) { value += estimate }
        else { unpriced += counts.total }
    }

    public static func += (lhs: inout Self, rhs: Self) {
        lhs.tokens += rhs.tokens
        lhs.input += rhs.input
        lhs.cached += rhs.cached
        lhs.value += rhs.value
        lhs.unpriced += rhs.unpriced
    }
}

public struct UsageGroup: Hashable {
    public var day: Date
    public var provider: Provider
    public var model: String
    public var project: String

    public init(day: Date, provider: Provider, model: String, project: String) {
        self.day = day
        self.provider = provider
        self.model = model
        self.project = project
    }
}

public struct SessionUsage: Equatable {
    public let name: String?
    public let model: String?
    public let totals: UsageTotals

    public init(name: String?, model: String?, totals: UsageTotals) {
        self.name = name
        self.model = model
        self.totals = totals
    }
}

public struct UsageHistory: Equatable {
    public var groups: [UsageGroup: UsageTotals] = [:]
    public var sessions: [SessionKey: SessionUsage] = [:]
    public var indexedCodexThreads = false
    public var lastSeen: [Provider: Date] = [:]
    public var lastCodexUsage: Usage?
    public var skippedFiles = 0
    public init() {}

    public mutating func add(_ counts: TokenCounts, date: Date, provider: Provider, model: String,
                             project: String, calendar: Calendar = .current) {
        guard counts.total > 0 else { return }
        let group = UsageGroup(day: calendar.startOfDay(for: date), provider: provider, model: model, project: project)
        groups[group, default: UsageTotals()].add(counts, model: model)
        lastSeen[provider] = max(lastSeen[provider] ?? .distantPast, date)
    }
}

public struct UsageDay: Identifiable, Equatable {
    public var id: Date
    public var providers: [Provider: UsageTotals] = [:]
    public var total = UsageTotals()
}

public struct UsageSummary: Equatable {
    public let days: [UsageDay]
    public let weeks: [UsageDay]
    public private(set) var total = UsageTotals()
    public private(set) var models: [String: UsageTotals] = [:]
    public private(set) var projects: [String: UsageTotals] = [:]
    public private(set) var providers: [Provider: UsageTotals] = [:]
    public private(set) var activeDays = 0
    public private(set) var streak = 0
    public var busiest: UsageDay? { weeks.filter { $0.total.tokens > 0 }.max { $0.total.tokens < $1.total.tokens } }

    public init(history: UsageHistory, period: Int, now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let period = min(91, max(1, period))
        let dates = (0..<91).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        let threshold = dates.suffix(period).first ?? today
        var byDate: [Date: UsageDay] = [:]
        for (group, amount) in history.groups where group.day <= today {
            byDate[group.day, default: UsageDay(id: group.day)].providers[group.provider, default: UsageTotals()] += amount
            byDate[group.day, default: UsageDay(id: group.day)].total += amount
            guard group.day >= threshold else { continue }
            total += amount
            models[group.model, default: UsageTotals()] += amount
            projects[group.project, default: UsageTotals()] += amount
            providers[group.provider, default: UsageTotals()] += amount
        }
        weeks = dates.map { byDate[$0] ?? UsageDay(id: $0) }
        days = Array(weeks.suffix(period))
        activeDays = weeks.filter { $0.total.tokens > 0 }.count
        for day in weeks.reversed() {
            if day.id == today && day.total.tokens == 0 { continue }
            guard day.total.tokens > 0 else { break }
            streak += 1
        }
    }
}
