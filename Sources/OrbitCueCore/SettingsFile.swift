import Darwin
import Foundation

/// A provider settings file may contain secrets. Create every local copy with
/// private permissions, and make the backups before replacing the live file.
package enum SettingsFile {
    private static let keep = 5

    enum Issue: LocalizedError {
        case unsafe, backup, changed
        var errorDescription: String? {
            switch self {
            case .unsafe: "File unchanged. OrbitCue can edit only regular settings files."
            case .backup: "File unchanged. Couldn’t create a private settings backup."
            case .changed: "The settings changed during this edit. Retry with the latest version."
            }
        }
    }

    package static func save(_ object: [String: Any], to url: URL, replacing previous: Data?) throws {
        guard let bytes = try SettingsJSON.encode(object, replacing: previous) else { return }
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard let previous else {
            try create(bytes, at: url)
            return
        }

        // Serialize concurrent OrbitCue writers. Recheck the file by path too,
        // since editors often replace its inode rather than modifying in place.
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ELOOP { throw Issue.unsafe }
            throw Issue.changed
        }
        defer { close(fd) }
        var original = stat()
        guard fstat(fd, &original) == 0, original.st_mode & S_IFMT == S_IFREG else { throw Issue.unsafe }
        func verifyOriginal() throws {
            var current = stat()
            guard lstat(url.path, &current) == 0, current.st_dev == original.st_dev,
                  current.st_ino == original.st_ino, try Data(contentsOf: url) == previous
            else { throw Issue.changed }
        }
        try verifyOriginal()

        let staging = folder.appendingPathComponent(".orbitcue-" + UUID().uuidString + ".orbitcue-backup")
        try create(bytes, at: staging, mode: original.st_mode & 0o777)
        defer { unlink(staging.path) }
        let permanent = url.appendingPathExtension("orbitcue-backup")
        let snapshot = url.appendingPathExtension(timestamp() + ".orbitcue-backup")
        do {
            var info = stat()
            if lstat(permanent.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFREG else { throw Issue.backup }
            } else {
                guard errno == ENOENT else { throw Issue.backup }
                try create(previous, at: permanent)
            }
            try create(previous, at: snapshot)
        } catch { throw Issue.backup }

        do {
            try verifyOriginal()
            guard rename(staging.path, url.path) == 0 else { throw posixError() }
        } catch {
            unlink(snapshot.path)
            throw error
        }
        prune(for: url)
    }

    private static func create(_ data: Data, at url: URL, mode: mode_t = 0o600) throws {
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw posixError() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            guard fchmod(fd, mode) == 0 else { throw posixError() }
            try file.synchronize()
            try file.close()
        } catch {
            unlink(url.path)
            throw error
        }
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func timestamp() -> String {
        var time = timespec()
        clock_gettime(CLOCK_REALTIME, &time)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        let stamp = formatter.string(from: Date(timeIntervalSince1970: Double(time.tv_sec)))
        return stamp + String(format: ".%09dZ-", Int32(time.tv_nsec)) + UUID().uuidString.prefix(8)
    }

    private static func prune(for url: URL) {
        let folder = url.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        let prefix = url.lastPathComponent + "."
        let pattern = #"^[0-9]{8}T[0-9]{6}\.[0-9]{9}Z-[A-F0-9]{8}\.orbitcue-backup\z"#
        let snapshots = names.filter { name in
            guard name.hasPrefix(prefix),
                  name.dropFirst(prefix.count).range(of: pattern, options: .regularExpression) != nil else { return false }
            var info = stat()
            return lstat(folder.appendingPathComponent(name).path, &info) == 0
                && info.st_mode & S_IFMT == S_IFREG && info.st_uid == geteuid()
        }
        for name in snapshots.sorted().dropLast(keep) {
            unlink(folder.appendingPathComponent(name).path)
        }
    }
}
