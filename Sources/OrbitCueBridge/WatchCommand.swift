import Darwin
import Foundation
import OrbitCueCore

/// Explicit wrapper for non-interactive checks. Keep the command's output
/// on the terminal and pass only bounded, scrubbed diagnostics to the island.
enum WatchCommand {
    static func run(_ arguments: [String], store: LocalStore, host: AgentHost?) -> Never {
        var words = arguments
        if words.first == "--" { words.removeFirst() }
        guard let program = words.first, !program.isEmpty else {
            fputs("Usage: orbitcue-bridge run -- PROGRAM [ARG ...]\n", stderr)
            exit(64)
        }
        let cwd = FileManager.default.currentDirectoryPath
        guard let folder = ProjectPath.folder(cwd, excluding: store.projectFilter()) else {
            fputs("OrbitCue cannot monitor this directory. Run the program directly.\n", stderr)
            exit(77)
        }
        if program.hasPrefix("./") || program.hasPrefix("../") {
            let path = URL(fileURLWithPath: program, relativeTo: URL(fileURLWithPath: folder, isDirectory: true))
            words[0] = path.standardizedFileURL.path
        }
        let key = SessionKey(.custom, "run-" + UUID().uuidString)
        let command = arguments.drop(while: { $0 == "--" }).joined(separator: " ")
        let label = PrivateText.redact((program as NSString).lastPathComponent, limit: 64)
        let commandRunner = LocalCommand()
        try? store.publish(Event(key: key, kind: .running, host: host, directory: folder,
                                 title: "Run " + label, work: WorkUpdate(taskLabel: label)))
        signal(SIGPIPE, SIG_IGN)
        let signals = [SIGINT, SIGHUP, SIGTERM].map { code in
            signal(code, { _ in })
            let source = DispatchSource.makeSignalSource(signal: code, queue: .global())
            source.setEventHandler { commandRunner.stop() }
            source.resume()
            return source
        }
        do {
            let result = try commandRunner.run(words, in: folder, tee: true, environment: ProcessInfo.processInfo.environment)
            signals.forEach { $0.cancel() }
            let kind: Event.Kind = result.stopped ? .interrupted : (result.status == 0 ? .finished : .failed)
            let update = result.stopped ? nil : WorkUpdate.command(command, output: result.text, exit: Int(result.status),
                                                                   folder: folder, watched: true)
            try? store.publish(Event(key: key, kind: kind, host: host, directory: folder,
                                     detail: result.stopped ? "Cancelled" : "Exit \(result.status)", work: update))
            exit(result.stopped ? 130 : result.status)
        } catch is CancellationError {
            try? store.publish(Event(key: key, kind: .interrupted, host: host, directory: folder, detail: "Cancelled"))
            exit(130)
        } catch {
            signals.forEach { $0.cancel() }
            try? store.publish(Event(key: key, kind: .failed, host: host, directory: folder,
                                     detail: "Couldn’t start the program"))
            fputs("OrbitCue couldn’t run the program. Check the command and its path.\n", stderr)
            exit(127)
        }
    }
}
