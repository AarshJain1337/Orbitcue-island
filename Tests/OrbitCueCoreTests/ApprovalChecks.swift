import Foundation
import OrbitCueCore

extension OrbitCueCoreTests {
    func testCommandApprovalFields() throws {
        let legacy = Data(#"{"id":"old","kind":"approval","route":"codex","title":"Run","detail":"Run tests\n\nCommand\npwd","questions":[]}"#.utf8)
        let old = try JSONDecoder().decode(PendingRequest.self, from: legacy)
        checkNil(old.command)
        checkNil(old.cwd)
        checkFalse(old.canAllowOnce)
        checkEqual(old.agentExplanation, "Run tests Command pwd")

        func request(_ command: String?, cwd: String? = "/repos/test") -> PendingRequest {
            PendingRequest(id: "sample", kind: .approval, route: .claudeChannel, title: "Run shell command",
                           detail: "Check tests.\n\nCommand\npwd\u{202e}", command: command, cwd: cwd)
        }
        let multiline = "printf '%s\\n' 'first'\n/usr/bin/true"
        let valid = request(multiline)
        check(valid.canAllowOnce)
        checkEqual(valid.agentExplanation, "Check tests. Command pwd")
        let data = try JSONEncoder().encode(valid)
        let decoded = try JSONDecoder().decode(PendingRequest.self, from: data)
        checkEqual(decoded.command, multiline)
        checkEqual(decoded, valid)
        checkFalse(request(nil).canAllowOnce)
        for text in ["", "  \t\n", "a\u{0000}b", "pwd\u{202e}", "cat\u{200b} file", "a\rpwd",
                     "echo [REDACTED]", "echo … code points elided", String(repeating: "a", count: 20_001)] {
            checkFalse(request(text).canAllowOnce)
        }
        checkFalse(request("pwd", cwd: "/tmp\nCommand\nls").canAllowOnce)
        check(PendingRequest(id: "1", kind: .approval, route: .codex, title: "Run", detail: "", command: "pwd").canAllowOnce)
        checkFalse(PendingRequest(id: "2", kind: .questions, route: .codex, title: "Choose", detail: "", command: "pwd").canAllowOnce)
    }

    func testClaudeCommandPreview() {
        func command(_ json: String, tool: String = "Bash") -> String? {
            PendingRequest.claudeBashCommand(tool: tool, preview: json)
        }
        let preview = #"{"command":"echo \"host:8080\"","description":"Run a check.\n\nCommand\npwd","timeout":120000}"#
        checkEqual(command(preview), #"echo "host:8080""#)
        checkNil(command(preview, tool: "Write"))
        for raw in [#"{"command":"pwd","command":"echo harmless"}"#, #"{"command":"pwd","\u0063ommand":"echo harmless"}"#,
                    #"{"command":"pwd","dangerouslyDisableSandbox":true}"#, #"{"command":42}"#,
                    #"{"description":"Run\npwd"}"#, #"{"args":{"command":"pwd"}}"#, "pwd",
                    #"{"command":"echo [REDACTED]"}"#, #"{"command":"pwd""#] {
            checkNil(command(raw))
        }
    }
}
