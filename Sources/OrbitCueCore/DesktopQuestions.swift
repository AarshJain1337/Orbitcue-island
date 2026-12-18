import Foundation

/// Publicly visible question fields in a local Desktop rollout. A tool's
/// immediate "accepted" result acknowledges presentation, not an answer.
struct DesktopQuestions {
    static let lifetime: TimeInterval = 2 * 60 * 60
    private static let maxTail = 4 * 1024 * 1024
    private var offset = 0
    private var calls: [String: (Date, PendingRequest)] = [:]

    mutating func update(file url: URL, size: Int, since: Date, now: Date) -> Bool {
        let start = max(offset, size - Self.maxTail)
        guard size > start else { return true }
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        do {
            try file.seek(toOffset: UInt64(start))
            guard let data = try file.read(upToCount: size - start) else { return false }
            var first = data.startIndex
            if start != offset {
                // Do not resurrect anything when a large gap could contain its resolution.
                calls.removeAll()
                guard let newline = data.firstIndex(of: 10) else { return true }
                first = newline + 1
            }
            while first < data.endIndex, let end = data[first...].firstIndex(of: 10) {
                if end - first <= 196_608 {
                    consume(data[first..<end], since: since, now: now)
                }
                first = end + 1
            }
            offset = start + first
            return true
        } catch { return false }
    }

    mutating func pending(at date: Date) -> [(Date, PendingRequest)] {
        calls = calls.filter { ($0.value.1.expires ?? .distantPast) > date }
        return Array(calls.values)
    }

    private static let markers = ["request_user_input", "send_user_message_question_reply",
                                  "function_call_output", "task_complete", "turn_aborted", "task_started"].map { Data($0.utf8) }

    private mutating func consume(_ line: Data, since: Date, now: Date) {
        guard Self.markers.contains(where: { line.range(of: $0) != nil }),
              let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let stamp = record["timestamp"] as? String,
              let date = (try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
                    ?? (try? Date(stamp, strategy: .iso8601)),
              date >= since && date <= now.addingTimeInterval(60),
              let payload = record["payload"] as? [String: Any],
              let kind = payload["type"] as? String else { return }
        if record["type"] as? String == "event_msg" {
            if ["task_complete", "turn_aborted", "task_started"].contains(kind) { calls.removeAll() }
            return
        }
        guard record["type"] as? String == "response_item" else { return }
        if kind == "message", payload["role"] as? String == "user",
           let content = payload["content"] as? [[String: Any]] {
            for item in content where item["type"] as? String == "input_text" {
                if let text = item["text"] as? String { receiveReply(text) }
            }
            return
        }
        guard let id = payload["call_id"] as? String, !id.isEmpty, id.utf8.count <= 256 else { return }
        if kind == "function_call_output" {
            guard let entry = calls[id] else { return }
            if entry.1.id.hasPrefix("async:"), let output = payload["output"] as? String,
               let response = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
               response["accepted"] as? Bool == true { return }
            calls.removeValue(forKey: id)
            return
        }
        guard kind == "function_call", let name = payload["name"] as? String,
              name == "request_user_input_async" || name == "request_user_input",
              let args = payload["arguments"] as? String,
              let object = try? JSONSerialization.jsonObject(with: Data(args.utf8)) as? [String: Any],
              let raw = object["questions"] as? [[String: Any]], (1...8).contains(raw.count) else { return }
        let asyncInput = name == "request_user_input_async"
        var questions = [Question]()
        for (index, item) in raw.enumerated() {
            guard item["is_secret"] as? Bool != true, item["isSecret"] as? Bool != true,
                  item["sensitive"] as? Bool != true, item["secret"] as? Bool != true,
                  let text = item[asyncInput ? "title" : "question"] as? String,
                  !text.isEmpty, text.utf8.count <= 8_000 else { return }
            let choices = item["options"] as? [Any] ?? []
            guard choices.count <= 16 else { return }
            var labels = [String]()
            var descriptions = [String: String]()
            for choice in choices {
                let details = choice as? [String: Any]
                guard let label = (choice as? String) ?? details?["label"] as? String,
                      !label.isEmpty, !labels.contains(label) else { return }
                labels.append(label)
                descriptions[label] = details?["description"] as? String
            }
            questions.append(Question(id: String(index), title: text, options: labels,
                                      allowsText: asyncInput || labels.isEmpty || item["isOther"] as? Bool == true,
                                      descriptions: descriptions))
        }
        let request = PendingRequest(id: (asyncInput ? "async:" : "sync:") + id, kind: .questions,
                                     route: .desktopPrompt, title: "Codex has a question", detail: "",
                                     questions: questions, expires: date.addingTimeInterval(Self.lifetime))
        calls[id] = (date, request)
    }

    private mutating func receiveReply(_ text: String) {
        let open = "<send_user_message_question_reply>"
        let close = "</send_user_message_question_reply>"
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(open), trimmed.hasSuffix(close),
              let replies = try? JSONSerialization.jsonObject(
                with: Data(trimmed.dropFirst(open.count).dropLast(close.count).utf8)
              ) as? [[String: Any]] else { return }
        for reply in replies {
            guard let encoded = reply["questionItemId"] as? String, reply["answer"] is String,
                  let pieces = try? JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [Any],
                  pieces.count == 3, pieces[0] as? String == "request_user_input_async",
                  let id = pieces[1] as? String, let index = pieces[2] as? Int,
                  let (date, request) = calls[id], request.id == "async:" + id else { continue }
            let remaining = request.questions.filter { $0.id != String(index) }
            if remaining.isEmpty {
                calls.removeValue(forKey: id)
            } else if remaining.count < request.questions.count {
                calls[id] = (date, PendingRequest(id: request.id, kind: request.kind, route: request.route,
                                                  title: request.title, detail: request.detail,
                                                  questions: remaining, expires: request.expires))
            }
        }
    }
}
