import Foundation

/// Source builds only compare public version numbers. Installation is handled
/// by the EdDSA-verifying updater in distribution builds.
public enum SourceUpdates {
    public static let repository = "AarshJain1337/Orbitcue-island"
    public static let home = URL(string: "https://github.com/" + repository)!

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
        guard let url = URL(string: "https://raw.githubusercontent.com/" + repository + "/main/Scripts/Info.plist")
        else { throw DeveloperError.badResponse }
        let bytes = try await HTTPRead.data(HTTPRead.request(url))
        guard bytes.count < 64 * 1024,
              let info = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "dev.orbitcue.mac",
              let candidate = info["CFBundleShortVersionString"] as? String, version(candidate) != nil
        else { throw DeveloperError.badResponse }
        return candidate
    }
}
