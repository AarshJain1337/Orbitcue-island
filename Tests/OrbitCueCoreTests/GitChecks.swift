import Foundation
import OrbitCueCore

extension OrbitCueCoreTests {
    func git(_ args: [String], in root: URL) throws {
        let options = ["/usr/bin/git", "-c", "user.name=Fixture", "-c", "user.email=fixture@localhost",
                       "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false"]
        let result = try LocalCommand().run(options + args, in: root.path, timeout: 6, environment: [
            "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"
        ])
        checkEqual(result.status, 0)
    }

    func testGitFiltersAreInert() throws {
        try withDirectory { temporary in
            let root = temporary.resolvingSymlinksInPath()
            let workspace = GitWorkspace(folder: root.path)
            let marker = root.appendingPathComponent("driver-ran")
            try git(["init", "-q"], in: root)
            try Data("*.txt filter=demo.v1 diff=other\n".utf8).write(to: root.appendingPathComponent(".gitattributes"))
            let file = root.appendingPathComponent("notes.txt")
            try Data("one\n".utf8).write(to: file)
            try git(["add", "--", ".gitattributes", "notes.txt"], in: root)
            try git(["commit", "-qm", "base"], in: root)
            try Data("changed\n".utf8).write(to: file)
            let command = "/usr/bin/touch driver-ran && /bin/cat"
            for key in ["filter.demo.v1.clean", "diff.other.textconv", "diff.other.command"] {
                try git(["config", "--local", key, command], in: root)
            }
            try git(["config", "--local", "filter.demo.v1.required", "true"], in: root)
            let snapshot = try workspace.scan()
            checkFalse(FileManager.default.fileExists(atPath: marker.path))
            let path = try unwrap(snapshot.files.first)
            checkEqual(path.added, 1)
            try git(["config", "--local", "filter.demo.v1.process", "/usr/bin/touch driver-ran"], in: root)
            check(try workspace.patch(for: path, in: snapshot).contains("+changed"))
            checkFalse(FileManager.default.fileExists(atPath: marker.path))
        }
    }

    func testGitGlobalExcludes() throws {
        try withDirectory { temporary in
            let home = temporary.resolvingSymlinksInPath()
            let repo = home.appendingPathComponent("workspace")
            let xdg = home.appendingPathComponent("XDG settings")
            let manager = FileManager.default
            for path in [repo, xdg.appendingPathComponent("git"), home.appendingPathComponent(".config/git")] {
                try manager.createDirectory(at: path, withIntermediateDirectories: true)
            }
            try git(["init", "-q"], in: repo)
            for name in [".DS_Store", "project.idea", "visible.swift", "default.tmp"] {
                try Data("fixture\n".utf8).write(to: repo.appendingPathComponent(name))
            }

            // Resolve once per app process. Each launch has its own global configuration.
            func files(customXDG: Bool = true) throws -> [String] {
                var environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "PATH": "/usr/bin:/bin"]
                if customXDG { environment["XDG_CONFIG_HOME"] = xdg.path }
                let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
                let result = try LocalCommand().run([executable, "--git-status-fixture"],
                    in: repo.path, timeout: 10, environment: environment)
                checkEqual(result.status, 0)
                return result.text.split(separator: "\n").map(String.init).sorted()
            }

            let global = home.appendingPathComponent(".gitconfig")
            let settings = "[core]\n\texcludesFile = ~/my global ignores\n\tfsmonitor = ./must-not-run\n"
            let marker = repo.appendingPathComponent("unexpected")
            let hook = repo.appendingPathComponent("must-not-run")
            try Data("#!/bin/sh\n/usr/bin/touch unexpected\n".utf8).write(to: hook)
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
            try Data("must-not-run\n".utf8).write(to: repo.appendingPathComponent(".git/info/exclude"))
            try Data(settings.utf8).write(to: global)
            try Data(".DS_Store\n*.idea\n".utf8).write(to: home.appendingPathComponent("my global ignores"))
            try Data("default.tmp\n".utf8).write(to: xdg.appendingPathComponent("git/ignore"))
            try Data("project.idea\n".utf8).write(to: home.appendingPathComponent(".config/git/ignore"))
            checkEqual(try files(), ["default.tmp", "visible.swift"])
            try Data("[color]\n\tui = always\n".utf8).write(to: global)
            checkEqual(try files(), [".DS_Store", "project.idea", "visible.swift"])
            checkEqual(try files(customXDG: false), [".DS_Store", "default.tmp", "visible.swift"])
            try Data(settings.utf8).write(to: xdg.appendingPathComponent("git/config"))
            checkEqual(try files(), ["default.tmp", "visible.swift"])
            checkFalse(manager.fileExists(atPath: marker.path))
        }
    }
}
