import Darwin
import Foundation
import SQLite3

/// Reads only connected providers' local history. No conversations or charts are uploaded.
/// Per-file summaries live in memory and are discarded on disconnect or exclusion changes.
public actor UsageIndex {
    private struct Source: Equatable {
        let url: URL
        let provider: Provider
        var id: String?
        var name: String?
        var directory: String?
        var model: String?
        var created: Date?
    }

    private struct Fingerprint: Equatable {
        let bytes: Int
        let modified: Date
        let inode: UInt64

        init?(_ url: URL) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let size = attrs[.size] as? NSNumber, let modified = attrs[.modificationDate] as? Date,
                  let inode = attrs[.systemFileNumber] as? NSNumber else { return nil }
            self.bytes = size.intValue
            self.modified = modified
            self.inode = inode.uint64Value
        }
    }

    private struct CachedFile {
        let source: Source
        let fingerprint: Fingerprint
        let history: UsageHistory
        let responses: [ResponseUsage]
    }

    private struct ResponseUsage {
        let id: String
        let date: Date
        let group: UsageGroup
        let amount: UsageTotals
    }

    private var cache: [URL: CachedFile] = [:]
    private var promptCache: [URL: (fingerprint: Fingerprint, tail: DesktopQuestions)] = [:]
    private var promptFilter = ProjectFilter()
    private var filter = ProjectFilter()
    private var timeZone = TimeZone.current
    private let codexHome: URL
    private let claudeHome: URL

    public init(codexHome: URL = Integration.codex.location().deletingLastPathComponent(),
                claudeHome: URL = Integration.claude.location().deletingLastPathComponent()) {
        self.codexHome = codexHome
        self.claudeHome = claudeHome
    }

    public func load(providers: Set<Provider>, excluding filter: ProjectFilter,
                     now: Date = Date(), calendar: Calendar = .current) -> UsageHistory {
        if self.filter != filter || timeZone != calendar.timeZone {
            cache.removeAll()
            self.filter = filter
            timeZone = calendar.timeZone
        }
        var history = UsageHistory()
        let start = calendar.date(byAdding: .day, value: -90, to: calendar.startOfDay(for: now)) ?? now
        var files: [Source] = []
        if providers.contains(.codex) {
            do {
                files += try codexSources(since: start)
                history.indexedCodexThreads = !files.isEmpty
            }
            catch { history.skippedFiles += 1 }
        }
        if providers.contains(.claude) { files += claudeSources() }
        var visited = Set<URL>()
        var claudeResponses = Set<String>()
        let today = calendar.startOfDay(for: now)
        for source in files {
            if Task.isCancelled { return UsageHistory() }
            let url = source.url
            guard visited.insert(url).inserted, let stamp = Fingerprint(url), stamp.modified >= start else { continue }
            let entry: CachedFile
            if let cached = cache[url], cached.source == source, cached.fingerprint == stamp {
                entry = cached
            } else {
                var responses = [ResponseUsage]()
                guard let result = parse(source, calendar: calendar, responses: &responses) else {
                    history.skippedFiles += 1
                    continue
                }
                entry = CachedFile(source: source, fingerprint: stamp, history: result, responses: responses)
                cache[url] = entry
            }
            // Reapply deduplication on warm reads too. A parent log may have
            // gained or lost a copy of a response from an unchanged subagent.
            var parsed = entry.history
            for response in entry.responses where response.group.day >= start && response.date <= now.addingTimeInterval(60) {
                guard claudeResponses.insert(response.id).inserted else { continue }
                parsed.groups[response.group, default: UsageTotals()] += response.amount
                parsed.lastSeen[.claude] = max(parsed.lastSeen[.claude] ?? .distantPast, response.date)
            }
            var sessionTotal = UsageTotals()
            var models: [String: Int] = [:]
            for (group, totals) in parsed.groups where group.day >= start && group.day <= today {
                history.groups[group, default: UsageTotals()] += totals
                sessionTotal += totals
                models[group.model, default: 0] += totals.tokens
            }
            if let id = source.id {
                let key = SessionKey(source.provider, id)
                let previous = history.sessions[key]
                let model = previous?.model ?? source.model ?? models.max(by: { $0.value < $1.value })?.key
                if let previous { sessionTotal += previous.totals }
                history.sessions[key] = SessionUsage(name: previous?.name ?? source.name, model: model, totals: sessionTotal)
            }
            for (provider, date) in parsed.lastSeen where date <= now.addingTimeInterval(60) {
                history.lastSeen[provider] = max(history.lastSeen[provider] ?? .distantPast, date)
            }
            if let quota = parsed.lastCodexUsage, quota.date > (history.lastCodexUsage?.date ?? .distantPast),
               quota.date <= now.addingTimeInterval(60) { history.lastCodexUsage = quota }
        }
        cache = cache.filter { visited.contains($0.key) && $0.value.fingerprint.modified >= start }
        return history
    }

    public func clearDesktopQuestions() { promptCache.removeAll() }

    /// Only eligible Desktop rollouts are inspected. Keep pending fields in
    /// memory, skip historical conversations and resume at the last newline.
    public func desktopQuestions(excluding filter: ProjectFilter, now: Date = Date()) -> [Event]? {
        if promptFilter != filter { promptCache.removeAll(); promptFilter = filter }
        let start = now.addingTimeInterval(-DesktopQuestions.lifetime)
        guard let sources = try? codexSources(since: start, desktopOnly: true) else { return nil }
        var events = [Event]()
        var visited = Set<URL>()
        for source in sources {
            if Task.isCancelled { return nil }
            guard let id = source.id, UUID(uuidString: id) != nil,
                  let directory = source.directory, directory.hasPrefix("/"),
                  visited.insert(source.url).inserted, let fingerprint = Fingerprint(source.url) else { continue }
            let previous = promptCache[source.url]
            var tail = previous?.tail ?? DesktopQuestions()
            if previous?.fingerprint != fingerprint {
                if let old = previous?.fingerprint, old.inode != fingerprint.inode || old.bytes >= fingerprint.bytes {
                    tail = DesktopQuestions()
                }
                guard tail.update(file: source.url, size: fingerprint.bytes, since: max(start, source.created ?? start),
                                  now: now) else { continue }
            }
            for (date, request) in tail.pending(at: now) {
                events.append(Event(key: SessionKey(.codex, id), kind: .request, date: date, host: .chatgpt,
                                    directory: directory, title: source.name, request: request))
            }
            promptCache[source.url] = (fingerprint, tail)
        }
        promptCache = promptCache.filter { visited.contains($0.key) }
        return events.sorted { $0.date < $1.date }
    }

    private func codexSources(since start: Date, desktopOnly: Bool = false) throws -> [Source] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: codexHome.path) else { return [] }
        let contents = try manager.contentsOfDirectory(at: codexHome, includingPropertiesForKeys: nil)
        let databases = contents.filter {
            $0.lastPathComponent.range(of: #"^state_[0-9]+\.sqlite$"#, options: .regularExpression) != nil
        }
        guard let db = databases.max(by: {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }), Fingerprint(db) != nil else { return [] }
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        guard sqlite3_open_v2(db.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw CocoaError(.fileReadUnknown)
        }
        sqlite3_busy_timeout(connection, 500)
        // Check the working directory before opening any rollout. Never follow a path into a project.
        let query = "SELECT rollout_path, cwd, model, created_at, id, name FROM threads WHERE updated_at >= ?" +
            (desktopOnly ? " AND lower(originator) IN ('codex desktop', 'chatgpt desktop', 'codex_desktop') AND archived = 0" : "")
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        if sqlite3_prepare_v2(connection, query, -1, &statement, nil) != SQLITE_OK {
            if desktopOnly { return [] }
            let legacy = "SELECT rollout_path, cwd, NULL, created_at, id, NULL FROM threads WHERE updated_at >= ?"
            guard sqlite3_prepare_v2(connection, legacy, -1, &statement, nil) == SQLITE_OK else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        sqlite3_bind_int64(statement, 1, Int64(start.timeIntervalSince1970))
        let roots = ["sessions", "archived_sessions"].map {
            codexHome.appendingPathComponent($0).resolvingSymlinksInPath().path + "/"
        }
        var result: [Source] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw CocoaError(.fileReadUnknown) }
            guard let cwd = sqlite3_column_text(statement, 1), let path = sqlite3_column_text(statement, 0) else { continue }
            let directory = String(cString: cwd)
            guard !(desktopOnly ? promptFilter : filter).excludes(directory) else { continue }
            let url = URL(fileURLWithPath: String(cString: path)).standardizedFileURL
            guard url.pathExtension == "jsonl", url.lastPathComponent.hasPrefix("rollout-"),
                  roots.contains(where: url.path.hasPrefix),
                  url.resolvingSymlinksInPath().path == url.path else { continue }
            let model = sqlite3_column_text(statement, 2).map { String(cString: $0) }
            let id = sqlite3_column_text(statement, 4).map { String(cString: $0) }
            let name = sqlite3_column_text(statement, 5).map { String(String(cString: $0).prefix(200)) }
            result.append(Source(url: url, provider: .codex, id: id, name: name, directory: directory, model: model,
                                 created: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3))))
        }
        return result
    }

    private func claudeSources() -> [Source] {
        let manager = FileManager.default
        let projects = claudeHome.appendingPathComponent("projects")
        let folders = (try? manager.contentsOfDirectory(at: projects, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                       options: .skipsHiddenFiles)) ?? []
        var sources: [Source] = []
        var nested: [Source] = []
        for folder in folders.sorted(by: { $0.path < $1.path }) where !filter.excludesClaudeFolder(folder.lastPathComponent) {
            guard let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true else { continue }
            let files = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                          options: .skipsHiddenFiles)) ?? []
            for file in files.sorted(by: { $0.path < $1.path }) {
                if file.pathExtension == "jsonl" {
                    sources.append(Source(url: file, provider: .claude, id: file.deletingPathExtension().lastPathComponent))
                    continue
                }
                // Claude stores delegated work in <session>/subagents alongside
                // the top-level log. Never recurse into arbitrary directories.
                let agents = file.appendingPathComponent("subagents", isDirectory: true)
                guard [file, agents].allSatisfy({ directory in
                    guard let meta = try? directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                    else { return false }
                    return meta.isDirectory == true && meta.isSymbolicLink != true
                }) else { continue }
                let logs = (try? manager.contentsOfDirectory(at: agents, includingPropertiesForKeys: nil,
                                                             options: .skipsHiddenFiles)) ?? []
                for log in logs.sorted(by: { $0.path < $1.path }) where log.pathExtension == "jsonl" {
                    nested.append(Source(url: log, provider: .claude, id: file.lastPathComponent))
                }
            }
        }
        return sources + nested
    }

    private struct ClaudeEntry: Decodable {
        struct Message: Decodable {
            struct Counters: Decodable {
                struct Creation: Decodable { let ephemeral_1h_input_tokens: Int? }
                let input_tokens: Int
                let output_tokens: Int
                let cache_creation_input_tokens: Int?
                let cache_read_input_tokens: Int?
                let cache_creation: Creation?

                var counts: TokenCounts {
                    let hits = min(1_000_000_000, max(0, cache_read_input_tokens ?? 0))
                    let writes = min(1_000_000_000, max(0, cache_creation_input_tokens ?? 0))
                    let input = min(1_000_000_000, max(0, input_tokens))
                    return TokenCounts(input: input + hits + writes, cached: hits, written: writes,
                                       longWrites: cache_creation?.ephemeral_1h_input_tokens ?? 0, output: output_tokens)
                }
            }
            let model: String
            let id: String
            let usage: Counters
        }
        let type: String
        let cwd: String?
        let timestamp: String
        let message: Message
        let requestId: String?
    }

    private func parse(_ source: Source, calendar: Calendar, responses: inout [ResponseUsage]) -> UsageHistory? {
        guard let file = fopen(source.url.path, "r") else { return nil }
        var line: UnsafeMutablePointer<CChar>?
        var capacity = 0
        defer { free(line); fclose(file) }
        var result = UsageHistory()
        var model = source.model ?? "Unknown"
        var previous: TokenCounts?
        var messages: [String: ClaudeEntry] = [:]
        let decoder = JSONDecoder()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let seconds = ISO8601DateFormatter()
        func date(_ string: String) -> Date? { fractional.date(from: string) ?? seconds.date(from: string) }
        let claudeMarker = Data(#""assistant""#.utf8)
        let usageMarker = Data(#""usage""#.utf8)
        let context = Data(#""turn_context""#.utf8)
        let tokens = Data(#""token_count""#.utf8)
        let project = source.directory.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Other"
        while !Task.isCancelled {
            let length = getline(&line, &capacity, file)
            guard length > 0, let buffer = line else { break }
            guard length <= 8_388_608 else { continue }
            let data = Data(bytes: buffer, count: length)
            if source.provider == .claude {
                guard data.range(of: usageMarker) != nil,
                      data.range(of: claudeMarker) != nil,
                      let entry = try? decoder.decode(ClaudeEntry.self, from: data),
                      entry.type == "assistant", !filter.excludes(entry.cwd), entry.message.model != "<synthetic>" else { continue }
                // Multiple content blocks of one response repeat the same usage counters.
                guard !entry.message.id.isEmpty else { continue }
                messages[entry.message.id] = entry
                continue
            }
            let header = data.prefix(256)
            guard header.range(of: context) != nil || header.range(of: tokens) != nil else { continue }
            autoreleasepool {
                guard let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let payload = record["payload"] as? [String: Any] else { return }
                if record["type"] as? String == "turn_context" {
                    model = payload["model"] as? String ?? model
                    return
                }
                guard record["type"] as? String == "event_msg", payload["type"] as? String == "token_count",
                      let stamp = record["timestamp"] as? String, let time = date(stamp) else { return }
                if let raw = payload["rate_limits"] as? [String: Any], (raw["limit_id"] as? String ?? "codex") == "codex" {
                    let limits = Adapters.codexLimits(raw)
                    if !limits.isEmpty {
                        result.lastCodexUsage = Usage(limits: limits, date: time, plan: raw["plan_type"] as? String)
                    }
                }
                guard let info = payload["info"] as? [String: Any],
                      let raw = info["total_token_usage"] as? [String: Any],
                      let input = raw["input_tokens"] as? Int, let output = raw["output_tokens"] as? Int else { return }
                let current = TokenCounts(input: input, cached: raw["cached_input_tokens"] as? Int ?? 0,
                                          written: raw["cache_write_input_tokens"] as? Int ?? 0, output: output)
                var counts = current
                if let previous, previous.total <= current.total { counts = current.increase(since: previous) }
                previous = current
                // Forked rollouts may contain earlier turns from the parent session.
                guard time >= source.created ?? .distantPast else { return }
                result.add(counts, date: time, provider: .codex, model: model, project: project, calendar: calendar)
            }
        }
        guard !Task.isCancelled, ferror(file) == 0 else { return nil }
        for entry in messages.values {
            guard let time = date(entry.timestamp) else { continue }
            let project = entry.cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Other"
            let group = UsageGroup(day: calendar.startOfDay(for: time), provider: .claude, model: entry.message.model, project: project)
            var amount = UsageTotals()
            amount.add(entry.message.usage.counts, model: entry.message.model)
            guard amount.tokens > 0 else { continue }
            responses.append(ResponseUsage(id: entry.message.id, date: time, group: group, amount: amount))
        }
        return result
    }
}
