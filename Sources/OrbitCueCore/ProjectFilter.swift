import Foundation

/// Optional per-Mac exclusions. Filters are applied to tool metadata, never to project files.
public struct ProjectFilter: Equatable, Sendable {
    private var names: Set<String>
    public init(_ names: [String] = []) {
        self.names = Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") })
    }

    public func excludes(_ directory: String?) -> Bool {
        guard !names.isEmpty, let path = directory?.lowercased() else { return false }
        return names.contains { path.contains($0) }
    }

    func excludesClaudeFolder(_ encoded: String) -> Bool {
        let path = encoded.lowercased() + "-"
        return names.contains { entry in
            let slug = entry.replacingOccurrences(of: "[^a-z0-9]", with: "-", options: .regularExpression)
            return path.contains(slug)
        }
    }
}

extension LocalStore {
    public var exclusionFile: URL { root.appendingPathComponent("excluded-projects.txt") }

    public func projectFilter() -> ProjectFilter {
        guard let contents = try? String(contentsOf: exclusionFile, encoding: .utf8) else { return ProjectFilter() }
        return ProjectFilter(contents.components(separatedBy: .newlines))
    }
}
