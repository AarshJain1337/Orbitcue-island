import AppKit
import Foundation
import OrbitCueCodex

enum SharedDesktop {
    private static let profile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/OrbitCue/Codex Shared Profile")

    @MainActor static var running: NSRunningApplication? {
        let lock = profile.appendingPathComponent("SingletonLock")
        guard let link = try? FileManager.default.destinationOfSymbolicLink(atPath: lock.path),
              let suffix = link.split(separator: "-").last, let pid = Int32(suffix),
              let app = NSRunningApplication(processIdentifier: pid),
              app.bundleIdentifier == "com.openai.codex", !app.isTerminated else { return nil }
        return app
    }

    @MainActor static func launch(startDaemon: Bool, thread: String? = nil) async throws {
        guard let executable = CodexConnection.executable() else { throw LaunchError.noCLI }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex"),
              let launcher = Bundle.main.url(forResource: "open-codex-shared", withExtension: "sh") else {
            throw LaunchError.noApp
        }
        if !startDaemon, thread == nil, let instance = running {
            instance.activate(options: [])
            return
        }
        var arguments = [launcher.path]
        if let thread, UUID(uuidString: thread) != nil { arguments.append("codex://threads/" + thread) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["ORBITCUE_CODEX_APP"] = app.path
        environment["ORBITCUE_CODEX_CLI"] = startDaemon ? executable.path : nil
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let status = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
            process.terminationHandler = { child in continuation.resume(returning: child.terminationStatus) }
            do { try process.run() }
            catch { continuation.resume(throwing: error) }
        }
        guard status == 0 else { throw LaunchError.failed }
    }

    enum LaunchError: LocalizedError {
        case noCLI, noApp, failed
        var errorDescription: String? {
            switch self {
            case .noCLI: "Install Codex or ChatGPT Desktop to start the local server."
            case .noApp: "Install ChatGPT Desktop and open the packaged OrbitCue app."
            case .failed: "Couldn’t open shared Desktop. Check the local Codex daemon and retry."
            }
        }
    }
}
