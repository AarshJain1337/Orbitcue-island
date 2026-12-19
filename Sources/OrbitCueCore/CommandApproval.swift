import Foundation

public extension PendingRequest {
    /// This checks the content. The live connection must independently own
    /// the exact, unexpired ticket before it can submit a decision.
    var canAllowOnce: Bool {
        guard kind == .approval, route == .codex || route == .claudeChannel,
              let command, Self.isComplete(command),
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !command.unicodeScalars.contains(where: { $0 != "\n" && $0 != "\t" && Self.isHidden($0) })
        else { return false }
        return [cwd, environmentID].compactMap { $0 }.allSatisfy {
            !$0.isEmpty && $0.utf8.count <= 4096 && !$0.unicodeScalars.contains(where: Self.isHidden)
        }
    }

    /// Show untrusted prose as a single quote. Never use this for the actual
    /// command, which is shown verbatim or deferred to the provider.
    var agentExplanation: String {
        detail.unicodeScalars.map { Self.isHidden($0) ? " " : String($0) }.joined()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isDefaultIgnorableCodePoint || CharacterSet.controlCharacters.contains(scalar)
            || CharacterSet.newlines.contains(scalar)
    }

    private static func isComplete(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 20_000 && !text.contains("code points elided")
            && !text.contains("(value unserializable)") && !text.contains("[REDACTED]")
            && !text.contains("[truncated]") && !text.hasSuffix("…")
    }

    /// Claude's permission channel sends JSON-shaped text, not a typed tool
    /// argument. Only accept an intact Bash argument object with one command.
    package static func claudeBashCommand(tool: String, preview: String) -> String? {
        guard tool == "Bash", isComplete(preview),
              let input = try? JSONSerialization.jsonObject(with: Data(preview.utf8)) as? [String: Any],
              let command = input["command"] as? String, isComplete(command),
              input.keys.allSatisfy(["command", "description", "timeout", "run_in_background", "dangerouslyDisableSandbox"].contains),
              input["dangerouslyDisableSandbox"] == nil || input["dangerouslyDisableSandbox"] as? Bool == false
        else { return nil }

        // Foundation silently coalesces duplicate JSON keys. A flat tool
        // object must have exactly one unquoted colon per decoded member.
        var quoted = false, escaped = false, separators = 0
        for byte in preview.utf8 {
            if escaped { escaped = false }
            else if quoted && byte == 92 { escaped = true }
            else if byte == 34 { quoted.toggle() }
            else if !quoted && byte == 58 { separators += 1 }
        }
        guard separators == input.count else { return nil }
        return command
    }
}
