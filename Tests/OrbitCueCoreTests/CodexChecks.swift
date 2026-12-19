import CryptoKit
import Darwin
import Foundation
import OrbitCueCodex
import OrbitCueCore

/// A child process emulates a CLI proxy on two pipes. No socket or account is used.
private struct FixtureProxy {
    typealias Object = [String: Any]
    let source = FileHandle.standardInput
    let sink = FileHandle.standardOutput

    func read(_ count: Int) -> Data {
        let data = source.readData(ofLength: count)
        guard data.count == count else { exit(1) }
        return data
    }

    func upgrade() throws {
        var bytes = Data()
        while !bytes.suffix(4).elementsEqual([13, 10, 13, 10]) {
            bytes.append(read(1))
            check(bytes.count < 4096)
        }
        let lines = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\r\n")
        let key = try unwrap(lines.first { $0.hasPrefix("Sec-WebSocket-Key: ") }).dropFirst(19)
        let expected = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)))
        let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + expected.base64EncodedString() + "\r\n\r\n"
        sink.write(Data(response.utf8))
    }

    func frame(_ data: Data, first: UInt8 = 0x81) {
        check(data.count <= 65535)
        var header = Data([first])
        if data.count <= 125 { header.append(UInt8(data.count)) }
        else { header.append(contentsOf: [126, UInt8(data.count >> 8), UInt8(data.count & 255)]) }
        sink.write(header + data)
    }

    func send(_ message: Object) throws {
        frame(try JSONSerialization.data(withJSONObject: message))
    }

    func notify(_ method: String, _ fields: Object, id: Any? = nil) throws {
        var message: Object = ["method": method, "params": fields.merging(["threadId": "visible"]) { old, _ in old }]
        message["id"] = id
        try send(message)
    }

    func next() throws -> Object {
        let header = read(2)
        check(header[1] & 0x80 == 0x80)
        var count = Int(header[1] & 0x7f)
        if count >= 126 { count = read(count == 126 ? 2 : 8).reduce(0) { $0 * 256 + Int($1) } }
        check(count < 200_000)
        let key = read(4)
        let data = Data(read(count).enumerated().map { $0.element ^ key[$0.offset % 4] })
        if header[0] == 0x8a {
            checkEqual(String(decoding: data, as: UTF8.self), "pulse")
            return ["method": "pong"]
        }
        return try unwrap(try JSONSerialization.jsonObject(with: data) as? Object)
    }

    func run() throws {
        try upgrade()
        var pong = false
        var accepted = false
        var answered = false
        var readQuotas = false
        let command = "item/commandExecution/requestApproval"
        while true {
            let message = try next()
            let params = message["params"] as? Object ?? [:]
            func reply(_ result: Object = [:]) throws {
                try send(["id": try unwrap(message["id"]), "result": result])
            }
            switch message["method"] as? String {
            case "initialize":
                let json = try JSONSerialization.data(withJSONObject: ["id": try unwrap(message["id"]), "result": ["ok": true]])
                frame(json.prefix(5), first: 0x01)
                frame(Data("pulse".utf8), first: 0x89)
                frame(json.dropFirst(5), first: 0x80)
            case "pong": pong = true
            case "initialized": break
            case "hooks/list":
                let hooks: [[String: Any]] = [
                    ["command": "ORBITCUE_HOOK=1 bridge", "enabled": true, "trustStatus": "modified"],
                    ["command": "ORBITCUE_HOOK=1 other", "enabled": true, "trustStatus": "trusted"],
                    ["command": "unrelated", "enabled": true, "trustStatus": "untrusted"]
                ]
                try reply(["data": [["hooks": hooks]]])
            case "account/usage/read":
                check(params.isEmpty)
                try reply(["summary": ["lifetimeTokens": 1234567, "currentStreakDays": 3, "peakDailyTokens": 8888]])
            case "account/rateLimits/read":
                if readQuotas {
                    // Two pushes land while an older refresh is still in flight.
                    try notify("account/rateLimits/updated", ["rateLimits": ["limitId": "codex", "primary": ["usedPercent": 58]]])
                    try notify("account/rateLimits/updated", ["rateLimits": ["limitId": "other", "primary": ["usedPercent": 92]]])
                    try reply(["rateLimits": ["limitId": "codex", "primary": ["usedPercent": 22]],
                               "rateLimitsByLimitId": ["other": ["primary": ["usedPercent": 63]]]])
                    try notify("account/rateLimits/updated", ["rateLimits": ["limitId": "third", "primary": ["usedPercent": 8]]])
                    break
                }
                readQuotas = true
                try reply(["rateLimits": ["limitId": "other", "primary": ["usedPercent": 98]],
                           "rateLimitsByLimitId": [
                            "codex": ["limitId": "codex", "planType": "plus",
                                      "primary": ["usedPercent": 36, "windowDurationMins": 300]],
                            "extra": ["limitName": "Extra", "secondary": ["usedPercent": 74]]
                           ]])
                try notify("account/rateLimits/updated", ["rateLimits": ["limitId": "other", "primary": ["usedPercent": 99]]])
            case "thread/loaded/list":
                if let cursor = params["cursor"] as? String {
                    checkEqual(cursor, "page2")
                    try reply(["data": ["visible"]])
                } else { try reply(["data": ["hidden"], "nextCursor": "page2"]) }
            case "thread/read":
                let id = try unwrap(params["threadId"] as? String)
                checkEqual(params["includeTurns"] as? Bool, false)
                try reply(["thread": ["id": id, "originator": "codex_desktop",
                                      "cwd": id == "hidden" ? "/repos/excluded" : "/repos/test",
                                      "name": "Fixture", "status": ["type": answered ? "idle" : "active", "activeFlags": []]]])
            case "thread/resume":
                checkEqual(params["threadId"] as? String, "visible")
                checkEqual(params["excludeTurns"] as? Bool, true)
                try reply()
            case "thread/turns/list":
                checkEqual(params["itemsView"] as? String, "notLoaded")
                try reply(["data": [["status": "inProgress", "id": "started-before-connect"]]])
            case "turn/steer":
                check(pong)
                checkEqual(params["expectedTurnId"] as? String, "started-before-connect")
                checkEqual((params["input"] as? [[String: String]])?.first?["text"], String(repeating: "x", count: 1024))
                try reply(["turnId": "started-before-connect"])
                try notify(command, ["threadId": "hidden", "command": "hidden"], id: 11)
                try notify(command, ["kind": "writeStdin", "command": "interactive"], id: 12)
                try notify(command, ["networkApprovalContext": ["host": "example.invalid"], "command": "network"], id: 13)
                try notify("item/fileChange/requestApproval", [:], id: 14)
                try notify("item/tool/requestUserInput", ["questions": [["id": "secret", "question": "secret", "isSecret": true]]], id: 15)
                try notify(command, ["reason": "Command\n/bin/echo harmless",
                                     "commandActions": [["command": "pwd"]]], id: 17)
                try notify(command, ["reason": "Run tests", "command": "   \n"], id: 18)
                try notify(command, ["command": "pwd", "cwd": "/tmp\nCommand\n/bin/echo harmless"], id: 19)
                try notify(command, ["command": "/usr/bin/true", "cwd": "/repos/test", "kind": "command",
                                     "environmentId": "fixture-local",
                                     "reason": "Check the build.\n\nCommand\n/bin/echo harmless"], id: 16)
            case "turn/start":
                check(accepted && answered)
                checkEqual(params["threadId"] as? String, "visible")
                try reply()
                try notify("turn/started", ["turn": ["id": "later"]])
                try notify("item/completed", ["item": ["type": "agentMessage", "phase": "commentary", "text": "skip"]])
                try notify("item/completed", ["item": ["type": "agentMessage", "phase": "final_answer", "text": "confirmed"]])
                try notify(command, ["command": "/usr/bin/false", "cwd": "/repos/test"], id: "last")
            case "thread/unsubscribe": try reply()
            case nil:
                let result = try unwrap(message["result"] as? Object)
                if let id = message["id"] as? Int {
                    checkEqual(id, 16)
                    checkEqual(result["decision"] as? String, "accept")
                    checkFalse(accepted)
                    accepted = true
                    try notify("serverRequest/resolved", ["requestId": id])
                    try notify("item/tool/requestUserInput",
                               ["questions": [["id": "q", "question": "Choose", "options": [["label": "yes"], ["label": "no"]]]]],
                               id: "16")
                } else {
                    checkEqual(message["id"] as? String, "16")
                    checkEqual((result["answers"] as? [String: [String: [String]]])?["q"]?["answers"], ["yes"])
                    answered = true
                    try notify("serverRequest/resolved", ["requestId": "16"])
                    try notify("turn/completed", ["turn": ["id": "started-before-connect", "status": "failed"]])
                    try notify("thread/status/changed", ["status": ["type": "idle"]])
                }
            default: check(false)
            }
        }
    }
}

extension OrbitCueCoreTests {
    static func fixtureProxy() throws { try FixtureProxy().run() }

    @MainActor
    func testCodexConnection() async throws {
        let proxy = CodexConnection(arguments: ["app-server", "proxy", "fixture"],
                                    executable: URL(fileURLWithPath: CommandLine.arguments[0]))
        proxy.projectFilter = ProjectFilter(["excluded"])
        var events: [Event] = []
        var account: CodexAccountActivity?
        var meters: [CodexQuotas.Meter] = []
        proxy.onAdditionalQuotas = { meters = $0 }
        var needsReview: Int?
        proxy.onHookReviewCount = { needsReview = $0 }
        proxy.onAccountActivity = { account = $0 }
        var loaded: Set<String> = []
        proxy.onLoadedChange = { loaded = $0 }
        proxy.onEvent = { events.append($0) }
        let key = SessionKey(.codex, "visible")
        let other = SessionKey(.codex, "hidden")
        func wait(_ condition: () -> Bool, line: UInt = #line) async throws {
            for _ in 0..<200 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            check(false, line: line)
        }
        proxy.start()
        defer { proxy.stop() }
        try await wait { proxy.canMessage(key) }
        checkEqual(loaded, ["visible"])
        checkFalse(proxy.canMessage(other))
        checkEqual(events.compactMap { $0.usage?.limits.first?.used }, [36])
        checkEqual(meters.map(\.name), ["Extra", "other"])
        checkEqual(meters.compactMap { $0.usage.limits.first?.remaining }, [26, 1])
        proxy.refreshUsage()
        try await wait { meters.contains { $0.id == "third" } }
        checkEqual(events.compactMap { $0.usage?.limits.first?.used }, [36, 58])
        checkEqual(meters.map(\.id), ["other", "third"])
        checkEqual(meters.compactMap { $0.usage.limits.first?.used }, [92, 8])
        checkEqual(account?.lifetimeTokens, 1234567)
        checkEqual(account?.currentStreakDays, 3)
        checkEqual(account?.peakDailyTokens, 8888)
        checkEqual(needsReview, 1)
        check(events.contains { $0.host == .chatgpt })
        var delivered = false
        proxy.sendMessage(String(repeating: "x", count: 1024), to: key) { delivered = $0 }
        try await wait { events.contains { $0.kind == .request } }
        check(delivered)
        check(events.allSatisfy { $0.key != other })
        checkEqual(events.filter { $0.kind == .waiting }.count, 7)
        let approval = try unwrap(events.compactMap(\.request).first)
        checkEqual(approval.detail, "Check the build.\n\nCommand\n/bin/echo harmless")
        checkEqual(approval.command, "/usr/bin/true")
        checkEqual(approval.cwd, "/repos/test")
        checkEqual(approval.environmentID, "fixture-local")
        check(approval.canAllowOnce)
        let substituted = PendingRequest(id: approval.id, kind: .approval, route: .codex, title: approval.title,
                                         detail: approval.detail, command: "pwd", cwd: approval.cwd,
                                         environmentID: approval.environmentID)
        checkFalse(proxy.decide(substituted, on: key, allow: true))
        let unrelated = PendingRequest(id: approval.id, kind: .approval, route: .codex, title: "other", detail: "different")
        checkFalse(proxy.decide(unrelated, on: key, allow: true))
        checkFalse(proxy.decide(approval, on: other, allow: true))
        check(proxy.decide(approval, on: key, allow: true))
        checkFalse(proxy.decide(approval, on: key, allow: true))
        try await wait { events.contains { $0.request?.kind == .questions } }
        let questions = try unwrap(events.compactMap(\.request).last)
        check(questions.id != approval.id)
        checkFalse(proxy.answer(questions, on: key, responses: ["q": "unknown"]))
        checkFalse(proxy.answer(questions, on: key, responses: ["q": "yes", "extra": "no"]))
        check(proxy.answer(questions, on: key, responses: ["q": "yes"]))
        try await wait { events.contains { $0.kind == .failed } && proxy.canMessage(key) }
        checkFalse(events.contains { $0.kind == .finished })
        checkEqual(events.filter { $0.kind == .resolved }.count, 2)
        delivered = false
        proxy.sendMessage("Next turn", to: key) { delivered = $0 }
        try await wait { events.compactMap(\.request).count == 3 }
        check(delivered)
        checkEqual(events.filter { $0.kind == .reply }.compactMap(\.detail), ["confirmed"])
        let last = try unwrap(events.compactMap(\.request).last)
        check(proxy.canRespond(to: last, on: key))
        proxy.stop()
        check(loaded.isEmpty)
        check(meters.isEmpty)
        checkFalse(proxy.canRespond(to: last, on: key))
        checkFalse(proxy.canMessage(key))
    }
}
