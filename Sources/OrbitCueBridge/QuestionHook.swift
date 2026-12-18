import Foundation
import OrbitCueCore

/// A short-lived AskUserQuestion PreToolUse handler. No other tool can be
/// authorized by this path. Empty stdout hands control back to Claude Code.
enum QuestionHook {
    static func run(_ payload: [String: Any], store: LocalStore, host: AgentHost?) {
        guard payload["tool_name"] as? String == "AskUserQuestion",
              payload["cursor_version"] == nil,
              let session = payload["session_id"] as? String, !session.isEmpty,
              let cwd = payload["cwd"] as? String, cwd.hasPrefix("/"),
              !store.projectFilter().excludes(cwd), store.hasQuestionReceiver(),
              let input = payload["tool_input"] as? [String: Any], input["answers"] == nil,
              let raw = input["questions"] as? [[String: Any]], (1...4).contains(raw.count)
        else { return }

        var questions: [Question] = []
        for (index, item) in raw.enumerated() {
            guard item["isSecret"] as? Bool != true, item["is_secret"] as? Bool != true,
                  item["sensitive"] as? Bool != true, item["secret"] as? Bool != true,
                  let text = item["question"] as? String, !text.isEmpty,
                  !questions.contains(where: { $0.title == text }),
                  let options = item["options"] as? [[String: Any]], (1...12).contains(options.count) else { return }
            var labels: [String] = []
            var descriptions: [String: String] = [:]
            for option in options {
                guard let label = option["label"] as? String,
                      !label.isEmpty, !label.contains(Question.separator), !labels.contains(label) else { return }
                labels.append(label)
                descriptions[label] = option["description"] as? String
            }
            let multiple = item["multiSelect"] as? Bool == true
            questions.append(Question(id: String(index), title: text, options: labels, allowsText: !multiple,
                                      multiple: multiple, descriptions: descriptions))
        }

        let key = SessionKey(.claude, session)
        let ticket = UUID().uuidString
        let deadline = Date().addingTimeInterval(110)
        let request = PendingRequest(id: ticket, kind: .questions, route: .claudeQuestion,
                                     title: "Claude has a question", detail: "", questions: questions, expires: deadline)
        do {
            try store.publish(Event(key: key, kind: .request, host: host, directory: cwd, request: request))
        } catch { return }
        defer { try? store.publish(Event(key: key, kind: .resolved, directory: cwd, requestID: ticket)) }

        while Date() < deadline && store.hasQuestionReceiver() && !store.projectFilter().excludes(cwd) {
            for action in store.receiveActions(connection: ticket) where action.session == session && action.request == ticket {
                if action.kind == .handoff { return }
                guard action.kind == .answers, let values = action.answers, values.count == questions.count else { continue }
                var answers = [String: String]()
                for question in questions {
                    guard let value = values[question.id], question.accepts(value) else { return }
                    answers[question.title] = question.formattedAnswer(value)
                }
                var updated = input
                updated["answers"] = answers
                let output: [String: Any] = ["hookSpecificOutput": [
                    "hookEventName": "PreToolUse", "permissionDecision": "allow", "updatedInput": updated
                ] as [String: Any]]
                if let json = try? JSONSerialization.data(withJSONObject: output) {
                    try? FileHandle.standardOutput.write(contentsOf: json + Data([10]))
                }
                return
            }
            Thread.sleep(forTimeInterval: 0.12)
        }
    }
}
