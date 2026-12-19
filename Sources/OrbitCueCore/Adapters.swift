import Foundation

public enum Adapters {
    public static func hook(provider: Provider, event name: String, input: [String: Any],
                            environment: [String: String], detectedHost: AgentHost? = nil) -> Event? {
        if provider == .claude, input["cursor_version"] != nil { return nil }
        if provider == .copilot, input["agent_id"] != nil || input["agentId"] != nil { return nil }
        let name = name.lowercased().replacingOccurrences(of: "_", with: "")
        let directory = string(input, ["cwd", "workspaceRoot", "workspace_dir"])
            ?? (input["workspace_roots"] as? [String])?.first
            ?? (input["workspaceRoots"] as? [String])?.first
            ?? (input["workspacePaths"] as? [String])?.first
        let session = string(input, ["session_id", "sessionId", "conversation_id", "conversationId",
                                     "thread_id", "threadId"])
        guard let session, session != "empty-state-draft" else { return nil }
        if provider == .antigravity, let root = input["rootConversationId"] as? String, root != session { return nil }
        let host = hostFor(provider, input: input, environment: environment, detectedHost: detectedHost)
        var detail: String?
        let kind: Event.Kind
        switch name {
        case "sessionstart": kind = .start
        case "userpromptsubmit", "userpromptsubmitted", "beforesubmitprompt", "preinvocation", "pretooluse":
            kind = .running
        case "stopfailure":
            kind = .failed
            // Never forward error_details or the rendered reply. They may
            // include account, provider and request information.
            switch input["error"] as? String {
            case "rate_limit": detail = "Usage limit reached"
            case "authentication_failed": detail = "Check sign-in in Claude Code"
            case "server_error": detail = "Claude service error"
            default: detail = "Turn failed"
            }
        case "stop", "agentstop":
            if input["fullyIdle"] as? Bool == false { return nil }
            if let error = input["error"] as? String, !error.isEmpty {
                kind = .failed
                break
            }
            switch (input["status"] as? String)?.lowercased() {
            case "error", "failed": kind = .failed
            case "aborted", "interrupted", "cancelled", "canceled": kind = .interrupted
            default: kind = .finished
            }
        case "sessionend": kind = .end
        case "interrupt": kind = .interrupted
        case "permissionrequest":
            kind = .waiting
            if (input["tool_name"] as? String) == "AskUserQuestion" {
                detail = "Claude has a question"
            } else {
                detail = "Approval requested"
            }
        case "notification":
            guard let type = string(input, ["notification_type", "notificationType"]),
                  ["permission_prompt", "elicitation_dialog"].contains(type) else { return nil }
            kind = .waiting
            detail = type == "permission_prompt" ? "Approval requested" : "Input requested"
        case "posttooluse", "posttoolusefailure":
            kind = .running
        case "posttoolbatch", "elicitationresult":
            kind = .nativeResolution
        default: return nil
        }
        return Event(key: SessionKey(provider, session), kind: kind, host: host, directory: directory,
                     title: string(input, ["session_name", "sessionName", "title"]), detail: detail,
                     work: WorkUpdate.hook(name, input: input, directory: directory))
    }

    public static func claudeStatus(_ input: [String: Any], receivedAt: Date = Date()) -> Event? {
        guard let session = input["session_id"] as? String else { return nil }
        let rateLimits = input["rate_limits"] as? [String: Any] ?? [:]
        // The standard status line does not guarantee a sample timestamp.
        // Prefer an explicit observation time when a client supplies one.
        let stamp = date(rateLimits["updated_at"] ?? rateLimits["timestamp"] ?? input["timestamp"]) ?? receivedAt
        guard stamp <= receivedAt.addingTimeInterval(60) else { return nil }
        let limits = [("five_hour", "5-hour window"), ("seven_day", "Weekly window")].compactMap { key, label -> Limit? in
            guard let data = rateLimits[key] as? [String: Any],
                  let used = number(data["used_percentage"]) else { return nil }
            let observed = date(data["updated_at"] ?? data["timestamp"]) ?? stamp
            guard observed <= receivedAt.addingTimeInterval(60) else { return nil }
            return Limit(label: label, used: used, reset: date(data["resets_at"]), sampledAt: observed)
        }
        let cost = (input["cost"] as? [String: Any])?["total_cost_usd"] as? Double
        let context = input["context_window"] as? [String: Any]
        let tokens = sum(context?["total_input_tokens"] as? Int, context?["total_output_tokens"] as? Int)
        let workspace = input["workspace"] as? [String: Any]
        return Event(key: .init(.claude, session), kind: .usage, date: receivedAt,
                     directory: workspace?["project_dir"] as? String ?? input["cwd"] as? String,
                     usage: Usage(limits: limits, tokens: tokens, estimatedCost: cost,
                                  date: limits.compactMap(\.sampledAt).max() ?? stamp))
    }

    public static func codexLimits(_ value: [String: Any]) -> [Limit] {
        let data = value["rateLimits"] as? [String: Any] ?? value
        return ["primary", "secondary"].compactMap { key in
            guard let window = data[key] as? [String: Any],
                  let used = ((window["usedPercent"] ?? window["used_percent"]) as? NSNumber)?.doubleValue,
                  used.isFinite else { return nil }
            let label: String
            switch (window["windowDurationMins"] ?? window["window_minutes"]) as? Int {
            case 300: label = "5-hour window"
            case 10080: label = "Weekly window"
            case let minutes? where minutes > 0:
                label = minutes.isMultiple(of: 60) ? "\(minutes / 60)-hour window" : "\(minutes)-minute window"
            default: label = key == "primary" ? "Primary window" : "Secondary window"
            }
            return Limit(label: label, used: used, reset: date(window["resetsAt"] ?? window["resets_at"]))
        }
    }

    public static func hostFor(_ provider: Provider, input: [String: Any], environment: [String: String],
                               detectedHost: AgentHost? = nil) -> AgentHost? {
        if let name = environment["ORBITCUE_HOST"], let host = AgentHost(rawValue: name) { return host }
        let source = [environment["TERM_PROGRAM"], environment["CLAUDE_CODE_ENTRYPOINT"],
                      environment["__CFBundleIdentifier"], environment["CODEX_INTERNAL_ORIGINATOR_OVERRIDE"],
                      string(input, ["client", "source", "originator", "appDataDir", "transcriptPath"])]
            .compactMap { $0 }.joined(separator: " ").lowercased()
        if source.contains("superset") || environment.keys.contains(where: { $0.hasPrefix("SUPERSET_") }) { return .superset }
        if detectedHost == .superset { return .superset }
        if provider == .cursor || detectedHost == .cursor { return .cursor }
        if provider == .antigravity { return .antigravity }
        if source.contains("claude-desktop") || source.contains("claudefordesktop") { return .claudeDesktop }
        if provider == .codex, codexDesktopSource(source) { return .chatgpt }
        if source.contains("vscode") || provider == .copilot { return .vscode }
        if source.contains("iterm") { return .iterm }
        if source.contains("ghostty") { return .ghostty }
        if source.contains("warp") { return .warp }
        if source.contains("apple_terminal") { return .terminal }
        if provider != .codex && detectedHost == .chatgpt { return .terminal }
        return detectedHost ?? .terminal
    }

    public static func codexDesktopSource(_ source: String) -> Bool {
        let hint = source.lowercased()
        return ["codex_desktop", "codex desktop", "codex app", "com.openai.codex", "com.openai.chat"]
            .contains(where: hint.contains)
    }

    public static func string(_ value: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            if let text = value[key] as? String, !text.isEmpty {
                return String(text.prefix(key.lowercased().contains("dir") || key == "cwd" ? 4096 : 512))
            }
        }
        return nil
    }

    static func number(_ value: Any?) -> Double? {
        if let numeric = value as? NSNumber, CFGetTypeID(numeric) != CFBooleanGetTypeID(),
           numeric.doubleValue.isFinite { return numeric.doubleValue }
        if let text = value as? String, let numeric = Double(text), numeric.isFinite { return numeric }
        return nil
    }

    static func date(_ value: Any?) -> Date? {
        if let epoch = number(value) {
            let seconds = epoch >= 100_000_000_000 ? epoch / 1000 : epoch
            guard seconds > 0, seconds < 32_503_680_000 else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }
        guard let text = value as? String else { return nil }
        return (try? Date(text, strategy: .iso8601)) ??
               (try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true)))
    }

    private static func sum(_ left: Int?, _ right: Int?) -> Int? {
        guard let left, let right else { return nil }
        let sum = left.addingReportingOverflow(right)
        return sum.overflow ? nil : sum.partialValue
    }
}
