import Foundation

/// A bounded observation from a provider or a watched command. Raw tool
/// input, source code and full build output are deliberately not Codable.
public struct WorkUpdate: Codable, Equatable {
    public var files: [String]
    public var tests: TestOutcome?
    public var diagnostic: Diagnostic?
    public var summary: String?
    public var newTurn: Bool?
    public var taskLabel: String?

    public init(files: [String] = [], tests: TestOutcome? = nil, diagnostic: Diagnostic? = nil,
                summary: String? = nil, newTurn: Bool = false, taskLabel: String? = nil) {
        self.files = Array(files.filter { !$0.isEmpty && !ProjectPath.sensitive($0) && $0.utf8.count <= 512 }.prefix(48))
        self.tests = tests
        self.diagnostic = diagnostic
        self.summary = summary
        self.newTurn = newTurn ? true : nil
        self.taskLabel = taskLabel
    }
    public static func message(_ text: String?, folder: String) -> WorkUpdate? {
        guard let text, !text.isEmpty else { return nil }
        let safe = PrivateText.redact(String(text.prefix(2000)), folder: folder, limit: 500)
        let line = safe.split(whereSeparator: \.isNewline).first.map { String($0.prefix(240)) } ?? ""
        return line.isEmpty || line == "[redacted]" ? nil : WorkUpdate(summary: line)
    }
    public static func command(_ command: String, output: String, exit: Int?, folder: String,
                               watched: Bool = false) -> WorkUpdate? {
        let tests = TestOutcome.parse(command: command, output: output, exit: exit)
        let bad = (exit ?? 0) != 0
        guard watched || tests != nil || bad else { return nil }
        return WorkUpdate(tests: tests, diagnostic: bad ? Diagnostic(command: command, output: output, folder: folder) : nil,
                          taskLabel: watched ? PrivateText.redact(command, folder: folder, limit: 180) : nil)
    }

    public static func codex(_ item: [String: Any], folder: String) -> WorkUpdate? {
        switch item["type"] as? String {
        case "fileChange":
            guard item["status"] as? String == "completed", let rows = item["changes"] as? [[String: Any]] else { return nil }
            let paths = rows.compactMap { ($0["path"] as? String).flatMap { ProjectPath.relative($0, to: folder) } }
            return paths.isEmpty ? nil : WorkUpdate(files: paths)
        case "agentMessage":
            guard item["phase"] as? String != "commentary" else { return nil }
            return message(item["text"] as? String, folder: folder)
        case "commandExecution":
            guard let input = item["command"] as? String else { return nil }
            let output = item["aggregatedOutput"] as? String ?? ""
            let exit = item["exitCode"] as? Int ?? (item["status"] as? String == "failed" ? 1 : nil)
            return command(input, output: output, exit: exit, folder: folder)
        default: return nil
        }
    }

    public static func hook(_ event: String, input: [String: Any], directory: String?) -> WorkUpdate? {
        guard let folder = directory, folder.hasPrefix("/") else { return nil }
        if event == "stop" { return message(input["last_assistant_message"] as? String, folder: folder) }
        guard event == "posttooluse" || event == "posttoolusefailure",
              let name = (input["tool_name"] as? String)?.lowercased() else { return nil }
        let args = input["tool_input"] as? [String: Any] ?? [:]
        let reply = input["tool_response"] as? [String: Any] ?? [:]
        let failed = event == "posttoolusefailure" || reply["success"] as? Bool == false
        if !failed && ["edit", "write", "multiedit", "notebookedit"].contains(name),
           let path = (args["file_path"] ?? args["notebook_path"]) as? String,
           let relative = ProjectPath.relative(path, to: folder) { return WorkUpdate(files: [relative]) }
        if !failed && name == "apply_patch",
           let patch = (args["input"] ?? args["patch"] ?? input["tool_input"]) as? String {
            let operations = ["*** Update File: ", "*** Add File: ", "*** Delete File: ", "*** Move to: "]
            var paths: [String] = []
            for line in patch.split(whereSeparator: \.isNewline) {
                guard let prefix = operations.first(where: { line.hasPrefix($0) }),
                      let relative = ProjectPath.relative(String(line.dropFirst(prefix.count)), to: folder) else { continue }
                paths.append(relative)
                if paths.count == 48 { break }
            }
            return paths.isEmpty ? nil : WorkUpdate(files: paths)
        }
        guard ["bash", "shell", "exec_command", "shell_command"].contains(name),
              let command = (args["command"] ?? args["cmd"]) as? String else { return nil }
        let raw = input["tool_response"] as? String ?? ""
        let parts = [reply["stdout"], reply["stderr"], reply["output"], input["error"], raw] as [Any?]
        let output = parts.compactMap { $0 as? String }.filter { !$0.isEmpty }.joined(separator: "\n")
        var exit = (reply["exitCode"] ?? reply["exit_code"]) as? Int
        if failed || reply["interrupted"] as? Bool == true { exit = 1 }
        // A successful Claude Bash hook has stdout and stderr but may omit
        // exit_code. Do not infer success from a generic tool completion.
        if exit == nil, name == "bash", reply["interrupted"] as? Bool == false, reply["stdout"] is String {
            exit = 0
        }
        return Self.command(command, output: output, exit: exit, folder: folder)
    }
}

public struct TurnActivity: Equatable {
    public private(set) var files: [String] = []
    public private(set) var tests: TestOutcome?
    public private(set) var diagnostic: Diagnostic?
    public private(set) var summary: String?
    public private(set) var taskLabel: String?
    public private(set) var started: Date?
    public init() {}

    public mutating func begin(_ date: Date) {
        self = TurnActivity()
        started = date
    }

    public mutating func add(_ update: WorkUpdate, directory: String?) {
        if let root = directory {
            for path in update.files where files.count < 150 {
                if let relative = ProjectPath.relative(path, to: root), !ProjectPath.sensitive(relative),
                   !files.contains(relative) { files.append(relative) }
            }
        }
        if let tests = update.tests {
            self.tests = tests
            if tests.success { diagnostic = nil }
        }
        if let issue = update.diagnostic { diagnostic = issue }
        if let summary = update.summary { self.summary = summary }
        if let label = update.taskLabel { taskLabel = label }
    }

    public var fileLabel: String? {
        guard !files.isEmpty else { return nil }
        return files.count == 1 ? "1 file changed" : "\(files.count) files changed"
    }
}

public struct EditConflict: Identifiable, Equatable {
    public let path: String
    public let sessions: [SessionKey]
    public var id: String { path }

    /// Require exact file overlap between two active provider sessions.
    /// Never attribute a dirty working tree to an individual agent.
    public static func detect(_ sessions: [Session], excluding filter: ProjectFilter = .init()) -> [EditConflict] {
        var owners: [String: Set<SessionKey>] = [:]
        for session in sessions where [.running, .waiting].contains(session.phase) {
            guard session.id.provider != .custom, let dir = session.directory, !filter.excludes(dir),
                  !session.work.files.isEmpty else { continue }
            let root = URL(fileURLWithPath: dir).resolvingSymlinksInPath().path
            guard !filter.excludes(root) else { continue }
            for file in session.work.files {
                let key = root + "/" + file
                if !filter.excludes(key) { owners[key, default: []].insert(session.id) }
            }
        }
        return owners.compactMap { path, ids in
            guard ids.count > 1 else { return nil }
            return EditConflict(path: path, sessions: ids.sorted {
                ($0.provider.rawValue, $0.id) < ($1.provider.rawValue, $1.id)
            })
        }.sorted { $0.path < $1.path }
    }
}
