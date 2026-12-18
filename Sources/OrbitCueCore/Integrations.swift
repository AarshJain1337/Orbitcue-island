import Foundation

/// Long-running tools can continue sending hooks after their settings change.
/// The app checks the current selection again before displaying any data.
public struct ConnectedTools {
    private let enabled: Set<Provider>
    private let claudeUsage: Bool

    public init(_ integrations: Set<Integration>, claudeUsage: Bool) {
        self.enabled = Set(integrations.map(\.provider))
        self.claudeUsage = claudeUsage
    }

    public func includes(_ provider: Provider) -> Bool {
        provider == .custom || enabled.contains(provider)
    }

    public func includesUsage(_ provider: Provider) -> Bool {
        includes(provider) && (provider != .claude || claudeUsage)
    }

    public func accepts(_ event: Event) -> Bool {
        event.kind == .usage || event.usage != nil ? includesUsage(event.key.provider) : includes(event.key.provider)
    }
}

public enum Integration: String, CaseIterable, Identifiable {
    case codex, claude, copilot, cursor, antigravity
    public var id: String { rawValue }
    public var provider: Provider { Provider(rawValue: rawValue) ?? .custom }

    public var surfaces: String {
        switch self {
        case .codex: "Terminal · ChatGPT desktop"
        case .claude: "Terminal · VS Code · Claude desktop"
        case .copilot: "VS Code agent sessions"
        case .cursor: "Cursor agent sessions"
        case .antigravity: "Antigravity app · IDE · CLI"
        }
    }

    public var file: String {
        switch self {
        case .codex: "hooks.json"
        case .claude: "settings.json"
        case .copilot: "hooks/orbitcue.json"
        case .cursor: "hooks.json"
        case .antigravity: "config/hooks.json"
        }
    }

    public func location(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                         environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        switch self {
        case .codex: base(environment["CODEX_HOME"], home: home, fallback: ".codex").appendingPathComponent(file)
        case .claude: base(environment["CLAUDE_CONFIG_DIR"], home: home, fallback: ".claude").appendingPathComponent(file)
        case .copilot: base(environment["COPILOT_HOME"], home: home, fallback: ".copilot").appendingPathComponent(file)
        case .cursor: home.appendingPathComponent(".cursor").appendingPathComponent(file)
        case .antigravity: home.appendingPathComponent(".gemini").appendingPathComponent(file)
        }
    }

    public var hint: String {
        switch self {
        case .codex: "Review OrbitCue in Codex CLI with /hooks, then reopen the session."
        case .claude: "Reopen Claude Code after connecting."
        case .copilot: "Start a local Copilot session in a trusted workspace."
        case .cursor: "Reopen the Agent pane after connecting."
        case .antigravity: "Review OrbitCue in Customizations → Hooks, then start a session."
        }
    }

    private func base(_ path: String?, home: URL, fallback: String) -> URL {
        if let path, path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        return home.appendingPathComponent(fallback)
    }

    private var events: [String] {
        switch self {
        case .codex: ["SessionStart", "UserPromptSubmit", "PostToolUse", "PermissionRequest", "Stop", "Interrupt", "SessionEnd"]
        case .claude: ["SessionStart", "UserPromptSubmit", "PostToolUse", "PostToolUseFailure", "PostToolBatch",
                       "ElicitationResult", "PermissionRequest", "Notification", "Stop", "StopFailure", "Interrupt", "SessionEnd"]
        case .copilot: ["sessionStart", "userPromptSubmitted", "agentStop", "permissionRequest", "postToolUse", "sessionEnd"]
        case .cursor: ["sessionStart", "beforeSubmitPrompt", "stop", "sessionEnd"]
        case .antigravity: ["SessionStart", "PreInvocation", "Stop"]
        }
    }

    public func isInstalled(at url: URL, bridge: URL? = nil) -> Bool {
        if bridge == nil, let previous = previousCopilotFile(for: url), isInstalled(at: previous) { return true }
        guard let document = try? read(url) else { return false }
        let hooks = hookMap(document.object)
        if self == .claude, let bridge {
            let entries = hooks["PreToolUse"] as? [[String: Any]] ?? []
            guard entries.contains(where: { $0["matcher"] as? String == "AskUserQuestion" &&
                ownedCommands($0).contains(questionCommand(bridge)) }) else { return false }
        }
        return events.allSatisfy { event in
            // The first release had neither of these events. Recognize the
            // connection and offer Repair when checking its current helper.
            if bridge == nil, self == .claude, ["StopFailure", "Interrupt"].contains(event) { return true }
            let commands = (hooks[event] as? [[String: Any]] ?? []).flatMap(ownedCommands)
            guard let bridge else { return !commands.isEmpty }
            return commands == [hookCommand(bridge, event)]
        }
    }

    private func hookCommand(_ bridge: URL, _ event: String) -> String {
        "ORBITCUE_HOOK=1 " + Self.quote(bridge.path) + " hook " + rawValue + " " + event
    }

    private func previousCopilotFile(for url: URL) -> URL? {
        guard self == .copilot, url.lastPathComponent == "orbitcue.json" else { return nil }
        return url.deletingLastPathComponent().appendingPathComponent(InstallationUpgrade.previousAgent + ".json")
    }

    private func questionCommand(_ bridge: URL) -> String {
        "ORBITCUE_HOOK=1 " + Self.quote(bridge.path) + " question"
    }

    public func configure(enabled: Bool, at url: URL, bridge: URL) throws {
        let document = try read(url)
        var object = document.object
        var hooks = self == .antigravity ? object["orbitcue"] as? [String: Any] ?? [:] : hookMap(object)
        if self == .antigravity, var old = object[InstallationUpgrade.previousAgent] as? [String: Any] {
            for event in events {
                guard let group = old[event] as? [[String: Any]] else { continue }
                let kept = group.compactMap(removingOwnedCommands)
                old[event] = kept.isEmpty ? nil : kept
            }
            object[InstallationUpgrade.previousAgent] = old.isEmpty ? nil : old
        }
        let originalHooks: Any? = switch self {
        case .antigravity: object["orbitcue"]
        default: object["hooks"]
        }
        if let originalHooks, !(originalHooks is [String: Any]) {
            throw CocoaError(.fileReadCorruptFile)
        }
        for event in events {
            let existing = hooks[event]
            if let existing, !(existing is [[String: Any]]) {
                throw CocoaError(.fileReadCorruptFile)
            }
            var entries = (existing as? [[String: Any]] ?? []).compactMap(removingOwnedCommands)
            if enabled {
                let command = hookCommand(bridge, event)
                switch self {
                case .cursor: entries.append(["command": command])
                case .copilot: entries.append(["type": "command", "bash": command, "timeoutSec": 2])
                case .antigravity: entries.append(["type": "command", "command": command, "timeout": 2])
                case .codex, .claude: entries.append(["hooks": [["type": "command", "command": command, "timeout": 2]]])
                }
            }
            hooks[event] = entries.isEmpty ? nil : entries
        }
        if self == .claude {
            let existing = hooks["PreToolUse"]
            if let existing, !(existing is [[String: Any]]) { throw CocoaError(.fileReadCorruptFile) }
            var entries = (existing as? [[String: Any]] ?? []).compactMap(removingOwnedCommands)
            if enabled {
                let command: [String: Any] = ["type": "command", "command": questionCommand(bridge), "timeout": 125]
                entries.append(["matcher": "AskUserQuestion", "hooks": [command]])
            }
            hooks["PreToolUse"] = entries.isEmpty ? nil : entries
        }
        switch self {
        case .antigravity: object["orbitcue"] = hooks.isEmpty ? nil : hooks
        case .copilot:
            if enabled && object["version"] == nil { object["version"] = 1 }
            object["hooks"] = hooks.isEmpty ? nil : hooks
        default: object["hooks"] = hooks.isEmpty ? nil : hooks
        }
        try save(object, to: url, replacing: document.data)
        if let previous = previousCopilotFile(for: url), isInstalled(at: previous) {
            try configure(enabled: false, at: previous, bridge: bridge)
        }
    }

    private static func ownsStatus(_ command: String) -> Bool {
        command.hasPrefix("ORBITCUE_STATUS=1 ") || command.hasPrefix(InstallationUpgrade.previousStatus)
    }

    public static func claudeUsageIsInstalled(at url: URL, bridge: URL? = nil) -> Bool {
        guard let document = try? Self.claude.read(url),
              let status = document.object["statusLine"] as? [String: Any],
              let command = status["command"] as? String else { return false }
        if let bridge { return command.hasPrefix("ORBITCUE_STATUS=1 " + quote(bridge.path) + " status") }
        return ownsStatus(command)
    }

    public static func enableClaudeUsage(at url: URL, bridge: URL) throws {
        let document = try Self.claude.read(url)
        var object = document.object
        let command = "ORBITCUE_STATUS=1 " + quote(bridge.path) + " status"
        if let existing = object["statusLine"] {
            guard var status = existing as? [String: Any], status["type"] as? String == "command",
                  let original = status["command"] as? String else { throw CocoaError(.fileReadCorruptFile) }
            if ownsStatus(original) {
                if let wrapped = originalClaudeCommand(original) {
                    status["command"] = command + " -- " + quote(wrapped)
                } else if original.hasSuffix(" status") {
                    status["command"] = command
                } else { throw CocoaError(.fileReadCorruptFile) }
            } else {
                status["command"] = command + " -- " + quote(original)
            }
            object["statusLine"] = status
        } else {
            object["statusLine"] = ["type": "command", "command": command]
        }
        try Self.claude.save(object, to: url, replacing: document.data)
    }

    public static func disableClaudeUsage(at url: URL) throws {
        let document = try Self.claude.read(url)
        var object = document.object
        guard var status = object["statusLine"] as? [String: Any],
              let command = status["command"] as? String, ownsStatus(command) else { return }
        if let original = originalClaudeCommand(command) {
            status["command"] = original
            object["statusLine"] = status
        } else if command.hasSuffix(" status") {
            object["statusLine"] = nil
        } else { throw CocoaError(.fileReadCorruptFile) }
        try Self.claude.save(object, to: url, replacing: document.data)
    }

    static func originalClaudeCommand(_ command: String) -> String? {
        guard let boundary = command.range(of: " status -- '"),
              command.hasSuffix("'"), boundary.upperBound < command.endIndex else { return nil }
        return String(command[boundary.upperBound..<command.index(before: command.endIndex)])
            .replacingOccurrences(of: "'\\''", with: "'")
    }

    private func hookMap(_ object: [String: Any]) -> [String: Any] {
        if self == .antigravity {
            return (object["orbitcue"] ?? object[InstallationUpgrade.previousAgent]) as? [String: Any] ?? [:]
        }
        return object["hooks"] as? [String: Any] ?? [:]
    }

    private func ownedCommands(_ entry: [String: Any]) -> [String] {
        let direct = ["command", "bash"].compactMap { entry[$0] as? String }.filter {
            $0.hasPrefix("ORBITCUE_HOOK=1 ") || $0.hasPrefix(InstallationUpgrade.previousHook)
        }
        return direct + (entry["hooks"] as? [[String: Any]] ?? []).flatMap(ownedCommands)
    }

    private func removingOwnedCommands(_ entry: [String: Any]) -> [String: Any]? {
        guard !ownedCommands(entry).isEmpty else { return entry }
        // Claude and Codex allow several commands to share one matcher.
        // Remove just the OrbitCue child, never a sibling from another integration.
        guard let hooks = entry["hooks"] as? [[String: Any]] else { return nil }
        let kept = hooks.compactMap(removingOwnedCommands)
        guard !kept.isEmpty else { return nil }
        var result = entry
        result["hooks"] = kept
        return result
    }

    private func read(_ url: URL) throws -> (object: [String: Any], data: Data?) {
        do {
            let data = try Data(contentsOf: url)
            guard let object = try JSONSerialization.jsonObject(with: data, options: [.json5Allowed]) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return (object, data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return ([:], nil)
        }
    }

    private func save(_ object: [String: Any], to url: URL, replacing previous: Data?) throws {
        let manager = FileManager.default
        let existingMode = (try? manager.attributesOfItem(atPath: url.path)[.posixPermissions]) as? NSNumber
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        if previous == data { return }
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let previous {
            let backup = url.appendingPathExtension("orbitcue-backup")
            if !manager.fileExists(atPath: backup.path) {
                try previous.write(to: backup, options: .withoutOverwriting)
                try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
            }
            guard try Data(contentsOf: url) == previous else { throw CocoaError(.fileWriteFileExists) }
        }
        try data.write(to: url, options: previous == nil ? .withoutOverwriting : .atomic)
        try manager.setAttributes([.posixPermissions: existingMode ?? 0o600], ofItemAtPath: url.path)
    }

    public static func quote(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
