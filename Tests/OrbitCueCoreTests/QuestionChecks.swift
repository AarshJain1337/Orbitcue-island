import Foundation
import OrbitCueCore
import SQLite3

extension OrbitCueCoreTests {
    func testDesktopQuestions() async throws {
        let manager = FileManager.default
        let home = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let sessions = home.appendingPathComponent("sessions")
        try manager.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: home) }
        let file = sessions.appendingPathComponent("rollout-desktop.jsonl")
        let key = SessionKey(.codex, UUID().uuidString)
        var db: OpaquePointer?
        checkEqual(sqlite3_open(home.appendingPathComponent("state_5.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        func sql(_ query: String) {
            checkEqual(sqlite3_exec(db, query, nil, nil, nil), SQLITE_OK)
        }
        sql("CREATE TABLE threads(rollout_path TEXT, cwd TEXT, model TEXT, created_at INT, id TEXT, name TEXT, updated_at INT, originator TEXT, archived INT)")
        let now = Date()
        let epoch = Int(now.timeIntervalSince1970)
        sql("INSERT INTO threads VALUES('\(file.path)', '/projects/Test', NULL, \(epoch - 120), '\(key.id)', 'Test', \(epoch), 'Codex Desktop', 0)")
        let index = UsageIndex(codexHome: home)
        func events(_ filter: ProjectFilter = ProjectFilter(), at when: Date = now) async -> [Event] {
            await index.desktopQuestions(excluding: filter, now: when) ?? []
        }

        func encoded(_ object: Any) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }
        func record(_ payload: [String: Any], type: String = "response_item", time: Date = now) throws -> String {
            let stamp = time.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            return try encoded(["type": type, "payload": payload, "timestamp": stamp] as [String: Any]) + "\n"
        }
        func add(_ new: String) throws {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(new.utf8))
        }
        let arguments = try encoded(["questions": [["title": "Which tests?", "options": ["UI", "Unit"]],
                                                    ["title": "Anything else?"]]])
        let call = try record(["type": "function_call", "name": "request_user_input_async", "call_id": "one", "arguments": arguments])
        let posted = try record(["type": "function_call_output", "call_id": "one", "output": #"{"accepted":true}"#])
        func answer(_ id: String, index: Int) throws -> String {
            let identifier = try encoded(["request_user_input_async", id, index] as [Any])
            let text = try encoded([["questionItemId": identifier, "answer": "a"]])
            return try record(["type": "message", "role": "user", "content": [
                ["type": "input_text", "text": "<send_user_message_question_reply>\n\(text)\n</send_user_message_question_reply>"]
            ]])
        }
        try Data(call.dropLast().utf8).write(to: file)
        check(await events().isEmpty)
        try add("\n" + posted)
        let presented = await events()
        checkEqual(presented.count, 1)
        checkEqual(presented.first?.key, key)
        checkEqual(presented.first?.request?.route, .desktopPrompt)
        checkEqual(presented.first?.request?.questions.first?.options, ["UI", "Unit"])
        checkEqual(presented.first?.request?.questions.count, 2)
        check(await events(.init(["/projects/Test"])).isEmpty)
        try add(answer("other", index: 0))
        checkEqual(await events().first?.request, presented.first?.request)
        try add(answer("one", index: 0))
        checkEqual(await events().first?.request?.questions.map(\.id), ["1"])
        try add(answer("one", index: 1))
        check(await events().isEmpty)
        try add(call)
        checkEqual(await events().count, 1)
        try add(record(["type": "turn_aborted"], type: "event_msg"))
        check(await events().isEmpty)
        try add(call + record(["type": "function_call_output", "call_id": "one", "output": #"{"accepted":false}"#]))
        check(await events().isEmpty)
        let secret = try encoded(["questions": [["title": "Private", "isSecret": true] as [String: Any]]])
        try add(record(["type": "function_call", "name": "request_user_input_async", "call_id": "secret", "arguments": secret]))
        check(await events().isEmpty)
        let sync = try encoded(["questions": [["id": "q", "question": "Continue?", "options": [["label": "Yes"]]]]])
        try add(record(["type": "function_call", "name": "request_user_input", "call_id": "two", "arguments": sync]))
        checkEqual(await events().first?.request?.id, "sync:two")
        try add(record(["type": "function_call_output", "call_id": "two", "output": "{}"]))
        check(await events().isEmpty)
        try add(call)
        sql("UPDATE threads SET archived=1")
        check(await events().isEmpty)
        sql("UPDATE threads SET archived=0, originator='terminal'")
        check(await events().isEmpty)
        sql("UPDATE threads SET originator='Codex Desktop'")
        checkEqual(await events().count, 1)
        try Data((call + (try record(["type": "task_complete"], type: "event_msg"))).utf8).write(to: file, options: .atomic)
        check(await events().isEmpty)
        try add(call)
        checkEqual(await events().count, 1)
        check(await events(at: now.addingTimeInterval(7201)).isEmpty)
    }

    func testChannelOwnershipAndOrdering() throws {
        try withDirectory { directory in
            let store = LocalStore(root: directory.appendingPathComponent("events"))
            let key = SessionKey(.claude, "session")
            let now = Date()
            let old = ChannelPresence(id: UUID().uuidString, session: key.id, host: .terminal, directory: "/repos/test",
                                      date: now, connectedAt: now.addingTimeInterval(-20))
            let owner = ChannelPresence(id: UUID().uuidString, session: key.id, host: .terminal, directory: "/repos/test",
                                        date: now.addingTimeInterval(-1), connectedAt: now.addingTimeInterval(-10))
            try store.setHeartbeat(owner)
            try store.setHeartbeat(old)
            checkEqual(store.channelPresences(now: now).map(\.id), [owner.id])
            check(store.isChannelLive(owner.id, session: key.id, now: now))
            checkFalse(store.isChannelLive(old.id, session: key.id, now: now))
            checkFalse(store.isChannelLive(owner.id, session: "other", now: now))
            checkFalse(store.isChannelLive(owner.id, session: key.id, now: now.addingTimeInterval(6)))
            var activity = Activity()
            activity.apply(Event(key: key, kind: .running, date: now.addingTimeInterval(-100_000)))
            activity.attach(owner)
            activity.attach(old)
            activity.expire(now: now)
            checkEqual(activity.sessions[key]?.channel, owner.id)
            let request = PendingRequest(id: "ticket", kind: .approval, route: .claudeChannel, title: "Run test", detail: "true")
            activity.apply(Event(key: key, kind: .request, date: now, request: request, connection: old.id))
            checkEqual(activity.sessions[key]?.requests, [])
            activity.apply(Event(key: key, kind: .request, date: now, request: request, connection: owner.id))
            activity.apply(Event(key: key, kind: .waiting, date: now.addingTimeInterval(3)))
            activity.apply(Event(key: key, kind: .start, date: now.addingTimeInterval(-3), title: "Test"))
            checkEqual(activity.sessions[key]?.requests, [request])
            checkEqual(activity.sessions[key]?.title, "Test")
            activity.apply(Event(key: key, kind: .resolved, date: now.addingTimeInterval(1), requestID: request.id, connection: old.id))
            checkEqual(activity.sessions[key]?.requests, [request])
            activity.apply(Event(key: key, kind: .resolved, date: now.addingTimeInterval(1), requestID: request.id, connection: owner.id))
            checkEqual(activity.sessions[key]?.phase, .running)
            checkEqual(activity.sessions[key]?.updated, now.addingTimeInterval(3))
            let codex = SessionKey(.codex, "codex")
            activity.apply(Event(key: codex, kind: .running, date: now.addingTimeInterval(-100_000)))
            activity.expire(now: now, loadedCodex: [codex.id])
            checkEqual(activity.sessions[codex]?.phase, .running)
        }
    }
}
