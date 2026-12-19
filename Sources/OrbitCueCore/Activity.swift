import Foundation

public enum Provider: String, Codable, CaseIterable, Hashable {
    case codex, claude, copilot, cursor, antigravity, custom

    public var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .copilot: "GitHub Copilot"
        case .cursor: "Cursor"
        case .antigravity: "Antigravity"
        case .custom: "Custom agent"
        }
    }
}

public enum AgentHost: String, Codable, Hashable, Sendable {
    case terminal, iterm, ghostty, warp, vscode, chatgpt, claudeDesktop, cursor, antigravity, superset

    public var title: String {
        switch self {
        case .terminal: "Terminal"
        case .iterm: "iTerm2"
        case .ghostty: "Ghostty"
        case .warp: "Warp"
        case .vscode: "VS Code"
        case .chatgpt: "ChatGPT"
        case .claudeDesktop: "Claude"
        case .cursor: "Cursor"
        case .antigravity: "Antigravity"
        case .superset: "Superset"
        }
    }

    public var bundleIdentifiers: [String] {
        switch self {
        case .terminal: ["com.apple.Terminal"]
        case .iterm: ["com.googlecode.iterm2"]
        case .ghostty: ["com.mitchellh.ghostty"]
        case .warp: ["dev.warp.Warp-Stable"]
        case .vscode: ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"]
        case .chatgpt: ["com.openai.chat", "com.openai.codex"]
        case .claudeDesktop: ["com.anthropic.claudefordesktop"]
        case .cursor: ["com.todesktop.230313mzl4w4u92"]
        case .antigravity: ["com.google.antigravity"]
        case .superset: ["com.superset.desktop", "com.superset.app", "sh.superset.app"]
        }
    }
}

public struct SessionKey: Codable, Hashable {
    public let provider: Provider
    public let id: String

    public init(_ provider: Provider, _ id: String) {
        self.provider = provider
        self.id = id
    }
}

public enum Phase: String, Codable {
    case idle, running, waiting, finished, interrupted, failed, disconnected
}

public struct Limit: Codable, Hashable, Identifiable {
    public let label: String
    public let used: Double
    public let reset: Date?
    // Older cache files share Usage.date across all windows. A sparse
    // update must keep the original sampling time for an omitted window.
    public internal(set) var sampledAt: Date?
    public var id: String { label }
    public var remaining: Double { 100 - used }

    public init(label: String, used: Double, reset: Date?, sampledAt: Date? = nil) {
        self.label = label
        self.used = used.isFinite ? min(100, max(0, used)) : 100
        self.reset = reset
        self.sampledAt = sampledAt
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(label: fields.decode(String.self, forKey: .label),
                      used: fields.decode(Double.self, forKey: .used),
                      reset: fields.decodeIfPresent(Date.self, forKey: .reset),
                      sampledAt: fields.decodeIfPresent(Date.self, forKey: .sampledAt))
    }
}

public struct Usage: Codable, Equatable {
    public var limits: [Limit]
    public var plan: String?
    public var tokens: Int?
    public var estimatedCost: Double?
    public var date: Date

    public init(limits: [Limit] = [], tokens: Int? = nil, estimatedCost: Double? = nil,
                date: Date = Date(), plan: String? = nil) {
        self.limits = limits
        self.plan = plan
        self.tokens = tokens
        self.estimatedCost = estimatedCost
        self.date = date
    }
}

public struct Question: Codable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let options: [String]
    public let allowsText: Bool
    public let multiple: Bool?
    public let descriptions: [String: String]?

    public init(id: String, title: String, options: [String], allowsText: Bool = true,
                multiple: Bool = false, descriptions: [String: String]? = nil) {
        self.id = id
        self.title = title
        self.options = options
        self.allowsText = allowsText
        self.multiple = multiple ? true : nil
        self.descriptions = descriptions
    }

    public func accepts(_ text: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 12_000 else { return false }
        if multiple == true {
            let items = text.components(separatedBy: Self.separator)
            return Set(items).count == items.count && items.allSatisfy(options.contains)
        }
        return allowsText || options.contains(text)
    }

    public static let separator = "\u{1f}"
    public func formattedAnswer(_ text: String) -> String {
        multiple == true ? text.components(separatedBy: Self.separator).joined(separator: ", ") : text
    }
}

public struct PendingRequest: Codable, Hashable, Identifiable {
    public enum Kind: String, Codable { case approval, questions }
    public enum Route: String, Codable { case codex, claudeChannel, claudeQuestion, desktopPrompt }

    public let id: String
    public let kind: Kind
    public let route: Route
    public let title: String
    public let detail: String
    // Older events may contain only a free-form explanation. Never extract
    // a command or a directory from that text.
    public let command: String?
    public let cwd: String?
    public let environmentID: String?
    public let questions: [Question]
    public let expires: Date?

    public init(id: String, kind: Kind, route: Route, title: String, detail: String,
                command: String? = nil, cwd: String? = nil, environmentID: String? = nil,
                questions: [Question] = [], expires: Date? = nil) {
        self.id = id
        self.kind = kind
        self.route = route
        self.title = title
        self.detail = detail
        self.command = command
        self.cwd = cwd
        self.environmentID = environmentID
        self.questions = questions
        self.expires = expires
    }
}

public struct ClaudeAction: Codable {
    public enum Kind: String, Codable { case allow, deny, message, answers, handoff }
    public let session: String
    public let connection: String
    public let request: String?
    public let kind: Kind
    public let text: String?
    public let answers: [String: String]?
    public let date: Date

    public init(session: String, connection: String, request: String?, kind: Kind, text: String? = nil,
                answers: [String: String]? = nil) {
        self.session = session
        self.connection = connection
        self.request = request
        self.kind = kind
        self.text = text
        self.answers = answers
        self.date = Date()
    }
}

public struct Event: Codable, Hashable {
    public enum Kind: String, Codable {
        case start, running, waiting, finished, interrupted, failed, end, request, resolved, usage
        case channelConnected, channelDisconnected, nativeResolution, reply, work
    }

    public let version: Int
    public let id: UUID
    public var key: SessionKey
    public var kind: Kind
    public var date: Date
    public var host: AgentHost?
    public var directory: String?
    public var title: String?
    public var detail: String?
    public var request: PendingRequest?
    public var requestID: String?
    public var connection: String?
    public var usage: Usage?
    public var work: WorkUpdate?

    public init(key: SessionKey, kind: Kind, date: Date = Date(), host: AgentHost? = nil, directory: String? = nil,
                title: String? = nil, detail: String? = nil, request: PendingRequest? = nil,
                requestID: String? = nil, connection: String? = nil, usage: Usage? = nil, work: WorkUpdate? = nil) {
        version = 1
        id = UUID()
        self.key = key
        self.kind = kind
        self.date = date
        self.host = host
        self.directory = directory
        self.title = title
        self.detail = detail
        self.request = request
        self.requestID = requestID
        self.connection = connection
        self.usage = usage
        self.work = work
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

public struct Session: Identifiable, Equatable {
    public let id: SessionKey
    public var host: AgentHost?
    public var reportedHost: Bool?
    public var directory: String?
    public var title: String?
    public var detail: String?
    public var reply: String?
    public var phase: Phase = .idle
    public var updated: Date
    public var requests: [PendingRequest] = []
    public var channel: String?
    public var work = TurnActivity()
    public var project: String {
        let folder = directory.map { URL(fileURLWithPath: $0).lastPathComponent }
        return folder.flatMap { $0.isEmpty || $0 == "/" ? nil : $0 } ?? title ?? id.provider.title
    }
}

public struct SessionRecord: Codable {
    public let key: SessionKey
    public let host: AgentHost?
    public let reportedHost: Bool?
    public let directory: String?
    public let title: String?
    public let phase: Phase
    public let date: Date
    public let channel: String?

    public init(_ session: Session) {
        key = session.id
        host = session.host
        reportedHost = session.reportedHost
        directory = session.directory
        title = session.title
        phase = session.phase
        date = session.updated
        channel = session.channel
    }
}

public struct Activity {
    public private(set) var sessions: [SessionKey: Session] = [:]
    public private(set) var usage: [Provider: Usage] = [:]
    // A heartbeat is connection metadata, not new work. Keep it out of session
    // ordering so an idle terminal never jumps to the top on every tick.
    private var presences: [SessionKey: ChannelPresence] = [:]

    public init() {}

    public mutating func forget(_ keys: Set<SessionKey>) {
        for key in keys {
            sessions.removeValue(forKey: key)
            presences.removeValue(forKey: key)
        }
    }

    public mutating func removeUsage(_ provider: Provider) {
        usage[provider] = nil
    }

    public mutating func restore(_ records: [SessionRecord], liveChannel: (String) -> Bool, now: Date = Date()) {
        for record in records where now.timeIntervalSince(record.date) < 86400 && record.date <= now.addingTimeInterval(60) {
            let phase = record.phase == .running || record.phase == .waiting ? Phase.idle : record.phase
            let channel = record.channel.flatMap { liveChannel($0) ? $0 : nil }
            let host = record.key.provider == .claude && record.host == .chatgpt ? AgentHost.terminal : record.host
            sessions[record.key] = Session(id: record.key, host: host, reportedHost: record.reportedHost, directory: record.directory,
                                           title: record.title, phase: phase, updated: record.date, channel: channel)
        }
    }

    public mutating func attach(_ presence: ChannelPresence) {
        let key = SessionKey(.claude, presence.session)
        if let old = presences[key] {
            if old.id == presence.id, old.date > presence.date { return }
            if old.id != presence.id, (old.connectedAt ?? old.date) > (presence.connectedAt ?? presence.date),
               presence.date.timeIntervalSince(old.date) < 5 { return }
        }
        presences[key] = presence
        var session = sessions[key] ?? Session(id: key, host: presence.host, reportedHost: true,
                                               directory: presence.directory, updated: presence.date)
        if let channel = session.channel, channel != presence.id {
            removeChannelRequests(from: &session)
        }
        if session.channel != presence.id {
            session.host = presence.host
            session.directory = presence.directory
        }
        session.channel = presence.id
        if session.reportedHost != true {
            session.host = presence.host
            session.reportedHost = true
        }
        sessions[key] = session
    }

    public mutating func apply(_ event: Event, reportedHost: Bool = true) {
        guard event.version == 1, !event.key.id.isEmpty else { return }
        if let reading = event.usage {
            let provider = event.key.provider
            usage[provider] = usage[provider]?.merging(reading, for: provider) ?? reading
        }
        guard event.kind != .usage else { return }
        var session = sessions[event.key] ?? Session(id: event.key, updated: event.date)
        // Transport and hook events can arrive in different orders. A resolution
        // for the exact still-open ticket stays valid after an unrelated update.
        if let connection = event.connection, let attached = session.channel,
           event.kind != .channelConnected && connection != attached { return }
        if event.date < session.updated {
            switch event.kind {
            case .resolved: break
            case .start:
                if session.directory == nil, let path = event.directory, path.hasPrefix("/") { session.directory = path }
                if session.title == nil { session.title = event.title }
                if session.host == nil { session.host = event.host; session.reportedHost = reportedHost }
                sessions[event.key] = session
                return
            default: return
            }
        }
        if let host = event.host, reportedHost || session.reportedHost != true {
            session.host = host
            session.reportedHost = reportedHost
        }
        if let directory = event.directory, directory.hasPrefix("/") { session.directory = directory }
        if let title = event.title, !title.isEmpty { session.title = title }
        if event.kind == .running,
           ![.running, .waiting].contains(session.phase) || session.work.started == nil ||
            (event.work?.newTurn == true && event.date.timeIntervalSince(session.work.started ?? .distantPast) > 2) {
            session.work.begin(event.date)
            session.reply = nil
        }
        if let work = event.work { session.work.add(work, directory: session.directory) }
        switch event.kind {
        case .start, .work: break
        case .running:
            if session.phase != .waiting || session.requests.isEmpty {
                session.phase = .running
                session.detail = nil
            }
        case .waiting:
            session.phase = .waiting
            if session.requests.isEmpty { session.detail = event.detail ?? "Waiting for input" }
        case .finished, .failed, .interrupted, .end:
            session.requests.removeAll()
            session.detail = event.detail
            switch event.kind {
            case .finished: session.phase = .finished
            case .failed: session.phase = .failed
            case .interrupted: session.phase = .interrupted
            default:
                if [.running, .waiting, .idle].contains(session.phase) { session.phase = .disconnected }
                session.channel = nil
                presences[event.key] = nil
            }
        case .request:
            guard let request = event.request else { return }
            if request.route == .claudeChannel, let connection = event.connection {
                if session.channel != connection { removeChannelRequests(from: &session) }
                session.channel = connection
            }
            session.requests.removeAll { $0.id == request.id }
            session.requests.append(request)
            session.phase = .waiting
            session.detail = request.title
        case .resolved:
            guard session.requests.contains(where: { $0.id == event.requestID }) else { return }
            session.requests.removeAll { $0.id == event.requestID }
            if session.phase == .waiting && session.requests.isEmpty {
                session.phase = .running
                session.detail = nil
            } else if let next = session.requests.first {
                session.detail = next.title
            }
        case .reply:
            session.reply = event.detail
        case .nativeResolution:
            session.requests.removeAll { $0.route == .claudeChannel }
            if session.phase == .waiting && session.requests.isEmpty {
                session.phase = .running
                session.detail = nil
            }
        case .channelConnected:
            if session.channel != event.connection {
                removeChannelRequests(from: &session)
                presences[event.key] = nil
            }
            session.channel = event.connection
        case .channelDisconnected:
            guard session.channel == event.connection else { return }
            session.channel = nil
            presences[event.key] = nil
            removeChannelRequests(from: &session)
        case .usage: break
        }
        if event.kind != .start { session.updated = max(session.updated, event.date) }
        sessions[event.key] = session
    }

    private func removeChannelRequests(from session: inout Session) {
        session.requests.removeAll { $0.route == .claudeChannel }
        if session.phase == .waiting && session.requests.isEmpty {
            session.detail = "Check the request in Claude Code"
        }
    }

    public mutating func disconnect(_ route: PendingRequest.Route) {
        for key in Array(sessions.keys) {
            guard var session = sessions[key], session.requests.contains(where: { $0.route == route }) else { continue }
            session.requests.removeAll { $0.route == route }
            if session.requests.isEmpty { session.detail = "Connection lost. Check the source app." }
            sessions[key] = session
        }
    }

    public mutating func expire(now: Date, loadedCodex: Set<String> = []) {
        for key in Array(sessions.keys) {
            guard var session = sessions[key] else { continue }
            let count = session.requests.count
            session.requests.removeAll { $0.expires.map { $0 <= now } ?? false }
            if count > 0 && session.requests.isEmpty && session.phase == .waiting {
                session.detail = "Check the request in the source app"
            }
            let hasChannel = presences[key].map { abs(now.timeIntervalSince($0.date)) < 5 } ?? false
            let loaded = key.provider == .codex && loadedCodex.contains(key.id)
            if now.timeIntervalSince(session.updated) > 24 * 60 * 60 && session.requests.isEmpty && !hasChannel && !loaded {
                sessions.removeValue(forKey: key)
                presences.removeValue(forKey: key)
            } else {
                sessions[key] = session
            }
        }
    }
}
