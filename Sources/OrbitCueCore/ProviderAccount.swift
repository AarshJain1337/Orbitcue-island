import Foundation

/// Plan and provider-supplied account totals have a different scope from the
/// local, filtered token index. Never add them to per-project API estimates.
public struct CodexAccountActivity: Equatable {
    public let lifetimeTokens: Int?
    public let peakDailyTokens: Int?
    public let currentStreakDays: Int?
    public let date: Date

    public init?(_ response: [String: Any], date: Date = Date()) {
        guard let summary = response["summary"] as? [String: Any] else { return nil }
        func count(_ key: String) -> Int? {
            guard let value = summary[key] as? Int, value >= 0 else { return nil }
            return value
        }
        lifetimeTokens = count("lifetimeTokens")
        peakDailyTokens = count("peakDailyTokens")
        currentStreakDays = count("currentStreakDays")
        guard lifetimeTokens != nil || peakDailyTokens != nil || currentStreakDays != nil else { return nil }
        self.date = date
    }
}

public enum ClaudeAccount {
    /// Ask the installed CLI for its sign-in status without reading credential
    /// files. Decode only plan information and discard the command's output.
    public static func plan(from data: Data) -> String? {
        struct Status: Decodable {
            let loggedIn: Bool
            let subscriptionType: String?
            let planTier: String?
        }
        guard data.count <= 65_536, let status = try? JSONDecoder().decode(Status.self, from: data),
              status.loggedIn else { return nil }
        for value in [status.planTier, status.subscriptionType].compactMap({ $0?.lowercased() }) {
            switch value {
            case "pro", "max", "team", "enterprise", "free": return value.capitalized
            case "max_5x", "max5x", "max_5": return "Max 5×"
            case "max_20x", "max20x", "max_20": return "Max 20×"
            default: continue
            }
        }
        return nil
    }

    public static func readPlan() async -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let folders = [home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"] +
            (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let candidates = folders.filter { $0.hasPrefix("/") }.map { $0 + "/claude" }
        guard let executable = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.currentDirectoryURL = home
        task.arguments = ["auth", "status", "--json"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        for _ in 0..<40 {
            if Task.isCancelled { break }
            if !task.isRunning {
                guard task.terminationStatus == 0,
                      let output = try? pipe.fileHandleForReading.read(upToCount: 65_537) else { return nil }
                return plan(from: output)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if task.isRunning { task.terminate() }
        return nil
    }
}
