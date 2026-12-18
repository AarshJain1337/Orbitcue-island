import Foundation

/// Workspace and deployment connections are created explicitly in Dev.
public struct DeveloperProject: Codable, Identifiable, Equatable, Sendable {
    public enum Editor: String, Codable, CaseIterable, Sendable {
        case finder = "Finder", code = "VS Code", cursor = "Cursor", zed = "Zed", xcode = "Xcode"
    }
    public let id: UUID
    public var folder: String
    public var label = ""
    public var editor: Editor = .finder
    public var openTerminal = false
    public var openAgent = false
    public var launchEachAgent: Bool?
    public var launchServer = false
    public var server = ""
    public var serverPort: Int?
    public var checks = ""
    public var github = ""
    public var vercel = ""
    public var team = ""

    public init(folder: String, id: UUID = UUID()) {
        self.id = id
        self.folder = folder
    }
    public var name: String { label.isEmpty ? URL(fileURLWithPath: folder).lastPathComponent : label }
    public var hasTracking: Bool { !github.isEmpty || !vercel.isEmpty }

    public func validate() throws {
        guard folder.hasPrefix("/"), !folder.contains("\0"), folder != "/", label.utf8.count <= 120,
              !label.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !PrivateText.hasSecret(label), DeploymentFeed.valid(self) else { throw DeveloperError.badSettings }
        for command in [server, checks] where !command.isEmpty { _ = try DeveloperCommand.words(command) }
        if launchServer && server.isEmpty { throw DeveloperError.invalidCommand }
        if let serverPort, !(1...65535).contains(serverPort) { throw DeveloperError.invalidPort }
    }
}

public enum ProjectPath {
    /// Resolve only a specific directory selected by the user.
    public static func folder(_ path: String, excluding filter: ProjectFilter) -> String? {
        guard path.hasPrefix("/"), !path.contains("\0"), !filter.excludes(path) else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        guard url.path != "/", !filter.excludes(url.path),
              url.path != FileManager.default.homeDirectoryForCurrentUser.path,
              (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return nil }
        return url.path
    }

    /// Convert a provider filename to a project-relative path. Recheck
    /// containment and symlinks before opening a file.
    public static func relative(_ name: String, to root: String) -> String? {
        guard root.hasPrefix("/"), !name.isEmpty, name.utf8.count <= 2048,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        let base = (root as NSString).standardizingPath
        guard base != "/" else { return nil }
        let absolute = name.hasPrefix("/") ? name : base + "/" + name
        let normalized = (absolute as NSString).standardizingPath
        guard normalized.hasPrefix(base + "/") else { return nil }
        let relative = String(normalized.dropFirst(base.count + 1))
        guard !relative.isEmpty, !relative.split(separator: "/").contains(".git") else { return nil }
        return relative
    }

    public static func file(_ path: String, under root: String, excluding filter: ProjectFilter) -> URL? {
        guard !filter.excludes(path), let base = folder(root, excluding: filter),
              let relative = relative(path, to: root) ?? relative(path, to: base) else { return nil }
        let url = URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent(relative)
        let resolved = url.resolvingSymlinksInPath()
        guard resolved.path == url.path, resolved.path.hasPrefix(base + "/"), !filter.excludes(resolved.path),
              (try? resolved.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return resolved
    }

    public static func contains(_ path: String, in root: String) -> Bool {
        !root.isEmpty && root != "/" && (path == root || path.hasPrefix(root + "/"))
    }

    public static func sensitive(_ path: String) -> Bool {
        let leaf = (path as NSString).lastPathComponent.lowercased()
        let names = [".env", ".netrc", ".npmrc", ".pypirc", ".envrc", "id_rsa", "id_ed25519",
                     "credentials", "credentials.json", "auth.json", "secrets.json"]
        return names.contains(leaf) || leaf.hasPrefix(".env.") ||
            ["pem", "p8", "pfx", "p12", "key", "keychain", "keychain-db", "mobileprovision"].contains((leaf as NSString).pathExtension)
    }
}

public struct SavedClip: Identifiable, Equatable, Codable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case snippet = "Code", command = "Command", prompt = "Prompt", link = "Link"
    }
    public let id: UUID
    public var title: String
    public var text: String
    public var kind: Kind

    public init(title: String, text: String, kind: Kind, id: UUID = UUID()) {
        self.id = id
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.text = text
        self.kind = kind
    }
    public var displayTitle: String {
        if !title.isEmpty { return title }
        return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(75))
    }
    public var isValid: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            text.utf8.count <= 12_000 && title.utf8.count <= 180 &&
            !PrivateText.hasSecret(title) && !PrivateText.hasSecret(text)
    }
}

public struct DeveloperData: Codable, Equatable, Sendable {
    public var projects: [DeveloperProject] = []
    public var selected: UUID?
    public var clips: [SavedClip] = []
    public init() {}

    public mutating func save(_ project: DeveloperProject) throws {
        try project.validate()
        if let position = projects.firstIndex(where: { $0.id == project.id }) {
            guard projects[position].folder == project.folder else { throw DeveloperError.invalidProject }
            projects[position] = project
        } else {
            guard projects.count < 50, !projects.contains(where: { $0.folder == project.folder }) else {
                throw DeveloperError.invalidProject
            }
            projects.append(project)
        }
        selected = project.id
    }

    public mutating func save(_ clip: SavedClip) throws {
        guard clip.isValid else { throw DeveloperError.invalidClip }
        clips.removeAll { $0.id == clip.id }
        guard clips.count < 50 else { throw DeveloperError.clipLimit }
        clips.insert(clip, at: 0)
    }
}

public enum DeveloperError: LocalizedError {
    case invalidProject, invalidClip, clipLimit, invalidCommand, missingExecutable, notGit, commandFailed
    case timeout, tooLarge, forbiddenFile, serverChanged, badSettings, noCredentials, noAccess, badResponse, limit
    case invalidPort, portOccupied(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidProject: "Choose an available, included project folder. Save up to 50 distinct projects."
        case .invalidClip: "Use 1–12,000 bytes of text. Remove any credentials before saving."
        case .clipLimit: "You have 50 saved clips. Remove one before adding another."
        case .invalidCommand: "Use a program and arguments. Omit shell operators, secrets and redirects."
        case .missingExecutable: "Program unavailable. Use an absolute executable path in project settings."
        case .notGit: "This folder isn’t a Git working tree."
        case .commandFailed: "The command couldn’t run. Check the program and folder."
        case .timeout: "The operation took too long. Try refreshing."
        case .tooLarge: "This result is too large to show safely in the island."
        case .forbiddenFile: "This file is unavailable, excluded or sensitive."
        case .serverChanged: "That listener changed. Refresh and check its owner."
        case .invalidPort: "Enter a port between 1 and 65535 or leave it blank."
        case .portOccupied(let port): "Port \(port) is in use. Open Localhost to check its owner."
        case .badSettings: "Check your project name, repository and team ID. Enter tokens only in token fields."
        case .noCredentials: "Add a read token in project settings."
        case .noAccess: "Check the project name and the token’s read access."
        case .badResponse: "The provider returned an unexpected response."
        case .limit: "The provider’s request limit was reached. Try again later."
        }
    }
}

/// Parse saved commands into argv without invoking a shell or interpolating values.
public enum DeveloperCommand {
    public static func words(_ input: String) throws -> [String] {
        guard input.utf8.count <= 1_024, !PrivateText.hasSecret(input),
              !input.contains("\0"), !input.contains("\n"), !input.contains("\r") else { throw DeveloperError.invalidCommand }
        var result: [String] = []
        var word = ""
        var quote: Character?
        var escape = false
        var started = false
        for c in input {
            if escape {
                word.append(c)
                escape = false
            } else if c == "\\", quote != "'" {
                escape = true
                started = true
            } else if let mark = quote {
                if c == mark { quote = nil } else { word.append(c) }
            } else if c == "'" || c == "\"" {
                quote = c
                started = true
            } else if c == " " || c == "\t" {
                if started { result.append(word) }
                word = ""
                started = false
            } else {
                guard !"|&;><\u{60}$".contains(c) else { throw DeveloperError.invalidCommand }
                word.append(c)
                started = true
            }
        }
        if started { result.append(word) }
        guard !escape, quote == nil, let binary = result.first, !binary.isEmpty, !binary.contains("="),
              !binary.hasPrefix("-"), !binary.contains("/") || binary.hasPrefix("/") else { throw DeveloperError.invalidCommand }
        return result
    }

    public static var path: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let inherited = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
            .map(String.init).filter { $0.hasPrefix("/") }
        var seen = Set<String>()
        // Finder-launched apps do not run shell startup files. Include the
        // standard user shims and stable version-manager aliases explicitly.
        let userTools = ["/.local/bin", "/.bun/bin", "/.cargo/bin", "/.volta/bin", "/.asdf/shims",
                         "/.local/share/mise/shims", "/.local/share/fnm/aliases/default/bin",
                         "/Library/Application Support/fnm/aliases/default/bin", "/Library/pnpm"].map { home + $0 }
        return (inherited + userTools + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"])
            .filter { seen.insert($0).inserted }.joined(separator: ":")
    }

    public static func resolve(_ words: [String]) throws -> URL {
        guard let name = words.first, !name.isEmpty, !name.contains("\0") else { throw DeveloperError.invalidCommand }
        let candidates = name.contains("/") ? [name] : path.split(separator: ":").map { String($0) + "/" + name }
        guard let match = candidates.first(where: { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) })
        else { throw DeveloperError.missingExecutable }
        return URL(fileURLWithPath: match)
    }
}
