import CryptoKit
import Foundation
import OrbitCueCore

extension OrbitCueCoreTests {
    func testGitLFS() throws {
        try withDirectory { temporary in
            let root = temporary.resolvingSymlinksInPath()
            let workspace = GitWorkspace(folder: root.path)
            let asset = root.appendingPathComponent("media image.dat")
            let first = Data("hydrated bytes\n".utf8)
            let second = Data("different data\n".utf8)
            checkEqual(first.count, second.count)
            func stagePointer(_ data: Data) throws {
                let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                let pointer = "version https://git-lfs.github.com/spec/v1\noid sha256:\(hash)\nsize \(data.count)\n"
                try Data(pointer.utf8).write(to: asset)
                try git(["add", "--", asset.lastPathComponent], in: root)
            }
            try git(["init", "-q"], in: root)
            try git(["config", "core.filemode", "true"], in: root)
            let attrs = root.appendingPathComponent(".gitattributes")
            try Data("*.dat filter=lfs diff=lfs merge=lfs -text\n".utf8).write(to: attrs)
            try git(["add", ".gitattributes"], in: root)
            try stagePointer(first)
            try git(["commit", "-qm", "LFS pointer"], in: root)
            try first.write(to: asset)
            let clean = try workspace.scan()
            check(clean.files.isEmpty)
            checkFalse(clean.hasHiddenChanges)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: asset.path)
            checkEqual(try workspace.scan().files.map(\.path), [asset.lastPathComponent])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: asset.path)
            try second.write(to: asset)
            let modified = try workspace.scan()
            let file = try unwrap(modified.files.first)
            check(file.binary && !file.staged)
            checkEqual(modified.added + modified.removed, 0)
            checkNil(try? workspace.patch(for: file, in: modified))
            try stagePointer(second)
            try second.write(to: asset)
            let staged = try unwrap(workspace.scan().files.first)
            checkEqual(staged.state, "M ")
            check(staged.binary)
            try first.write(to: asset)
            checkEqual(try workspace.scan().files.first?.state, "MM")
            try FileManager.default.removeItem(at: asset)
            let deleted = try unwrap(workspace.scan().files.first)
            checkEqual(deleted.status, "Deleted")
            check(deleted.binary)
        }
    }

    func testGitMixedAssets() throws {
        try withDirectory { temporary in
            let root = temporary.resolvingSymlinksInPath()
            let workspace = GitWorkspace(folder: root.path)
            try git(["init", "-q"], in: root)
            try Data("*.bin filter=lfs -text\n".utf8).write(to: root.appendingPathComponent(".gitattributes"))
            let data = Data(repeating: 65, count: 1_048_579)
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let pointer = Data("version https://git-lfs.github.com/spec/v1\noid sha256:\(hash)\nsize \(data.count)\n".utf8)
            let paths = ["A.bin", "-example.bin", "name with spaces.bin"].map(root.appendingPathComponent)
            for path in paths { try pointer.write(to: path) }
            let ordinary = root.appendingPathComponent("source.txt")
            try Data("old\n".utf8).write(to: ordinary)
            try git(["add", "."], in: root)
            try git(["commit", "-qm", "mixed files"], in: root)
            let marker = root.appendingPathComponent("lfs-ran")
            try git(["config", "filter.lfs.clean", "/usr/bin/touch lfs-ran && /bin/cat"], in: root)
            try git(["config", "filter.lfs.required", "true"], in: root)
            for path in paths { try data.write(to: path) }
            try Data("new\ntext\n".utf8).write(to: ordinary)
            try Data("new asset\n".utf8).write(to: root.appendingPathComponent("new.bin"))
            let snapshot = try workspace.scan()
            checkEqual(snapshot.files.map(\.path).sorted(), ["new.bin", "source.txt"])
            checkEqual(snapshot.added, 2)
            checkEqual(snapshot.removed, 1)
            checkEqual(snapshot.files.first { $0.untracked }?.binary, true)
            checkEqual(try workspace.scan(), snapshot)
            checkFalse(FileManager.default.fileExists(atPath: marker.path))
        }
    }
}
