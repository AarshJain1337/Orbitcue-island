import Darwin
import Foundation

public struct ChannelPresence: Codable {
    public let id: String
    public let session: String
    public let host: AgentHost
    public let directory: String
    public let date: Date

    public init(id: String, session: String, host: AgentHost, directory: String, date: Date = Date()) {
        self.id = id
        self.session = session
        self.host = host
        self.directory = directory
        self.date = date
    }
}

public struct LocalStore {
    public let root: URL
    public var inbox: URL { root.appendingPathComponent("inbox", isDirectory: true) }
    public var outbox: URL { root.appendingPathComponent("outbox", isDirectory: true) }
    public var channels: URL { root.appendingPathComponent("channels", isDirectory: true) }

    public init(root: URL? = nil) {
        let override = ProcessInfo.processInfo.environment["NOVA_ISLAND_DATA"].map { URL(fileURLWithPath: $0) }
        self.root = root ?? override ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Nova Island", isDirectory: true)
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
        guard let data = try? Data(contentsOf: file),
              let history = try? JSONDecoder().decode([SessionRecord].self, from: data) else { return [] }
        return history
    }

    public func saveHistory(_ records: [SessionRecord]) throws {
        try write(records, to: root, name: "recent")
    }

    public func publish(_ event: Event) throws {
        guard !projectFilter().excludes(event.directory) else { return }
        try write(event, to: inbox, name: event.id.uuidString)
    }

    public func saveUsage(_ readings: [Provider: Usage]) throws {
        try write(readings, to: root, name: "usage")
    }

    public func loadUsage(now: Date = Date()) -> [Provider: Usage] {
        let file = root.appendingPathComponent("usage.json")
        guard let data = try? Data(contentsOf: file), data.count <= 65_536,
              let readings = try? JSONDecoder().decode([Provider: Usage].self, from: data) else { return [:] }
        return readings.filter { now.timeIntervalSince($0.value.date) < 604_800 && $0.value.date <= now.addingTimeInterval(60) }
    }

    public func send(_ action: ClaudeAction) throws {
        guard UUID(uuidString: action.connection) != nil else { throw CocoaError(.fileWriteInvalidFileName) }
        try write(action, to: outbox, name: action.connection + "-" + UUID().uuidString)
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
        return files.compactMap { file in
            guard file.pathExtension == "json", UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
                  let data = try? Data(contentsOf: file), data.count < 65536,
                  let presence = try? JSONDecoder().decode(ChannelPresence.self, from: data),
                  file.deletingPathExtension().lastPathComponent == presence.id,
                  abs(now.timeIntervalSince(presence.date)) < 5 else { return nil }
            return presence
        }
    }

    public func isChannelLive(_ connection: String, now: Date = Date()) -> Bool {
        guard UUID(uuidString: connection) != nil,
              let data = try? Data(contentsOf: channels.appendingPathComponent(connection + ".json")) else { return false }
        let decoder = JSONDecoder()
        let date = (try? decoder.decode(ChannelPresence.self, from: data))?.date
            ?? (try? decoder.decode(Date.self, from: data))
        return date.map { abs(now.timeIntervalSince($0)) < 5 } ?? false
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
            guard (values.fileSize ?? Int.max) <= 65_536, let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }
    }

    private func write<T: Encodable>(_ value: T, to directory: URL, name: String) throws {
        try prepare()
        let data = try JSONEncoder().encode(value)
        guard data.count <= 65_536 else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: directory.appendingPathComponent(name + ".json"), options: .atomic)
    }
}
