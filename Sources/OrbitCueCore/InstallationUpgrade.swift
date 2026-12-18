import Foundation

/// Compatibility identifiers from the original beta. They are read only when
/// adopting a previous installation. New files and commands use OrbitCue.
public enum InstallationUpgrade {
    public static let previousFolder = "Nova Island"
    package static let previousHook = "NOVA_ISLAND_HOOK=1 "
    package static let previousStatus = "NOVA_ISLAND_STATUS=1 "
    package static let previousAgent = "nova-island"

    public static func adopt(from source: URL, into store: LocalStore, defaults: UserDefaults,
                             preferences: [String: Any]) throws {
        guard !defaults.bool(forKey: "importedPreviousInstall") else { return }
        try store.prepare()
        let files = FileManager.default
        if files.fileExists(atPath: source.path) {
            let attributes = try files.attributesOfItem(atPath: source.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw CocoaError(.fileReadNoPermission)
            }
            // Exclusions must be in place before the first activity or usage read.
            // Don't copy pending approvals, messages, or stale channel heartbeats.
            for name in ["excluded-projects.txt", "recent.json", "usage.json"] {
                let old = source.appendingPathComponent(name)
                let target = store.root.appendingPathComponent(name)
                guard !files.fileExists(atPath: target.path), files.fileExists(atPath: old.path) else { continue }
                let attrs = try files.attributesOfItem(atPath: old.path)
                guard attrs[.type] as? FileAttributeType == .typeRegular else {
                    throw CocoaError(.fileReadNoPermission)
                }
                try files.copyItem(at: old, to: target)
                try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            }
        }
        for key in ["period", "hoverEnabled", "collectHistory", "codexLive"] {
            if defaults.object(forKey: key) == nil, let value = preferences[key] {
                defaults.set(value, forKey: key)
            }
        }
        defaults.set(true, forKey: "importedPreviousInstall")
    }

    public static func adoptIfNeeded(store: LocalStore) throws {
        guard ProcessInfo.processInfo.environment["ORBITCUE_DATA"] == nil,
              Bundle.main.bundleIdentifier == "dev.orbitcue.mac" else { return }
        let defaults = UserDefaults.standard
        let root = store.root.deletingLastPathComponent().appendingPathComponent(previousFolder)
        try adopt(from: root, into: store, defaults: defaults,
                  preferences: defaults.persistentDomain(forName: "dev.novaisland.mac") ?? [:])
    }
}
