import CryptoKit
import Darwin
import Foundation

/// Verify hydrated LFS files against the index without executing an LFS driver,
/// downloading an object, or considering the file contents as a text patch.
struct GitLFS {
    struct Candidate {
        let oid: String
        let path: String
        let count: Int
        let executable: Bool

        init?(_ record: Substring) {
            let fields = record.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false)
            guard fields.count == 5, fields[3] == "0", ["100644", "100755"].contains(fields[0]),
                  let size = Int(fields[1]), (1..<1024).contains(size),
                  [40, 64].contains(fields[2].count), fields[2].allSatisfy(\.isHexDigit) else { return nil }
            executable = fields[0] == "100755"
            count = size
            oid = String(fields[2])
            path = String(fields[4])
        }
    }

    private let sha256: String
    private let size: Int64

    init?(_ data: Data) {
        guard data.last == 10, let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count == 4, lines[0] == "version https://git-lfs.github.com/spec/v1",
              lines[1].hasPrefix("oid sha256:"), lines[2].hasPrefix("size "),
              let count = Int64(lines[2].dropFirst(5)), count > 0 else { return nil }
        let digest = lines[1].dropFirst("oid sha256:".count)
        guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else { return nil }
        sha256 = String(digest)
        size = count
    }

    // Repeated panel refreshes should not rehash large assets. The cache is
    // memory-only and keyed by file identity plus change and modification times.
    private static let digests: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 4096
        return cache
    }()

    func matches(_ url: URL, executable: Bool) throws -> Bool {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        func identity() -> NSString? {
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  (info.st_mode & S_IXUSR != 0) == executable, info.st_size == size else { return nil }
            let m = info.st_mtimespec, c = info.st_ctimespec
            return "\(info.st_dev):\(info.st_ino):\(size):\(m.tv_sec).\(m.tv_nsec):\(c.tv_sec).\(c.tv_nsec)" as NSString
        }
        guard let key = identity() else { return false }
        if let digest = Self.digests.object(forKey: key) { return digest as String == sha256 }
        var hash = SHA256()
        var bytes: Int64 = 0
        do {
            while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                bytes += Int64(chunk.count)
                guard bytes <= size else { return false }
                hash.update(data: chunk)
            }
        } catch is CancellationError { throw CancellationError() }
        catch { return false }
        guard bytes == size, identity() == key else { return false }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        Self.digests.setObject(digest as NSString, forKey: key)
        return digest == sha256
    }
}
