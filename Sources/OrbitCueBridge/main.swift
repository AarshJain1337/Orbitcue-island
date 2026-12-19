import Darwin
import Foundation
import OrbitCueCore

let arguments = Array(CommandLine.arguments.dropFirst())
let store = LocalStore()
let environment = ProcessInfo.processInfo.environment

func object(_ data: Data) -> [String: Any]? {
    guard data.count <= 4 * 1024 * 1024 else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

func processHost() -> AgentHost? {
    // GUI-embedded runtimes may share a CLI entry point and omit TERM_PROGRAM.
    var pid = getppid()
    for _ in 0..<8 where pid > 1 {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
            let parts = String(cString: path).lowercased()
            let known: [(String, AgentHost)] = [
                ("/superset.app/", .superset), ("/visual studio code", .vscode), ("/cursor.app/", .cursor),
                ("/antigravity.app/", .antigravity), ("/claude.app/", .claudeDesktop),
                ("/chatgpt.app/contents/macos/", .chatgpt), ("/codex.app/contents/macos/", .chatgpt),
                ("/iterm.app/", .iterm), ("/ghostty.app/", .ghostty),
                ("/warp.app/", .warp), ("/terminal.app/", .terminal)
            ]
            if let host = known.first(where: { parts.contains($0.0) })?.1 { return host }
        }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { break }
        pid = Int32(info.pbi_ppid)
    }
    return nil
}

func hook(_ provider: Provider, name: String) {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    if let input = object(data), let event = Adapters.hook(provider: provider, event: name, input: input,
                                                          environment: environment, detectedHost: processHost()) {
        try? store.publish(event)
    }
    // Observe only. Empty output leaves lifecycle and native prompts under provider control.
}

func statusLine(original: String?) {
    let receivedAt = Date()
    let data = FileHandle.standardInput.readDataToEndOfFile()
    if let input = object(data), let event = Adapters.claudeStatus(input, receivedAt: receivedAt) { try? store.publish(event) }
    guard let original else { return }
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", original]
    process.standardInput = pipe
    do {
        try process.run()
        try pipe.fileHandleForWriting.write(contentsOf: data)
        try pipe.fileHandleForWriting.close()
        process.waitUntilExit()
    } catch {
        try? pipe.fileHandleForWriting.close()
    }
}

func executable(_ name: String) -> String? {
    let user = FileManager.default.homeDirectoryForCurrentUser.path
    let directories = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        + [user + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
    return directories.filter { $0.hasPrefix("/") }.map { $0 + "/" + name }
        .first(where: FileManager.default.isExecutableFile(atPath:))
}

func launchClaude() -> Never {
    guard let binary = executable("claude") else {
        FileHandle.standardError.write(Data("Claude Code isn’t on PATH.\n".utf8))
        exit(1)
    }
    let args = Array(arguments.dropFirst())
    let resume = args.firstIndex(of: "--resume").flatMap { args.dropFirst($0 + 1).first }
    let specified = args.firstIndex(of: "--session-id").flatMap { args.dropFirst($0 + 1).first }
    if args.contains(where: { ["-r", "-c", "--continue", "--fork-session", "--resume", "--session-id"].contains($0) }),
       UUID(uuidString: resume ?? specified ?? "") == nil {
        FileHandle.standardError.write(Data("Use --resume with an exact session UUID, or start a new session.\n".utf8))
        exit(1)
    }
    let session = resume ?? specified ?? UUID().uuidString.lowercased()
    let bridge = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
    let configuration = ["mcpServers": ["orbitcue": ["type": "stdio", "command": bridge,
                                                       "args": ["channel", session]]]]
    guard let data = try? JSONSerialization.data(withJSONObject: configuration),
          let json = String(data: data, encoding: .utf8) else { exit(1) }
    var options = [binary, "--mcp-config", json]
    if resume == nil && specified == nil { options += ["--session-id", session] }
    // The channel option consumes a list of following tokens. Keep it last.
    options += args + ["--dangerously-load-development-channels", "server:orbitcue"]
    let pointers = options.map { strdup($0) } + [nil]
    pointers.withUnsafeBufferPointer { buffer in
        if let base = buffer.baseAddress { _ = execv(binary, base) }
    }
    perror("claude")
    exit(1)
}

switch arguments.first {
case "configure":
    do {
        let requested = Array(arguments.dropFirst())
        guard !requested.isEmpty, requested.allSatisfy({
            $0 == "claude-usage" || $0 == "codex-live" || Integration(rawValue: $0) != nil
        }) else { throw CocoaError(.fileWriteInvalidFileName) }
        let bridge = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        for name in requested {
            if name == "claude-usage" {
                try Integration.enableClaudeUsage(at: Integration.claude.location(), bridge: bridge)
            } else if name == "codex-live" {
                UserDefaults.standard.set(true, forKey: "codexLive")
            } else if let integration = Integration(rawValue: name) {
                let file = integration.location()
                try integration.configure(enabled: true, at: file, bridge: bridge)
            }
            print("Configured " + name)
        }
    } catch {
        FileHandle.standardError.write(Data(("Integration setup failed: " + error.localizedDescription + "\n").utf8))
        exit(1)
    }
case "hook":
    if arguments.count == 3, let provider = Provider(rawValue: arguments[1]) { hook(provider, name: arguments[2]) }
case "question":
    if let input = object(FileHandle.standardInput.readDataToEndOfFile()) {
        let host = Adapters.hostFor(.claude, input: input, environment: environment, detectedHost: processHost())
        QuestionHook.run(input, store: store, host: host)
    }
case "status":
    statusLine(original: arguments.count == 3 && arguments[1] == "--" ? arguments[2] : nil)
case "channel":
    if arguments.count == 2, UUID(uuidString: arguments[1]) != nil {
        let host = Adapters.hostFor(.claude, input: [:], environment: environment, detectedHost: processHost()) ?? .terminal
        try? ClaudeChannel(session: arguments[1], host: host, store: store).run()
    }
case "claude":
    launchClaude()
case "run":
    WatchCommand.run(Array(arguments.dropFirst()), store: store, host: processHost())
case "emit":
    let data = FileHandle.standardInput.readDataToEndOfFile()
    do {
        let event = try JSONDecoder().decode(Event.self, from: data)
        guard event.version == 1, event.request == nil, event.connection == nil,
              [.start, .running, .waiting, .finished, .failed, .interrupted, .end, .usage].contains(event.kind) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try store.publish(event)
    } catch {
        FileHandle.standardError.write(Data("Invalid OrbitCue event.\n".utf8))
        exit(1)
    }
default:
    FileHandle.standardError.write(Data("Usage: orbitcue-bridge hook <provider> <event> | status | question | claude | run -- PROGRAM [ARG ...] | emit\n".utf8))
    exit(64)
}
