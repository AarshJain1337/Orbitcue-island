import Foundation

/// Builds without Sparkle only compare public version numbers. Installation is handled
/// by the EdDSA-verifying updater in distribution builds.
public enum SourceUpdates {
    public static let repository = "AarshJain1337/Orbitcue-island"
    public static let home = URL(string: "https://github.com/" + repository)!
    public static let guide = URL(string: home.absoluteString + "/blob/main/docs/GUIDE.md#update-or-remove-orbitcue")!

    /// Shown under Updates. Applies to the ZIP download and to source builds.
    package static func notice(automatic: Bool) -> String {
        automatic
            ? "OrbitCue checks GitHub hourly and shows new versions in the island. It doesn’t install them. Download the new version, or rebuild if you build from source."
            : "Use Check now to look for new versions on GitHub. OrbitCue doesn’t install them."
    }

    /// A push only announces an update when a version or build number advances.
    /// Never use remote text, download URLs or commands from the property list.
    package struct Release: Equatable, Sendable {
        package let version: String
        package let build: Int
        package var id: String { "\(version)+\(build)" }

        package init?(version: String, build: String) {
            guard let parts = SourceUpdates.version(version), (1...9).contains(build.utf8.count),
                  build.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(build), number > 0
            else { return nil }
            self.version = parts.map(String.init).joined(separator: ".")
            self.build = number
        }

        package init?(id: String) {
            let parts = id.components(separatedBy: "+")
            guard parts.count == 2 else { return nil }
            self.init(version: parts[0], build: parts[1])
        }

        package func newer(than installed: Release) -> Bool {
            version == installed.version ? build > installed.build : SourceUpdates.newer(version, than: installed.version)
        }

        package func label(comparedTo installed: Release) -> String {
            version == installed.version ? "\(version) (build \(build))" : version
        }
    }

    package static func release(from bytes: Data) throws -> Release {
        guard bytes.count < 64 * 1024,
              let info = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "dev.orbitcue.mac",
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String,
              let release = Release(version: version, build: build)
        else { throw DeveloperError.badResponse }
        return release
    }

    public static func version(_ raw: String) -> [Int]? {
        let text = raw.hasPrefix("v") ? String(raw.dropFirst()) : raw
        let parts = text.components(separatedBy: ".")
        guard (2...3).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.count <= 6 && $0.utf8.allSatisfy { (48...57).contains($0) } })
        else { return nil }
        return parts.compactMap(Int.init) + (parts.count == 2 ? [0] : [])
    }

    public static func newer(_ candidate: String, than current: String) -> Bool {
        guard let latest = version(candidate), let installed = version(current) else { return false }
        return installed.lexicographicallyPrecedes(latest)
    }

    public static func latest() async throws -> String {
        try await latestRelease().version
    }

    package static func latestRelease() async throws -> Release {
        guard let url = URL(string: "https://raw.githubusercontent.com/" + repository + "/main/Scripts/Info.plist")
        else { throw DeveloperError.badResponse }
        var request = HTTPRead.request(url)
        request.setValue("application/octet-stream, text/plain, */*", forHTTPHeaderField: "Accept")
        return try release(from: await HTTPRead.data(request))
    }
}
