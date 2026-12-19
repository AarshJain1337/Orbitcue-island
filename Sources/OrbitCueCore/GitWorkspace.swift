import Foundation

public struct ChangeFile: Equatable, Identifiable, Sendable {
    public let path: String
    public var state: String
    public var added: Int
    public var removed: Int
    public var binary: Bool
    public var id: String { path }
    public var staged: Bool { state.first != " " && state.first != "?" }
    public var untracked: Bool { state == "??" }
    public var status: String {
        if untracked { return "New" }
        if state.contains("U") || ["AA", "DD"].contains(state) { return "Conflict" }
        if state.contains("D") { return "Deleted" }
        if state.contains("A") { return "Added" }
        return "Modified"
    }
    public init(path: String, state: String, added: Int = 0, removed: Int = 0, binary: Bool = false) {
        self.path = path
        self.state = state
        self.added = added
        self.removed = removed
        self.binary = binary
    }
}

public struct Changes: Equatable, Sendable {
    public struct Delta: Equatable, Sendable {
        public let added: Int
        public let removed: Int
    }
    public let root: String
    public let branch: String
    public let files: [ChangeFile]
    public let hasHiddenChanges: Bool
    public var added: Int { files.reduce(0) { $0 + $1.added } }
    public var removed: Int { files.reduce(0) { $0 + $1.removed } }
    public init(root: String, branch: String, files: [ChangeFile], hasHiddenChanges: Bool = false) {
        self.root = root
        self.branch = branch
        self.files = files
        self.hasHiddenChanges = hasHiddenChanges
    }

    /// Count current tracked changes to the observed files only. This is a
    /// working-tree comparison, not an attribution of every line to one agent.
    public func delta(observed: [String], in directory: String) -> Delta? {
        guard ProjectPath.contains(directory, in: root), !observed.isEmpty else { return nil }
        let subset = Set(observed.compactMap { value -> String? in
            guard let file = ProjectPath.relative(value, to: directory) else { return nil }
            return ProjectPath.relative(directory + "/" + file, to: root)
        })
        let matching = files.filter { !$0.binary && !$0.untracked && subset.contains($0.path) }
        let added = matching.reduce(0) { $0 + $1.added }
        let removed = matching.reduce(0) { $0 + $1.removed }
        guard added != 0 || removed != 0 else { return nil }
        return Delta(added: added, removed: removed)
    }
}

/// Read-only comparisons. No refresh of the index, checkout, staging, remote
/// queries, user diff tools or pager. NUL separation preserves spaces and tabs.
public struct GitWorkspace: Sendable {
    private let folder: String
    private let filter: ProjectFilter

    public init(folder: String, excluding filter: ProjectFilter = ProjectFilter()) {
        self.folder = folder
        self.filter = filter
    }

    // Lazily resolve only the ignore path on the first Git worker. Never load
    // the user's execution settings into a project status or diff process.
    private static let globalExcludes: [String] = {
        let env = ProcessInfo.processInfo.environment
        let home = env["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        guard home.hasPrefix("/") else { return [] }
        let xdg = env["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? home + "/.config"
        // --global may skip the XDG config when ~/.gitconfig exists.
        let files = env["GIT_CONFIG_GLOBAL"].map { [$0] } ?? [home + "/.gitconfig", xdg + "/git/config"]
        var path = xdg + "/git/ignore"
        for file in files where file.hasPrefix("/") && FileManager.default.fileExists(atPath: file) {
            let args = ["/usr/bin/git", "--no-pager", "config", "--file", file, "--includes",
                        "--path", "--null", "--get", "core.excludesFile"]
            guard let result = try? LocalCommand().run(args, in: home, timeout: 2, limit: 8192, stderr: false,
                environment: ["HOME": home, "XDG_CONFIG_HOME": xdg, "PATH": "/usr/bin:/bin",
                              "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
                              "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0"]),
                  result.status == 0, !result.truncated, result.output.last == 0,
                  let value = String(data: result.output.dropLast(), encoding: .utf8), !value.contains("\0")
            else { continue }
            path = value
            break
        }
        return ["-c", "core.excludesFile=" + path]
    }()

    private func git(_ args: [String], at root: String, limit: Int = 1_048_576,
                     allowFailure: Bool = false) throws -> String {
        let data = try gitData(args, at: root, limit: limit, allowFailure: allowFailure)
        guard let output = String(data: data, encoding: .utf8) else { throw DeveloperError.badResponse }
        return output
    }

    private func gitData(_ args: [String], at root: String, limit: Int = 1_048_576,
                         allowFailure: Bool = false) throws -> Data {
        let options = ["/usr/bin/git", "--no-pager", "--literal-pathspecs", "-c", "core.fsmonitor=false",
                       "-c", "core.untrackedCache=false", "-c", "color.ui=false", "-c", "diff.renames=false",
                       "-c", "core.hooksPath=/dev/null"]
        let result = try LocalCommand().run(options + args, in: root, timeout: 6, limit: limit,
                                            keepTail: false, stderr: false, environment: [
            "PATH": "/usr/bin:/bin", "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "LC_ALL": "C",
            "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "", "GIT_ATTR_NOSYSTEM": "1"
        ])
        if result.truncated { throw DeveloperError.tooLarge }
        if result.status != 0 { if allowFailure { return Data() }; throw DeveloperError.commandFailed }
        return result.output
    }

    /// Even status can invoke clean/process drivers from local config, including
    /// includes and worktree settings. Query names only. Fail closed if a key
    /// cannot safely be expressed as a Git command-line override.
    private func disableDrivers(at root: String) throws -> [String] {
        let names = try git(["config", "--includes", "--null", "--name-only", "--list"], at: root)
        var overrides: [String] = []
        for key in names.split(separator: "\0") where key.hasPrefix("filter.") {
            guard let last = key.lastIndex(of: ".") else { continue }
            let setting = key[key.index(after: last)...]
            guard ["clean", "smudge", "process", "required"].contains(setting) else { continue }
            guard !key.contains("="), !key.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  overrides.count < 512 else { throw DeveloperError.badResponse }
            overrides += ["-c", String(key) + (setting == "required" ? "=false" : "=")]
        }
        return overrides
    }

    private func root() throws -> String {
        guard let base = ProjectPath.folder(folder, excluding: filter) else { throw DeveloperError.invalidProject }
        let raw = try git(["rev-parse", "--show-toplevel"], at: base, limit: 8192, allowFailure: true)
        guard !raw.isEmpty, let path = ProjectPath.folder(String(raw.dropLast()), excluding: filter),
              ProjectPath.contains(base, in: path) else { throw DeveloperError.notGit }
        return path
    }

    private let diff = ["diff", "--no-renames", "--no-ext-diff", "--no-textconv", "--ignore-submodules=all"]

    private func baseRevision(at root: String) throws -> [String] {
        let head = try git(["rev-parse", "--verify", "HEAD"], at: root, limit: 100, allowFailure: true)
        if !head.isEmpty { return ["HEAD"] }
        // Git's empty tree provides a consistent baseline in an unborn repo.
        let empty = try git(["hash-object", "-t", "tree", "--stdin"], at: root, limit: 100)
        return [empty.trimmingCharacters(in: .newlines)]
    }

    public func scan() throws -> Changes {
        let path = try root()
        let scope = try subfolder(in: path)
        let safe = try disableDrivers(at: path)
        let list = try git(safe + Self.globalExcludes + ["status", "--porcelain=v1", "--no-renames", "--untracked-files=all",
                            "--ignore-submodules=all", "-z", "--", scope], at: path)
        let label = try git(["symbolic-ref", "--short", "-q", "HEAD"], at: path, limit: 2048, allowFailure: true)
        let branch = label.isEmpty ? try git(["rev-parse", "--short", "HEAD"], at: path, limit: 100) : label
        let records = list.split(separator: "\0")
        let visible = records.compactMap { record -> ChangeFile? in
            guard record.count > 3 else { return nil }
            let name = String(record.dropFirst(3))
            guard !filter.excludes(path + "/" + name), !ProjectPath.sensitive(name),
                  ProjectPath.relative(name, to: path) == name else { return nil }
            return ChangeFile(path: name, state: String(record.prefix(2)))
        }
        var files: [ChangeFile] = []
        var batch = visible[...]
        var base: [String]?
        while !batch.isEmpty {
            // Bound both the argument list and the combined pointer data.
            var bytes = 0
            let group = batch.prefix(512).prefix { item in
                bytes += item.path.utf8.count + 1
                return bytes <= 64_000
            }
            batch = batch.dropFirst(group.count)
            let lfs = try lfsPaths(group.map(\.path), at: path)
            let hydrated = try cleanLFS(group.filter { lfs.contains($0.path) && [" M", "AM", "MM"].contains($0.state) },
                                        at: path, safe: safe)
            let ordinary = group.filter { !$0.untracked && !lfs.contains($0.path) }.map(\.path)
            var sizes: [String: (Int, Int, Bool)] = [:]
            if !ordinary.isEmpty {
                if base == nil { base = try baseRevision(at: path) }
                let args = safe + diff + ["--numstat", "-z"] + (base ?? []) + ["--"] + ordinary
                let stats = try git(args, at: path)
                for record in stats.split(separator: "\0") {
                    let fields = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                    guard fields.count == 3 else { continue }
                    sizes[String(fields[2])] = (Int(fields[0]) ?? 0, Int(fields[1]) ?? 0, fields[0] == "-")
                }
            }
            for var file in group {
                if lfs.contains(file.path) {
                    file.binary = true
                    if hydrated.contains(file.path) {
                        guard file.staged else { continue }
                        file.state = String(file.state.prefix(1)) + " "
                    }
                } else if let size = sizes[file.path] {
                    (file.added, file.removed, file.binary) = size
                }
                files.append(file)
            }
        }
        return Changes(root: path, branch: branch.trimmingCharacters(in: .newlines), files: files,
                       hasHiddenChanges: records.count > visible.count)
    }

    private func lfsPaths(_ names: [String], at path: String) throws -> Set<String> {
        let raw = try git(["check-attr", "-z", "filter", "--"] + names, at: path)
        let fields = raw.split(separator: "\0", omittingEmptySubsequences: false)
        guard fields.count == 3 * names.count + 1 else { throw DeveloperError.badResponse }
        return Set(names.indices.compactMap { fields[3 * $0 + 2] == "lfs" ? names[$0] : nil })
    }

    private func cleanLFS(_ files: [ChangeFile], at path: String, safe: [String]) throws -> Set<String> {
        guard !files.isEmpty else { return [] }
        let format = "--format=%(objectmode) %(objectsize) %(objectname) %(stage) %(path)"
        let index = try git(["ls-files", "-z", format, "--"] + files.map(\.path), at: path)
        let candidates = index.split(separator: "\0").compactMap(GitLFS.Candidate.init)
        guard !candidates.isEmpty else { return [] }
        // Plain blobs are concatenated in argument order. Use only the validated
        // IDs of small index entries, never the contents of the LFS object store.
        let args = safe + ["show", "--no-ext-diff", "--no-textconv"] + candidates.map(\.oid) + ["--"]
        let blobs = try gitData(args, at: path)
        guard blobs.count == candidates.reduce(0, { $0 + $1.count }) else { return [] }
        var offset = 0
        var clean = Set<String>()
        for item in candidates {
            defer { offset += item.count }
            guard let url = ProjectPath.file(item.path, under: path, excluding: filter),
                  let pointer = GitLFS(blobs[offset..<(offset + item.count)]) else { continue }
            if try pointer.matches(url, executable: item.executable) { clean.insert(item.path) }
        }
        return clean
    }

    private func subfolder(in root: String) throws -> String {
        guard let base = ProjectPath.folder(folder, excluding: filter) else { throw DeveloperError.invalidProject }
        if root == base { return "." }
        guard let name = ProjectPath.relative(base, to: root) else { throw DeveloperError.invalidProject }
        return name
    }

    public func patch(for file: ChangeFile, in snapshot: Changes) throws -> String {
        guard snapshot.files.contains(file), !file.binary, !ProjectPath.sensitive(file.path),
              !filter.excludes(snapshot.root + "/" + file.path), try root() == snapshot.root,
              ProjectPath.relative(file.path, to: snapshot.root) == file.path else { throw DeveloperError.forbiddenFile }
        let scope = try subfolder(in: snapshot.root)
        guard scope == "." || ProjectPath.contains(file.path, in: scope),
              try lfsPaths([file.path], at: snapshot.root).isEmpty else { throw DeveloperError.forbiddenFile }
        let content: String
        if file.untracked {
            guard let url = ProjectPath.file(file.path, under: snapshot.root, excluding: filter),
                  let handle = try? FileHandle(forReadingFrom: url) else { throw DeveloperError.forbiddenFile }
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 48_001) ?? Data()
            if data.count > 48_000 { throw DeveloperError.tooLarge }
            guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { throw DeveloperError.forbiddenFile }
            content = text.split(separator: "\n", omittingEmptySubsequences: false).map { "+" + $0 }.joined(separator: "\n")
        } else {
            let safe = try disableDrivers(at: snapshot.root)
            content = try git(safe + diff + ["--unified=3"] + baseRevision(at: snapshot.root) + ["--", file.path],
                              at: snapshot.root, limit: 48_000)
        }
        if content.isEmpty { return "No net text changes against HEAD." }
        return PrivateText.redact(content, folder: snapshot.root, limit: 48_000)
    }
}
