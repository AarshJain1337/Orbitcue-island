import Foundation
import OrbitCueCore
import SQLite3

extension OrbitCueCoreTests {
    func testSummaryDatesAndRates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try unwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = try unwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 14)))
        var history = UsageHistory()
        for offset in [-91, -90, -7, -6, -3, -2, -1, 1] {
            let stamp = try unwrap(calendar.date(byAdding: .day, value: offset, to: now))
            history.add(TokenCounts(input: 80, cached: 30, output: 20), date: stamp,
                        provider: .codex, model: "missing-model", project: "App", calendar: calendar)
        }
        let week = UsageSummary(history: history, period: 7, now: now, calendar: calendar)
        checkEqual(week.total.tokens, 400)
        checkEqual(week.total.input, 320)
        checkEqual(week.total.cached, 120)
        checkEqual(week.total.unpriced, 400)
        checkFalse(week.total.hasPrice)
        checkEqual(week.projects["App"], week.models["missing-model"])
        checkEqual(week.activeDays, 6)
        checkEqual(week.days.count, 7)
        checkEqual(week.weeks.count, 91)
        checkEqual(week.streak, 3)
        checkEqual(week.busiest?.total.tokens, 100)
        checkEqual(Set(week.days.map(\.id)).count, 7)
        checkEqual(week.days.last?.id, calendar.startOfDay(for: now))
        checkEqual(UsageSummary(history: history, period: 90, now: now, calendar: calendar).total.tokens, 500)
        checkEqual(UsageSummary(history: history, period: 0, now: now, calendar: calendar).days.count, 1)
        let counts = TokenCounts(input: 1_000_000, cached: 500_000, written: 100_000, longWrites: 50_000, output: 100_000)
        let value = try unwrap(counts.estimate(model: "claude-sonnet-4-6"))
        check(abs(value - 3.3375) < 0.000001)
        // One million input tokens. Neither model has a long-context surcharge.
        for (model, expected) in [("claude-opus-5-6", 4.35), ("claude-sonnet-5-6", 2.175)] {
            check(abs((counts.estimate(model: model) ?? 0) - expected) < 1e-9)
            var totals = UsageTotals()
            totals.add(counts, model: model)
            checkEqual(totals.unpriced, 0)
        }
        checkNil(counts.estimate(model: "unknown"))
        let normal = TokenCounts(input: 272_000, cached: 270_000, output: 100)
        let extended = TokenCounts(input: 272_001, cached: 270_000, output: 100)
        check(abs((normal.estimate(model: "gpt-6.3-astra") ?? 0) - 0.128) < 1e-9)
        check(abs((extended.estimate(model: "gpt-6.3-astra") ?? 0) - 0.254016) < 1e-9)
        check(abs((extended.estimate(model: "gpt-6.2-sol") ?? 0) - 0.063504) < 1e-9)
        let malformed = TokenCounts(input: 9, cached: 20, written: 12, output: -5)
        checkEqual(malformed.total, 9)
        checkEqual(malformed.cached, 9)
        checkEqual(malformed.written, 0)
    }

    func testUsageIndexFixtures() async throws {
        let manager = FileManager.default
        let temp = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: temp) }
        let root = temp.resolvingSymlinksInPath()
        let codex = root.appendingPathComponent("codex")
        let claude = root.appendingPathComponent("claude")
        let sessions = codex.appendingPathComponent("sessions")
        let projects = claude.appendingPathComponent("projects")
        let folder = projects.appendingPathComponent("-repos-Store")
        let ignored = projects.appendingPathComponent("-repos-Secret-Repo")
        for directory in [sessions, folder, ignored] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let now = Date()
        let date = ISO8601DateFormatter().string(from: now)
        let before = ISO8601DateFormatter().string(from: now.addingTimeInterval(-600))
        let future = ISO8601DateFormatter().string(from: now.addingTimeInterval(7200))
        let file = sessions.appendingPathComponent("rollout-a.jsonl")
        let outside = root.appendingPathComponent("rollout-outside.jsonl")
        let link = sessions.appendingPathComponent("rollout-link.jsonl")
        let secret = sessions.appendingPathComponent("rollout-secret.jsonl")
        func event(_ stamp: String, input: Int, output: Int, cached: Int) -> String {
            #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(input),"output_tokens":\#(output),"cached_input_tokens":\#(cached)}},"rate_limits":{"limit_id":"codex","plan_type":"plus","primary":{"used_percent":12,"window_minutes":300}}}}"#
        }
        let lines = [
            event(before, input: 30, output: 2, cached: 0),
            #"{"type":"turn_context","payload":{"model":"gpt-6.2-sol"}}"#,
            event(date, input: 130, output: 12, cached: 50),
            event(date, input: 130, output: 12, cached: 50),
            #"{"type":"turn_context","payload":{"model":"future-model"}}"#,
            event(date, input: 150, output: 15, cached: 55),
            #"{"timestamp":"\#(before)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":1}}}}"#,
            #"{"timestamp":"\#(date)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limitId":"other","primary":{"usedPercent":88}}}}"#,
            #"{"timestamp":"\#(future)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":55}}}}"#,
            #"{"type":"event_msg","payload":{"type":"token_count""#
        ].joined(separator: "\n")
        for url in [file, secret, outside] { try Data(lines.utf8).write(to: url) }
        try manager.createSymbolicLink(at: link, withDestinationURL: outside)
        var connection: OpaquePointer?
        checkEqual(sqlite3_open(codex.appendingPathComponent("state_5.sqlite").path, &connection), SQLITE_OK)
        defer { sqlite3_close(connection) }
        func sql(_ query: String) { checkEqual(sqlite3_exec(connection, query, nil, nil, nil), SQLITE_OK) }
        sql("CREATE TABLE threads (id TEXT, rollout_path TEXT, cwd TEXT, model TEXT, name TEXT, created_at INTEGER, updated_at INTEGER)")
        for (index, url) in [file, secret, link, outside].enumerated() {
            let path = url.path.replacingOccurrences(of: "'", with: "''")
            let directory = index == 1 ? "/repos/Secret Repo" : "/repos/App"
            sql("INSERT INTO threads VALUES ('id\(index)','\(path)','\(directory)','future-model','Checkout',\(Int(now.timeIntervalSince1970) - 40),\(Int(now.timeIntervalSince1970)))")
        }
        let assistant = #"{"timestamp":"\#(date)","type":"assistant","cwd":"/repos/Store","requestId":"r","message":{"model":"claude-sonnet-4-6","id":"a","usage":{"input_tokens":30,"output_tokens":15,"cache_creation_input_tokens":20,"cache_read_input_tokens":40,"cache_creation":{"ephemeral_1h_input_tokens":10}}}}"#
        let claudeFile = folder.appendingPathComponent("a.jsonl")
        let claudeLines = [assistant, assistant, assistant.replacingOccurrences(of: "assistant", with: "user")]
        try Data(claudeLines.joined(separator: "\n").utf8).write(to: claudeFile)
        try Data(assistant.utf8).write(to: ignored.appendingPathComponent("b.jsonl"))
        try manager.createSymbolicLink(at: folder.appendingPathComponent("skip.jsonl"), withDestinationURL: claudeFile)

        let index = UsageIndex(codexHome: codex, claudeHome: claude)
        let filter = ProjectFilter(["Secret Repo"])
        let sources: Set<Provider> = [.claude, .codex]
        let history = await index.load(providers: sources, excluding: filter, now: now)
        let summary = UsageSummary(history: history, period: 7, now: now)
        checkEqual(history.skippedFiles, 0)
        checkEqual(history.sessions.count, 2)
        checkEqual(history.sessions[SessionKey(.codex, "id0")]?.name, "Checkout")
        checkEqual(history.lastCodexUsage?.limits.first?.used, 12)
        checkEqual(history.lastCodexUsage?.plan, "plus")
        checkEqual(summary.total.tokens, 238)
        checkEqual(summary.total.unpriced, 23)
        checkEqual(summary.models["gpt-6.2-sol"]?.tokens, 110)
        checkEqual(summary.projects["App"]?.tokens, 133)
        checkEqual(summary.projects["Store"]?.tokens, 105)
        checkEqual(summary.providers[.claude]?.cached, 40)
        checkEqual(summary.providers[.codex]?.cached, 55)
        checkEqual(await index.load(providers: sources, excluding: filter, now: now), history)
        let agents = folder.appendingPathComponent("a/subagents")
        try manager.createDirectory(at: agents, withIntermediateDirectories: true)
        let nested = assistant.replacingOccurrences(of: #""id":"a""#, with: #""id":"b""#)
        try Data((assistant + "\n" + nested).utf8).write(to: agents.appendingPathComponent("agent-one.jsonl"))
        try Data(nested.utf8).write(to: agents.appendingPathComponent("agent-two.jsonl"))
        let combined = await index.load(providers: sources, excluding: filter, now: now)
        checkEqual(combined.sessions[.init(.claude, "a")]?.totals.tokens, 210)
        checkEqual(UsageSummary(history: combined, period: 7, now: now).total.tokens, 343)
        checkEqual(await index.load(providers: sources, excluding: filter, now: now), combined)
        try manager.removeItem(at: agents)
        // A partial write must not poison subsequent reads. Replace it with a complete new sample.
        try Data((lines + "\n" + event(date, input: 190, output: 25, cached: 60)).utf8).write(to: file, options: .atomic)
        let updated = await index.load(providers: sources, excluding: filter, now: now)
        checkEqual(UsageSummary(history: updated, period: 7, now: now).total.tokens, 288)
        let withoutApp = await index.load(providers: sources, excluding: ProjectFilter(["Secret Repo", "/repos/App"]), now: now)
        checkEqual(withoutApp.sessions.count, 1)
        checkNil(withoutApp.lastCodexUsage)
        let disconnected = await index.load(providers: [], excluding: filter, now: now)
        checkEqual(disconnected, UsageHistory())
        try manager.removeItem(at: claudeFile)
        let missing = await index.load(providers: [.claude], excluding: filter, now: now)
        check(missing.groups.isEmpty)
    }
}
