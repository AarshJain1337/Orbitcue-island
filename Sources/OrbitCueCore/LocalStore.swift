import Darwin
import Foundation

public struct ChannelPresence: Codable {
    public let id: String
    public let session: String
    public let host: AgentHost
    public let directory: String
    public let date: Date
    /// Stable across heartbeats. Older bridge versions only supplied the heartbeat date.
    public let connectedAt: Date?

    public init(id: String, session: String, host: AgentHost, directory: String, date: Date = Date(),
                connectedAt: Date? = nil) {
        self.id = id
        self.session = session
        self.host = host
        self.directory = directory
        self.date = date
        self.connectedAt = connectedAt
    }
}

public struct LocalStore {
    public let root: URL
    public var inbox: URL { root.appendingPathComponent("inbox", isDirectory: true) }
    public var outbox: URL { root.appendingPathComponent("outbox", isDirectory: true) }
    public var channels: URL { root.appendingPathComponent("channels", isDirectory: true) }

    public init(root: URL? = nil) {
        let override = ProcessInfo.processInfo.environment["ORBITCUE_DATA"].map { URL(fileURLWithPath: $0) }
        self.root = root ?? override ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/OrbitCue", isDirectory: true)
    }

    public func prepare() throws {
        for directory in [root, inbox, outbox, channels] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                  let mode = (attributes[.posixPermissions] as? NSNumber)?.uint16Value, mode & 0o077 == 0 else {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
    }

    public func loadHistory() -> [SessionRecord] {
        let file = root.appendingPathComponent("recent.json")
        guard let data = readRecord(file),
              let history = try? JSONDecoder().decode([SessionRecord].self, from: data) else { return [] }
        return history
    }

    public func saveHistory(_ records: [SessionRecord]) throws {
        try write(records, to: root, name: "recent")
    }

    public func publish(_ event: Event) throws {
        let filter = projectFilter()
        guard !filter.excludes(event.directory) else { return }
        var event = event
        if let root = event.directory {
            event.work?.files.removeAll { filter.excludes(root + "/" + $0) }
        }
        try write(event, to: inbox, name: event.id.uuidString)
    }

    public func saveUsage(_ readings: [Provider: Usage]) throws {
        try write(readings, to: root, name: "usage")
    }

    public func loadUsage(now: Date = Date()) -> [Provider: Usage] {
        let file = root.appendingPathComponent("usage.json")
        guard let data = readRecord(file),
              let readings = try? JSONDecoder().decode([Provider: Usage].self, from: data) else { return [:] }
        return readings.filter { now.timeIntervalSince($0.value.date) < 604_800 && $0.value.date <= now.addingTimeInterval(60) }
    }

    public func send(_ action: ClaudeAction) throws {
        guard UUID(uuidString: action.connection) != nil else { throw CocoaError(.fileWriteInvalidFileName) }
        try write(action, to: outbox, name: action.connection + "-" + UUID().uuidString)
    }

    // A question hook must fall straight through to Claude when OrbitCue is
    // closed, previewing examples, disconnected or no longer responding.
    public func setQuestionReceiver(_ active: Bool, now: Date = Date()) throws {
        let file = root.appendingPathComponent("question-receiver.json")
        if active { try write(now, to: root, name: "question-receiver") }
        else if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    public func hasQuestionReceiver(now: Date = Date()) -> Bool {
        guard let data = readRecord(root.appendingPathComponent("question-receiver.json")),
              let stamp = try? JSONDecoder().decode(Date.self, from: data) else { return false }
        return abs(now.timeIntervalSince(stamp)) < 6
    }

    public func setHeartbeat(connection: String) throws {
        guard UUID(uuidString: connection) != nil else { throw CocoaError(.fileWriteInvalidFileName) }
        try write(Date(), to: channels, name: connection)
    }

    public func setHeartbeat(_ presence: ChannelPresence) throws {
        guard UUID(uuidString: presence.id) != nil else { throw CocoaError(.fileWriteInvalidFileName) }
        try write(presence, to: channels, name: presence.id)
    }

    public func channelPresences(now: Date = Date()) -> [ChannelPresence] {
        let files = (try? FileManager.default.contentsOfDirectory(at: channels, includingPropertiesForKeys: [.fileSizeKey],
                                                                  options: [.skipsHiddenFiles])) ?? []
        var current: [String: ChannelPresence] = [:]
        for file in files {
            guard file.pathExtension == "json", UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
                  let data = readRecord(file),
                  let presence = try? JSONDecoder().decode(ChannelPresence.self, from: data),
                  file.deletingPathExtension().lastPathComponent == presence.id,
                  !presence.session.isEmpty, abs(now.timeIntervalSince(presence.date)) < 5 else { continue }
            // A resumed session can have two bridges alive during a handover.
            // Pick a single owner without depending on directory enumeration order.
            if let existing = current[presence.session],
               (existing.connectedAt ?? existing.date, existing.id) >= (presence.connectedAt ?? presence.date, presence.id) {
                continue
            }
            current[presence.session] = presence
        }
        return Array(current.values)
    }

    public func isChannelLive(_ connection: String, session: String? = nil, now: Date = Date()) -> Bool {
        guard UUID(uuidString: connection) != nil,
              let data = readRecord(channels.appendingPathComponent(connection + ".json")) else { return false }
        let decoder = JSONDecoder()
        if let presence = try? decoder.decode(ChannelPresence.self, from: data) {
            guard presence.id == connection && (session == nil || presence.session == session)
                && abs(now.timeIntervalSince(presence.date)) < 5 else { return false }
            // During a resume the previous channel may still be heartbeating.
            // Recheck ownership at the moment of a user action.
            return session == nil || channelPresences(now: now).contains { $0.id == connection }
        }
        guard session == nil, let date = try? decoder.decode(Date.self, from: data) else { return false }
        return abs(now.timeIntervalSince(date)) < 5
    }

    private func readRecord(_ file: URL, limit: Int = 65_536) -> Data? {
        guard let meta = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              meta.isRegularFile == true, meta.isSymbolicLink != true, (meta.fileSize ?? .max) <= limit,
              let data = try? Data(contentsOf: file), data.count <= limit else { return nil }
        return data
    }

    public func removeHeartbeat(connection: String) {
        guard UUID(uuidString: connection) != nil else { return }
        try? FileManager.default.removeItem(at: channels.appendingPathComponent(connection + ".json"))
    }

    public func receive(now: Date = Date()) -> [Event] {
        consume(Event.self, in: inbox)
            .filter { $0.date >= now.addingTimeInterval(-86400) && $0.date <= now.addingTimeInterval(60) }
            .sorted { $0.date < $1.date }
    }

    public func receiveActions(connection: String) -> [ClaudeAction] {
        consume(ClaudeAction.self, in: outbox, prefix: connection + "-")
            .filter { $0.connection == connection && abs($0.date.timeIntervalSinceNow) < 10 }
            .sorted { $0.date < $1.date }
    }

    private func consume<T: Decodable>(_ type: T.Type, in directory: URL, prefix: String = "") -> [T] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles])) ?? []
        let now = Date()
        return files.compactMap { file in
            guard file.pathExtension == "json",
                  let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { return nil }
            guard file.lastPathComponent.hasPrefix(prefix) else {
                if let modified = values.contentModificationDate, now.timeIntervalSince(modified) > 60 {
                    try? FileManager.default.removeItem(at: file)
                }
                return nil
            }
            defer { try? FileManager.default.removeItem(at: file) }
            guard let data = readRecord(file) else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }
    }

    public func loadDeveloperData() throws -> DeveloperData {
        let url = root.appendingPathComponent("developer.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return DeveloperData() }
        guard let bytes = readRecord(url, limit: 1_048_576) else { throw CocoaError(.fileReadNoPermission) }
        let value = try JSONDecoder().decode(DeveloperData.self, from: bytes)
        guard value.projects.count <= 50, value.clips.count <= 50,
              Set(value.projects.map(\.folder)).count == value.projects.count,
              Set(value.projects.map(\.id)).count == value.projects.count,
              Set(value.clips.map(\.id)).count == value.clips.count else { throw CocoaError(.fileReadCorruptFile) }
        for project in value.projects { try project.validate() }
        return value
    }

    public func saveDeveloperData(_ value: DeveloperData) throws {
        for project in value.projects { try project.validate() }
        guard value.clips.allSatisfy(\.isValid) else { throw DeveloperError.invalidClip }
        try write(value, to: root, name: "developer", limit: 1_048_576)
    }

    public func loadPace() -> UsagePace {
        guard let bytes = readRecord(root.appendingPathComponent("pace.json"), limit: 256_000),
              let value = try? JSONDecoder().decode(UsagePace.self, from: bytes) else { return UsagePace() }
        return value
    }

    public func savePace(_ value: UsagePace?) throws {
        if let value { try write(value, to: root, name: "pace", limit: 256_000) }
        else {
            let url = root.appendingPathComponent("pace.json")
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
    }

    private func write<T: Encodable>(_ value: T, to directory: URL, name: String, limit: Int = 65_536) throws {
        try prepare()
        let data = try JSONEncoder().encode(value)
        guard data.count <= limit else { throw CocoaError(.fileWriteUnknown) }
        let url = directory.appendingPathComponent(name + ".json")
        // Set permissions before publishing. A reader may consume the file
        // immediately, and a caller's umask can be permissive.
        let temp = directory.appendingPathComponent("." + UUID().uuidString)
        let manager = FileManager.default
        guard manager.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        if rename(temp.path, url.path) != 0 {
            let code = errno
            try? manager.removeItem(at: temp)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}
