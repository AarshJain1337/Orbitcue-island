import Foundation
import OrbitCueCore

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
    package var onAccountActivity: ((CodexAccountActivity?) -> Void)?
    package var onAdditionalQuotas: (([CodexQuotas.Meter]) -> Void)?
    private var additionalQuotas: [String: CodexQuotas.Meter] = [:]
    private var lastQuotaSnapshot = Date.distantPast
    private var lastAccountQuota = Date.distantPast
    package var onHookReviewCount: ((Int?) -> Void)?
    private var lastAccountRead = Date.distantPast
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
    private var readThreads: [String: UUID] = [:]
    private var listingThreads = false
    private var subscribed: Set<String> = []
    private var loaded: Set<String> = []
    private var permitted: Set<String> = []
    private var excluded: Set<String> = []
    private var didRead: [String: Date] = [:]
    private var kinds: [SessionKey: AgentHost] = [:]
    private var folders: [SessionKey: String] = [:]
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
        let candidates = (path.filter { $0.hasPrefix("/") } + [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"])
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
        request("initialize", ["clientInfo": ["name": "orbitcue", "title": "OrbitCue", "version": version]]) {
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
        fallbackMode = false
        triedDefault = false
        listingThreads = false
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
        lastAccountRead = .distantPast
        onAccountActivity?(nil)
        additionalQuotas.removeAll()
        lastQuotaSnapshot = .distantPast
        lastAccountQuota = .distantPast
        onAdditionalQuotas?([])
        onHookReviewCount?(nil)
        kinds.removeAll()
        folders.removeAll()
        statuses.removeAll()
        onStatus?(false)
        onDisconnect?()
        for callback in pending.values { callback(nil) }
    }

    package func refreshUsage(force: Bool = false) {
        guard connected else { return }
        let started = Date()
        request("account/rateLimits/read") { [weak self] result in
            guard let self, let result else { return }
            self.publishUsage(result, started: started)
        }
        guard force || Date().timeIntervalSince(lastAccountRead) >= 300 else { return }
        lastAccountRead = Date()
        if onHookReviewCount != nil {
            // Inspect user-level definitions from our own private directory.
            // Never inspect a selected project or modify the CLI trust store.
            request("hooks/list", ["cwds": [LocalStore().root.path]]) { [weak self] result in
                guard let rows = result?["data"] as? [[String: Any]] else { return }
                let ours = rows.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }.filter {
                    ($0["command"] as? String)?.hasPrefix("ORBITCUE_HOOK=1 ") == true
                }
                let pending = ours.filter {
                    $0["enabled"] as? Bool != true || !["trusted", "managed"].contains($0["trustStatus"] as? String ?? "")
                }
                self?.onHookReviewCount?(ours.isEmpty ? nil : pending.count)
            }
        }
        request("account/usage/read") { [weak self] result in
            guard let self, let result else { return }
            self.onAccountActivity?(CodexAccountActivity(result))
        }
    }

    package func refreshThreads() {
        guard connected, !fallbackMode, !listingThreads else { return }
        listingThreads = true
        readLoadedPage(previouslyLoaded: loaded, seen: [], cursors: [], cursor: nil)
    }

    private func readLoadedPage(previouslyLoaded: Set<String>, seen: Set<String>, cursors: Set<String>, cursor: String?) {
        request("thread/loaded/list", cursor.map { ["cursor": $0] } ?? [:]) { [weak self] result in
            guard let self else { return }
            guard let ids = result?["data"] as? [String] else { self.listingThreads = false; return }
            let updated = seen.union(ids)
            if let next = result?["nextCursor"] as? String, !next.isEmpty {
                guard !cursors.contains(next) else { self.listingThreads = false; return }
                self.readLoadedPage(previouslyLoaded: previouslyLoaded, seen: updated,
                                    cursors: cursors.union([next]), cursor: next)
                return
            }
            self.listingThreads = false
            // Preserve threads created while this list was being fetched.
            for id in previouslyLoaded.subtracting(updated) {
                self.unload(id)
            }
            self.loaded.formUnion(updated)
            for id in updated where !self.excluded.contains(id) {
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
        guard request.kind == .approval, !allow || request.canAllowOnce,
              canRespond(to: request, on: session), let ticket = tickets[request.id],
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
                  question.accepts(responses[question.id] ?? "")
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
            if let id = thread["id"] as? String { readThreads[id] = nil }
            recordThread(thread)
            return
        }
        guard let id = params["threadId"] as? String, !excluded.contains(id) else { return }
        if method == "thread/closed" || method == "thread/archived" {
            unload(id)
            return
        }
        if !permitted.contains(id) {
            if method == "thread/status/changed" { readThread(id) }
            return
        }
        let key = SessionKey(.codex, id)
        switch method {
        case "thread/name/updated":
            if let name = params["threadName"] as? String {
                readThreads[id] = nil
                onEvent?(Event(key: key, kind: .start, host: kinds[key], title: String(name.prefix(200))))
            }
        case "thread/status/changed":
            if let status = params["status"] as? [String: Any] {
                readThreads[id] = nil
                recordStatus(status, for: key)
                if status["type"] as? String == "active" { subscribe(id) }
            }
        case "turn/started":
            readThreads[id] = nil
            statuses[key] = "active"
            turns[key] = (params["turn"] as? [String: Any])?["id"] as? String
            onEvent?(Event(key: key, kind: .running, host: kinds[key], work: WorkUpdate(newTurn: true)))
        case "item/completed":
            if let item = params["item"] as? [String: Any], let folder = folders[key],
               var update = WorkUpdate.codex(item, folder: folder) {
                update.files.removeAll { projectFilter.excludes(folder + "/" + $0) }
                onEvent?(Event(key: key, kind: .work, host: kinds[key], directory: folder, work: update))
            }
            if requestedReplies.contains(key), let item = params["item"] as? [String: Any],
               item["type"] as? String == "agentMessage", item["phase"] as? String != "commentary",
               let text = item["text"] as? String, !text.isEmpty {
                emit(.reply, key, detail: String(text.prefix(4000)))
            }
        case "turn/completed":
            let turn = params["turn"] as? [String: Any]
            if let current = turns[key], let completed = turn?["id"] as? String, current != completed { return }
            readThreads[id] = nil
            // A subsequent idle status describes availability, not success.
            // Mark it now so it cannot overwrite a failure or interruption.
            statuses[key] = "idle"
            requestedReplies.remove(key)
            let status = turn?["status"] as? String
            clearTickets(key)
            turns.removeValue(forKey: key)
            unsubscribe(id)
            emit(status == "failed" ? .failed : status == "interrupted" ? .interrupted : .finished, key)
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
        readThreads[id] = nil
        requestedReplies.remove(key)
        clearTickets(key)
        turns[key] = nil
        statuses[key] = nil
        if permitted.remove(id) != nil {
            onLoadedChange?(permitted)
            emit(.end, key)
        }
        kinds[key] = nil
        folders[key] = nil
    }

    private func readThread(_ id: String) {
        guard readThreads[id] == nil else { return }
        let read = UUID()
        readThreads[id] = read
        request("thread/read", ["threadId": id, "includeTurns": false]) { [weak self] result in
            guard let self, self.readThreads[id] == read else { return }
            self.readThreads[id] = nil
            if let thread = result?["thread"] as? [String: Any], thread["id"] as? String == id {
                self.recordThread(thread)
            }
        }
    }

    private func unsubscribe(_ id: String) {
        if subscribed.remove(id) != nil {
            request("thread/unsubscribe", ["threadId": id]) { _ in }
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
            // The turn may have started before OrbitCue joined. Fetch just its ID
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
        let status = thread["status"] as? [String: Any]
        if status?["type"] as? String == "notLoaded" { unload(id); return }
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
        if let cwd = thread["cwd"] as? String, cwd.hasPrefix("/") { folders[key] = cwd }
        let hint = origin.lowercased()
        if Adapters.codexDesktopSource(origin) { kinds[key] = .chatgpt }
        else if hint.contains("vscode") || source == "vscode" { kinds[key] = .vscode }
        else if source == "cli" { kinds[key] = .terminal }
        onEvent?(Event(key: key, kind: .start, host: kinds[key],
                       directory: thread["cwd"] as? String, title: thread["name"] as? String))
        if let status {
            recordStatus(status, for: key)
            if status["type"] as? String == "active" { subscribe(id) }
        }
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
            unsubscribe(key.id)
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
        if tickets.removeValue(forKey: identifier) != nil {
            onEvent?(Event(key: key, kind: .resolved, requestID: identifier))
        }
        let pending: PendingRequest
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            let file = method.contains("fileChange")
            // File changes without the actual proposed diff and network grants belong in the source UI.
            let request = PendingRequest(id: identifier, kind: .approval, route: .codex, title: "Run shell command",
                                         detail: params["reason"] as? String ?? "",
                                         command: params["command"] as? String, cwd: params["cwd"] as? String,
                                         environmentID: params["environmentId"] as? String)
            guard !file, request.canAllowOnce, request.detail.utf8.count <= 20_000,
                  (params["kind"] == nil || params["kind"] is NSNull || params["kind"] as? String == "command"),
                  (params["networkApprovalContext"] == nil || params["networkApprovalContext"] is NSNull),
                  (params["additionalPermissions"] == nil || params["additionalPermissions"] is NSNull),
                  (params["cwd"] == nil || params["cwd"] is NSNull || request.cwd != nil),
                  (params["environmentId"] == nil || params["environmentId"] is NSNull || request.environmentID != nil) else {
                emit(.waiting, key, detail: "Review approval in the source app")
                return
            }
            pending = request
        case "item/tool/requestUserInput":
            let raw = params["questions"] as? [[String: Any]] ?? []
            let questions = raw.compactMap { value -> Question? in
                guard let id = value["id"] as? String, !id.isEmpty,
                      let text = value["question"] as? String, !text.isEmpty,
                      value["isSecret"] as? Bool != true, value["is_secret"] as? Bool != true else { return nil }
                let choices = value["options"] as? [[String: Any]] ?? []
                let options = choices.compactMap { $0["label"] as? String }
                guard options.count == choices.count && Set(options).count == options.count else { return nil }
                var descriptions = [String: String]()
                for (option, choice) in zip(options, choices) { descriptions[option] = choice["description"] as? String }
                return Question(id: id, title: text, options: options,
                                allowsText: options.isEmpty || value["isOther"] as? Bool == true, descriptions: descriptions)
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

    private func publishUsage(_ result: [String: Any], started: Date? = nil) {
        // A notification observed while a read was in flight is newer than
        // the read's baseline. Preserve it even if the response arrives last.
        let date = started ?? Date()
        guard date >= lastQuotaSnapshot else { return }
        let quotas = CodexQuotas(result, at: date)
        if let usage = quotas.account, date >= lastAccountQuota {
            lastAccountQuota = date
            onEvent?(Event(key: .init(.codex, "account"), kind: .usage, usage: usage))
        }
        // Notifications change a single meter. Only a full read supersedes
        // the set. Keep model-specific limits out of the account cache.
        if let started {
            lastQuotaSnapshot = started
            additionalQuotas = additionalQuotas.filter { $0.value.usage.date > started }
        }
        for meter in quotas.additional where (additionalQuotas[meter.id]?.usage.date ?? .distantPast) <= date {
            additionalQuotas[meter.id] = meter
        }
        if started != nil || !quotas.additional.isEmpty {
            onAdditionalQuotas?(additionalQuotas.values.sorted { $0.id < $1.id })
        }
    }
}
