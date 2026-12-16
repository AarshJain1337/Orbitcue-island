import Foundation
import NovaCore

/// Uses the installed CLI as the transport to an already running local app-server.
@MainActor
package final class CodexConnection {
    private struct Ticket {
        let session: SessionKey
        let wireID: Any
        let request: PendingRequest
    }

    private let launchArguments: [String]
    private let executableOverride: URL?
    package var onEvent: ((Event) -> Void)?
    package var onDisconnect: (() -> Void)?
    package var onStatus: ((Bool) -> Void)?
    package var onLoadedChange: ((Set<String>) -> Void)?
    package var onReadyToSteer: (() -> Void)?
    package var projectFilter = ProjectFilter()
    package private(set) var connected = false
    private var process: Process?
    private var output: AppServerReader?
    private var readerTask: Task<Void, Never>?
    private var input: FileHandle?
    private var counter = 0
    private var callbacks: [Int: ([String: Any]?) -> Void] = [:]
    private var tickets: [String: Ticket] = [:]
    private var turns: [SessionKey: String] = [:]
    private var requestedReplies: Set<SessionKey> = []
    private var readThreads: Set<String> = []
    private var subscribed: Set<String> = []
    private var loaded: Set<String> = []
    private var permitted: Set<String> = []
    private var excluded: Set<String> = []
    private var didRead: [String: Date] = [:]
    private var kinds: [SessionKey: AgentHost] = [:]
    private var statuses: [SessionKey: String] = [:]
    private var generation = UUID()
    private var triedDefault = false
    private var fallbackMode = false
    private var usesWebSocket = false
    private var startedAt = Date.distantPast

    package init(arguments: [String] = ["app-server", "proxy"], executable: URL? = nil) {
        launchArguments = arguments
        executableOverride = executable
    }

    package static func executable() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let candidates = (path + [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"])
            .map { $0 + "/codex" } + [
                "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                "/Applications/Codex.app/Contents/Resources/codex"
            ]
        return candidates.first(where: FileManager.default.isExecutableFile(atPath:))
            .map { URL(fileURLWithPath: $0) }
    }

    package func maintain() {
        if fallbackMode, Date().timeIntervalSince(startedAt) > 12, defaultSocketExists {
            stop()
            fallbackMode = false
            triedDefault = false
            start()
        }
        if process != nil, !connected, Date().timeIntervalSince(startedAt) > 8 {
            stop()
        }
        if process == nil, Date().timeIntervalSince(startedAt) > 12 { start() }
    }

    package func start() {
        guard process == nil, let executable = executableOverride ?? Self.executable() else { return }
        let child = Process()
        let out = Pipe()
        let into = Pipe()
        child.executableURL = executable
        let arguments = fallbackMode && launchArguments == ["app-server", "proxy"] ? ["app-server", "--stdio"] : launchArguments
        child.arguments = arguments
        child.standardInput = into
        child.standardOutput = out
        child.standardError = FileHandle.nullDevice
        let token = UUID()
        generation = token
        usesWebSocket = arguments.prefix(2).elementsEqual(["app-server", "proxy"])
        let reader = AppServerReader(out.fileHandleForReading, webSocket: usesWebSocket)
        output = reader
        readerTask = Task { [weak self, stream = reader.stream] in
            for await part in stream {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                switch part {
                case .ready: self.initialize()
                case .message(let data): self.consume(data)
                case .ping(let data): _ = self.sendData(AppServerReader.frame(data, opcode: 0xA))
                case .closed:
                    let retryUsage = self.usesWebSocket && !self.connected && !self.triedDefault
                        && self.launchArguments == ["app-server", "proxy"]
                    self.stop()
                    if retryUsage {
                        self.triedDefault = true
                        self.fallbackMode = true
                        self.start()
                    }
                }
            }
        }
        child.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                let tryUsage = !self.connected && !self.triedDefault && self.launchArguments == ["app-server", "proxy"]
                self.stop()
                if tryUsage {
                    self.triedDefault = true
                    self.fallbackMode = true
                    self.start()
                }
            }
        }
        startedAt = Date()
        do {
            try child.run()
            process = child
            input = into.fileHandleForWriting
            if let upgrade = reader.upgrade { _ = sendData(upgrade) }
            else { initialize() }
        } catch {
            stop()
        }
    }

    private func initialize() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        request("initialize", ["clientInfo": ["name": "nova_island", "title": "Nova Island", "version": version]]) {
            [weak self] result in
            guard let self, result != nil else { return }
            self.connected = true
            self.onStatus?(!self.fallbackMode)
            _ = self.write(["method": "initialized"])
            self.refreshUsage()
            self.refreshThreads()
        }
    }

    package func stop() {
        generation = UUID()
        if process?.isRunning == true { process?.terminate() }
        process = nil
        readerTask?.cancel()
        readerTask = nil
        output = nil
        try? input?.close()
        input = nil
        connected = false
        let pending = callbacks
        callbacks.removeAll()
        tickets.removeAll()
        turns.removeAll()
        requestedReplies.removeAll()
        readThreads.removeAll()
        subscribed.removeAll()
        loaded.removeAll()
        permitted.removeAll()
        excluded.removeAll()
        didRead.removeAll()
        onLoadedChange?([])
        kinds.removeAll()
        statuses.removeAll()
        onStatus?(false)
        onDisconnect?()
        for callback in pending.values { callback(nil) }
    }

    package func refreshUsage() {
        guard connected else { return }
        request("account/rateLimits/read") { [weak self] result in
            guard let self, let result else { return }
            self.publishUsage(result)
        }
    }

    package func refreshThreads() {
        guard connected, !fallbackMode else { return }
        request("thread/loaded/list") { [weak self] result in
            guard let self, let ids = result?["data"] as? [String] else { return }
            let updated = Set(ids)
            for id in self.loaded.subtracting(updated) {
                self.unload(id)
            }
            self.loaded = updated
            for id in ids where !self.excluded.contains(id) {
                if Date().timeIntervalSince(self.didRead[id] ?? .distantPast) > 30 { self.readThread(id) }
            }
        }
    }

    package func canMessage(_ session: SessionKey) -> Bool {
        guard connected, !fallbackMode, session.provider == .codex, permitted.contains(session.id),
              !excluded.contains(session.id) else { return false }
        return turns[session] != nil || statuses[session] == "idle" || statuses[session] == nil
    }

    package func sendMessage(_ text: String, to session: SessionKey, completion: @escaping (Bool) -> Void) {
        guard canMessage(session),
              !text.isEmpty, text.utf8.count <= 12_000 else { completion(false); return }
        let message = [["type": "text", "text": text]]
        let alreadyRequested = requestedReplies.contains(session)
        let response: ([String: Any]?) -> Void = { [weak self] result in
            if result == nil && !alreadyRequested { self?.requestedReplies.remove(session) }
            completion(result != nil)
        }
        if let turn = turns[session] {
            requestedReplies.insert(session)
            request("turn/steer", ["threadId": session.id, "expectedTurnId": turn, "input": message], callback: response)
        } else if statuses[session]?.hasPrefix("active") != true {
            requestedReplies.insert(session)
            request("turn/start", ["threadId": session.id, "input": message], callback: response)
        } else {
            completion(false)
        }
    }

    package func decide(_ request: PendingRequest, on session: SessionKey, allow: Bool) -> Bool {
        guard request.kind == .approval, canRespond(to: request, on: session), let ticket = tickets[request.id],
              write(["id": ticket.wireID, "result": ["decision": allow ? "accept" : "decline"]]) else { return false }
        tickets.removeValue(forKey: request.id)
        return true
    }

    package func canRespond(to request: PendingRequest, on session: SessionKey) -> Bool {
        guard connected, !fallbackMode, let ticket = tickets[request.id] else { return false }
        return permitted.contains(session.id) && !excluded.contains(session.id)
            && ticket.session == session && ticket.request == request && (request.expires ?? .distantFuture) > Date()
    }

    package func answer(_ request: PendingRequest, on session: SessionKey, responses: [String: String]) -> Bool {
        guard request.kind == .questions, canRespond(to: request, on: session), let ticket = tickets[request.id],
              responses.count == request.questions.count,
              request.questions.allSatisfy({ question in
                  guard let text = responses[question.id], text.utf8.count <= 12_000,
                        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
                  return question.allowsText || question.options.contains(text)
              }) else { return false }
        let answers = responses.mapValues { ["answers": [$0]] }
        guard write(["id": ticket.wireID, "result": ["answers": answers]]) else { return false }
        tickets.removeValue(forKey: request.id)
        return true
    }

    private func request(_ method: String, _ parameters: [String: Any] = [:],
                         callback: @escaping ([String: Any]?) -> Void) {
        counter += 1
        let id = counter
        callbacks[id] = callback
        guard write(["id": id, "method": method, "params": parameters]) else {
            callbacks.removeValue(forKey: id)?(nil)
            return
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            self?.callbacks.removeValue(forKey: id)?(nil)
        }
    }

    private func write(_ message: [String: Any]) -> Bool {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return false }
        if usesWebSocket { return sendData(AppServerReader.frame(data)) }
        data.append(10)
        return sendData(data)
    }

    private func sendData(_ data: Data) -> Bool {
        guard let input else { return false }
        do {
            try input.write(contentsOf: data)
            return true
        } catch {
            return false
        }
    }

    private func consume(_ data: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        guard let method = object["method"] as? String else {
            if let id = object["id"] as? Int {
                callbacks.removeValue(forKey: id)?(object["result"] as? [String: Any])
            }
            return
        }
        let params = object["params"] as? [String: Any] ?? [:]
        if let id = object["id"] {
            receiveRequest(method, id: id, params: params)
            return
        }
        if method == "account/rateLimits/updated" {
            publishUsage(params)
            return
        }
        if method == "thread/started", let thread = params["thread"] as? [String: Any] {
            recordThread(thread)
            return
        }
        guard let id = params["threadId"] as? String, !excluded.contains(id) else { return }
        if !permitted.contains(id) {
            if method == "thread/status/changed" { readThread(id) }
            return
        }
        let key = SessionKey(.codex, id)
        switch method {
        case "thread/status/changed":
            readThread(id)
            if let status = params["status"] as? [String: Any] {
                recordStatus(status, for: key)
                if status["type"] as? String == "active" { subscribe(id) }
            }
        case "turn/started":
            turns[key] = (params["turn"] as? [String: Any])?["id"] as? String
            emit(.running, key)
        case "item/completed":
            if requestedReplies.contains(key), let item = params["item"] as? [String: Any],
               item["type"] as? String == "agentMessage", item["phase"] as? String != "commentary",
               let text = item["text"] as? String, !text.isEmpty {
                emit(.reply, key, detail: String(text.prefix(4000)))
            }
        case "turn/completed":
            requestedReplies.remove(key)
            let status = (params["turn"] as? [String: Any])?["status"] as? String
            clearTickets(key)
            turns.removeValue(forKey: key)
            emit(status == "failed" ? .failed : status == "interrupted" ? .interrupted : .finished, key)
        case "thread/closed", "thread/archived":
            unload(id)
        case "serverRequest/resolved":
            if let id = params["requestId"], let wireKey = wireKey(id) {
                let ticket = ticketID(wireKey, key)
                tickets.removeValue(forKey: ticket)
                onEvent?(Event(key: key, kind: .resolved, requestID: ticket))
            }
        default: break
        }
    }

    private func unload(_ id: String) {
        let key = SessionKey(.codex, id)
        loaded.remove(id)
        excluded.remove(id)
        didRead[id] = nil
        subscribed.remove(id)
        readThreads.remove(id)
        requestedReplies.remove(key)
        clearTickets(key)
        turns[key] = nil
        statuses[key] = nil
        if permitted.remove(id) != nil {
            onLoadedChange?(permitted)
            emit(.end, key)
        }
        kinds[key] = nil
    }

    private func readThread(_ id: String) {
        guard readThreads.insert(id).inserted else { return }
        request("thread/read", ["threadId": id, "includeTurns": false]) { [weak self] result in
            guard let self else { return }
            if let thread = result?["thread"] as? [String: Any],
               (thread["status"] as? [String: Any])?["type"] as? String != "notLoaded" {
                self.recordThread(thread)
                let status = thread["status"] as? [String: Any]
                if self.permitted.contains(id), status?["type"] as? String == "active" { self.subscribe(id) }
            }
            self.readThreads.remove(id)
        }
    }

    private func subscribe(_ id: String) {
        guard subscribed.insert(id).inserted else { return }
        // An already active thread replays pending requests to a newly attached client.
        request("thread/resume", ["threadId": id, "excludeTurns": true]) { [weak self] result in
            guard let self else { return }
            guard result != nil else { self.subscribed.remove(id); return }
            let key = SessionKey(.codex, id)
            guard self.subscribed.contains(id), self.turns[key] == nil else { return }
            // The turn may have started before Nova joined. Fetch just its ID
            // and status so steering can be scoped to the same active turn.
            self.request("thread/turns/list", ["threadId": id, "limit": 1, "itemsView": "notLoaded"]) { [weak self] page in
                guard let self, self.subscribed.contains(id), self.turns[key] == nil,
                      self.statuses[key]?.hasPrefix("active") == true,
                      let current = (page?["data"] as? [[String: Any]])?.first,
                      current["status"] as? String == "inProgress", let turn = current["id"] as? String else { return }
                self.turns[key] = turn
                self.onReadyToSteer?()
            }
        }
    }

    private func recordThread(_ thread: [String: Any]) {
        guard let id = thread["id"] as? String else { return }
        guard !projectFilter.excludes(thread["cwd"] as? String) else {
            if permitted.contains(id) { unload(id) }
            excluded.insert(id)
            return
        }
        loaded.insert(id)
        if permitted.insert(id).inserted { onLoadedChange?(permitted) }
        didRead[id] = Date()
        let key = SessionKey(.codex, id)
        let source = thread["source"] as? String ?? ""
        let origin = thread["originator"] as? String ?? ""
        let hint = origin.lowercased()
        if Adapters.codexDesktopSource(origin) { kinds[key] = .chatgpt }
        else if hint.contains("vscode") || source == "vscode" { kinds[key] = .vscode }
        else if source == "cli" { kinds[key] = .terminal }
        onEvent?(Event(key: key, kind: .start, host: kinds[key],
                       directory: thread["cwd"] as? String, title: thread["name"] as? String))
        if let status = thread["status"] as? [String: Any] { recordStatus(status, for: key) }
    }

    private func recordStatus(_ status: [String: Any], for key: SessionKey) {
        let flags = status["activeFlags"] as? [String] ?? []
        let type = status["type"] as? String ?? ""
        let signature = ([type] + flags.sorted()).joined(separator: ":")
        let previous = statuses.updateValue(signature, forKey: key)
        guard previous != signature else { return }
        switch type {
        case "active":
            if flags.contains("waitingOnApproval") { emit(.waiting, key, detail: "Approval requested") }
            else if flags.contains("waitingOnUserInput") { emit(.waiting, key, detail: "Codex has a question") }
            else {
                clearTickets(key)
                emit(.running, key)
            }
        case "idle":
            clearTickets(key)
            requestedReplies.remove(key)
            if turns.removeValue(forKey: key) != nil || previous?.hasPrefix("active") == true { emit(.finished, key) }
            if subscribed.remove(key.id) != nil {
                request("thread/unsubscribe", ["threadId": key.id]) { _ in }
            }
        case "systemError":
            clearTickets(key)
            turns[key] = nil
            requestedReplies.remove(key)
            emit(.failed, key)
        case "notLoaded":
            unload(key.id)
        default: break
        }
    }

    private func receiveRequest(_ method: String, id: Any, params: [String: Any]) {
        guard let thread = params["threadId"] as? String, permitted.contains(thread),
              !projectFilter.excludes(params["cwd"] as? String), let wire = wireKey(id) else { return }
        let key = SessionKey(.codex, thread)
        let identifier = ticketID(wire, key)
        let pending: PendingRequest
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            let file = method.contains("fileChange")
            // File changes without the actual proposed diff and network grants belong in the source UI.
            guard !file, (params["kind"] as? String ?? "command") == "command",
                  (params["networkApprovalContext"] == nil || params["networkApprovalContext"] is NSNull),
                  (params["additionalPermissions"] == nil || params["additionalPermissions"] is NSNull),
                  let command = params["command"] as? String, !command.isEmpty, command.utf8.count <= 20_000 else {
                emit(.waiting, key, detail: "Review approval in the source app")
                return
            }
            let directory = (params["cwd"] as? String).map { "Working directory: " + $0 }
            let environment = (params["environmentId"] as? String).map { "Environment: " + $0 }
            let detail = [params["reason"] as? String, environment, directory, command].compactMap { $0 }.joined(separator: "\n\n")
            pending = PendingRequest(id: identifier, kind: .approval, route: .codex, title: "Run shell command",
                                     detail: detail)
        case "item/tool/requestUserInput":
            let raw = params["questions"] as? [[String: Any]] ?? []
            let questions = raw.compactMap { value -> Question? in
                guard let id = value["id"] as? String, let text = value["question"] as? String,
                      value["isSecret"] as? Bool != true else { return nil }
                let options = (value["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
                return Question(id: id, title: text, options: options,
                                allowsText: options.isEmpty || value["isOther"] as? Bool == true)
            }
            guard !questions.isEmpty, questions.count == raw.count,
                  Set(questions.map(\.id)).count == questions.count else {
                emit(.waiting, key, detail: "Answer in the source app")
                return
            }
            let timeout = (params["autoResolutionMs"] as? Double).map { Date().addingTimeInterval($0 / 1000) }
            pending = PendingRequest(id: identifier, kind: .questions, route: .codex, title: "Codex has a question",
                                     detail: "", questions: questions, expires: timeout)
        default:
            emit(.waiting, key, detail: "Review request in the source app")
            return
        }
        tickets[identifier] = Ticket(session: key, wireID: id, request: pending)
        onEvent?(Event(key: key, kind: .request, host: kinds[key], directory: params["cwd"] as? String,
                       request: pending))
    }

    private func wireKey(_ id: Any) -> String? {
        if let id = id as? String { return "string-" + id }
        if let id = id as? Int { return "number-" + String(id) }
        return nil
    }

    private func ticketID(_ id: String, _ session: SessionKey) -> String {
        generation.uuidString + ":" + session.id + ":" + id
    }

    private func clearTickets(_ key: SessionKey) {
        for id in tickets.filter({ $0.value.session == key }).keys {
            tickets.removeValue(forKey: id)
            onEvent?(Event(key: key, kind: .resolved, requestID: id))
        }
    }

    private func emit(_ kind: Event.Kind, _ key: SessionKey, detail: String? = nil) {
        onEvent?(Event(key: key, kind: kind, host: kinds[key], detail: detail))
    }

    private var defaultSocketExists: Bool {
        let override = ProcessInfo.processInfo.environment["CODEX_HOME"]
        let home = override ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path
        return FileManager.default.fileExists(atPath: home + "/app-server-control/app-server-control.sock")
    }

    private func publishUsage(_ result: [String: Any]) {
        let raw = result["rateLimits"] as? [String: Any] ?? result
        guard (raw["limitId"] as? String ?? "codex") == "codex" else { return }
        let limits = Adapters.codexLimits(raw)
        guard !limits.isEmpty else { return }
        let usage = Usage(limits: limits, plan: raw["planType"] as? String)
        onEvent?(Event(key: .init(.codex, "account"), kind: .usage, usage: usage))
    }
}
