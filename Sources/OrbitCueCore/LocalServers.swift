import Darwin
import Foundation

public struct LocalServer: Equatable, Identifiable, Sendable {
    public let pid: Int32
    public let birth: UInt64
    public let name: String
    public let port: Int
    public let folder: String
    public let host: String
    public var id: String { "\(pid)-\(birth)-\(port)" }
    public var address: String { "http://" + (host == "::1" ? "[::1]" : "127.0.0.1") + ":\(port)" }
    public var url: URL? { URL(string: address) }

    public init(pid: Int32, birth: UInt64, name: String, port: Int, folder: String, host: String) {
        self.pid = pid
        self.birth = birth
        self.name = name
        self.port = port
        self.folder = folder
        self.host = host
    }
    public var isDeveloperTool: Bool {
        let n = name.lowercased()
        return ["node", "deno", "bun", "php", "ruby", "java", "dotnet", "rails", "nginx", "http-server",
                "vite", "uvicorn", "flask", "gunicorn", "go", "cargo", "puma", "wrangler", "rackup",
                "webpack", "yarn", "npm", "pnpm", "swift", "mix", "beam.smp", "caddy", "workerd",
                "server"].contains(n) || n.hasPrefix("python") || n.hasPrefix("next-server") || n.hasPrefix("node-")
    }
}

public enum LocalServers {
    private static func identity(_ pid: Int32) -> (UInt64, String)? {
        guard pid > 1, pid != getpid() else { return nil }
        var bsd = proc_bsdinfo()
        let count = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, count) == count,
              bsd.pbi_uid == getuid(), bsd.pbi_ruid == getuid() else { return nil }
        var record = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &record, size) == size else { return nil }
        let cwd = withUnsafeBytes(of: &record.pvi_cdir.vip_path) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        guard cwd.hasPrefix("/") else { return nil }
        // Darwin reports /private/var but Foundation uses /var for the same
        // directory. Normalize the alias without enumerating the directory.
        let path = (cwd as NSString).standardizingPath
        return (UInt64(bsd.pbi_start_tvsec) * 1_000_000 + UInt64(bsd.pbi_start_tvusec), path)
    }

    /// Passive process metadata only. Never connect to a port, request an
    /// endpoint, or inspect command-line arguments and environment variables.
    public static func scan(excluding filter: ProjectFilter = ProjectFilter()) throws -> [LocalServer] {
        let cmd = ["/usr/sbin/lsof", "-nP", "+c", "0", "-a", "-u", String(getuid()),
                   "-iTCP", "-sTCP:LISTEN", "-Fpcn"]
        let result = try LocalCommand().run(cmd, in: "/", timeout: 4, limit: 512_000, keepTail: false, stderr: false)
        guard !result.truncated, result.status == 0 || result.status == 1 else { throw DeveloperError.commandFailed }
        var pid: Int32?
        var name = ""
        var owner: (UInt64, String)?
        var entries = [String: LocalServer]()
        for line in result.text.split(separator: "\n") {
            let field = String(line.dropFirst())
            switch line.first {
            case "p":
                pid = Int32(field)
                owner = nil
                name = ""
            case "c": name = String(field.prefix(60))
            case "n":
                guard let pid, !name.isEmpty, let colon = field.lastIndex(of: ":"),
                      let port = Int(field[field.index(after: colon)...]), (1...65535).contains(port) else { continue }
                let host = String(field[..<colon])
                guard ["127.0.0.1", "*", "[::1]", "[::]", "0.0.0.0"].contains(host) else { continue }
                if owner == nil { owner = identity(pid) }
                guard let (birth, folder) = owner, !filter.excludes(folder) else { continue }
                let server = LocalServer(pid: pid, birth: birth, name: name, port: port, folder: folder,
                                         host: host == "[::1]" || host == "[::]" ? "::1" : "127.0.0.1")
                if entries[server.id] == nil || server.host == "127.0.0.1" { entries[server.id] = server }
            default: break
            }
        }
        return entries.values.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }

    /// Called only after an explicit confirmation for an external dev process.
    /// The UID, start time, socket, cwd and process name must still match.
    public static func stop(_ expected: LocalServer, excluding filter: ProjectFilter) throws {
        guard expected.isDeveloperTool, !filter.excludes(expected.folder), expected.pid > 1,
              expected.pid != getpid(), expected.pid != getppid(), expected.birth != 0,
              try scan(excluding: filter).contains(expected),
              let (birth, folder) = identity(expected.pid), expected.birth == birth, expected.folder == folder,
              Darwin.kill(expected.pid, SIGTERM) == 0 else { throw DeveloperError.serverChanged }
    }
}
