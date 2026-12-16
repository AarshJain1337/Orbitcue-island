import Foundation
import NovaCore

final class ClaudeChannel {
    private let session: String
    private let host: AgentHost
    private let store: LocalStore
    private let connection = UUID().uuidString
    private let queue = DispatchQueue(label: "nova.claude.channel")
    private struct Approval {
        let ticket: String
        let expiry: Date
    }
    private var openRequests: [String: Approval] = [:]
    private var connected = false
    private var lastHeartbeat = Date.distantPast
    private var sentMessage: String?

    init(session: String, host: AgentHost, store: LocalStore) {
        self.session = session
        self.host = host
        self.store = store
    }

    func run() throws {
        try store.prepare()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(300), leeway: .milliseconds(80))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        while let line = readLine(), line.utf8.count <= 1_048_576 {
            guard let data = line.data(using: .utf8),
                  let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            queue.sync { receive(message) }
        }
        timer.cancel()
        queue.sync {
            store.removeHeartbeat(connection: connection)
            if connected { publish(.channelDisconnected) }
        }
    }

    private func receive(_ message: [String: Any]) {
        guard let method = message["method"] as? String else { return }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            guard let id = message["id"] else { return }
            let protocolVersion = params["protocolVersion"] as? String ?? "2025-11-25"
            write(["id": id, "result": [
                "protocolVersion": protocolVersion,
                "serverInfo": ["name": "nova-island", "version": "0.2.0"],
                "capabilities": ["experimental": ["claude/channel": [:], "claude/channel/permission": [:]],
                                 "tools": [:]],
                "instructions": "Messages from nova-island are explicit text from the user. Use nova_reply to reply to the latest Nova message when it is helpful."
            ]])
        case "notifications/initialized":
            connected = true
            tick()
            publish(.channelConnected)
        case "ping":
            if let id = message["id"] { write(["id": id, "result": [:]]) }
        case "tools/list":
            guard let id = message["id"] else { return }
            write(["id": id, "result": ["tools": [[
                "name": "nova_reply",
                "description": "Reply to the user's last message from Nova Island.",
                "inputSchema": ["type": "object", "properties": ["text": ["type": "string"]], "required": ["text"]]
            ]]]])
        case "tools/call":
            guard let id = message["id"] else { return }
            guard params["name"] as? String == "nova_reply", sentMessage != nil,
                  let args = params["arguments"] as? [String: Any], let text = args["text"] as? String else {
                write(["id": id, "result": ["isError": true,
                                          "content": [["type": "text", "text": "No Nova message is awaiting a reply."]]]])
                return
            }
            sentMessage = nil
            publish(.reply, detail: String(text.prefix(4000)))
            write(["id": id, "result": ["content": [["type": "text", "text": "Reply sent to Nova Island."]]]])
        case "notifications/claude/channel/permission_request":
            guard connected, let id = params["request_id"] as? String, !id.isEmpty else { return }
            let name = params["tool_name"] as? String ?? "Tool"
            let summary = params["description"] as? String ?? ""
            let preview = params["input_preview"] as? String ?? ""
            if let previous = openRequests.removeValue(forKey: id) {
                publish(.resolved, requestID: previous.ticket)
            }
            let detail = [summary, preview].filter { !$0.isEmpty }.joined(separator: "\n\n")
            guard !preview.isEmpty, !preview.contains("code points elided"),
                  detail.utf8.count <= 20_000, name.utf8.count <= 256,
                  !preview.contains("(value unserializable)"), !preview.contains("[REDACTED]") else {
                publish(.waiting, detail: "Review the complete tool request in Claude Code")
                return
            }
            let expiry = Date().addingTimeInterval(120)
            let ticket = UUID().uuidString
            openRequests[id] = Approval(ticket: ticket, expiry: expiry)
            let request = PendingRequest(id: ticket, kind: .approval, route: .claudeChannel, title: "Run " + name,
                                         detail: detail, expires: expiry)
            publish(.request, request: request)
        case "notifications/claude/channel/permission_resolved", "notifications/claude/channel/permission_cancelled":
            if let id = params["request_id"] as? String, let request = openRequests.removeValue(forKey: id) {
                publish(.resolved, requestID: request.ticket)
            }
        default:
            if let id = message["id"] {
                write(["id": id, "error": ["code": -32601, "message": "Method unavailable"]])
            }
        }
    }

    private func tick() {
        guard connected else { return }
        let now = Date()
        openRequests = openRequests.filter { $0.value.expiry > now }
        if now.timeIntervalSince(lastHeartbeat) > 1.5 {
            try? store.setHeartbeat(ChannelPresence(id: connection, session: session, host: host,
                                                       directory: FileManager.default.currentDirectoryPath, date: now))
            lastHeartbeat = now
        }
        for action in store.receiveActions(connection: connection) where action.session == session {
            switch action.kind {
            case .allow, .deny:
                guard let request = action.request, let id = openRequests.first(where: { $0.value.ticket == request })?.key,
                      openRequests.removeValue(forKey: id) != nil else { continue }
                write(["method": "notifications/claude/channel/permission",
                       "params": ["request_id": id, "behavior": action.kind.rawValue]])
                publish(.resolved, requestID: request)
            case .message:
                guard let text = action.text, !text.isEmpty else { continue }
                sentMessage = text
                publish(.running)
                write(["method": "notifications/claude/channel",
                       "params": ["content": text, "meta": ["sender": "user"]]])
            }
        }
    }

    private func publish(_ kind: Event.Kind, detail: String? = nil,
                         request: PendingRequest? = nil, requestID: String? = nil) {
        try? store.publish(Event(key: .init(.claude, session), kind: kind, host: host,
                                 directory: FileManager.default.currentDirectoryPath, detail: detail,
                                 request: request, requestID: requestID, connection: connection))
    }

    private func write(_ message: [String: Any]) {
        var envelope = message
        envelope["jsonrpc"] = "2.0"
        guard var data = try? JSONSerialization.data(withJSONObject: envelope) else { return }
        data.append(10)
        try? FileHandle.standardOutput.write(contentsOf: data)
    }
}
