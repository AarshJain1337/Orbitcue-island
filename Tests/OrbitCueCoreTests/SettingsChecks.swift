import Foundation
import OrbitCueCore

extension OrbitCueCoreTests {
    func testCommentedSettings() throws {
        try withDirectory { root in
            let bridge = root.appendingPathComponent("test bridge")
            for tool in [Integration.claude, .codex] {
                let file = root.appendingPathComponent(tool.file)
                for source in [
                    "{\n  // preserve this explanation\n  \"other\": true\n}",
                    #"{ "hooks": { /* deploy manually */ "Stop": [] } }"#,
                    #"{ url: 'https://example.invalid', "a": "x\"y" /* note */ }"#
                ] {
                    let bytes = Data(source.utf8)
                    try bytes.write(to: file)
                    func refused(_ update: () throws -> Void) throws {
                        do { try update(); check(false) }
                        catch { check(error.localizedDescription.lowercased().contains("comment")) }
                        checkEqual(try Data(contentsOf: file), bytes)
                        checkFalse(FileManager.default.fileExists(atPath: file.appendingPathExtension("orbitcue-backup").path))
                    }
                    try refused { try tool.configure(enabled: true, at: file, bridge: bridge) }
                    if tool == .claude {
                        try refused { try Integration.enableClaudeUsage(at: file, bridge: bridge) }
                    }
                }
            }
        }
    }

    func testSettingsKeyOrder() throws {
        try withDirectory { root in
            let bridge = root.appendingPathComponent("test bridge")
            let file = root.appendingPathComponent("settings.json")
            let text = #"{ "zulu": {"second":"https://example.invalid/docs","first":"/* literal */"}, 'middle':'it\'s // fine', "hooks":{"Stop":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo \"//\""}]}],"Custom":[]}, "alpha":true, }"#
            try Data(text.utf8).write(to: file)
            try Integration.claude.configure(enabled: true, at: file, bridge: bridge)
            let configured = try String(contentsOf: file)
            func precedes(_ a: String, _ b: String) throws -> Bool {
                let first = try unwrap(configured.range(of: "\"" + a + "\""))
                let second = try unwrap(configured.range(of: "\"" + b + "\""))
                return first.lowerBound < second.lowerBound
            }
            check(try precedes("zulu", "middle"))
            check(try precedes("second", "first"))
            check(try precedes("Stop", "Custom"))
            check(try precedes("matcher", "command"))
            check(try precedes("hooks", "alpha"))
            let object = try unwrap(try JSONSerialization.jsonObject(with: Data(configured.utf8)) as? [String: Any])
            checkEqual(object["middle"] as? String, "it's // fine")
            checkEqual((object["zulu"] as? [String: String])?["first"], "/* literal */")
            let reformatted = Data(("   " + configured + "\n").utf8)
            try reformatted.write(to: file)
            try Integration.claude.configure(enabled: true, at: file, bridge: bridge)
            checkEqual(try Data(contentsOf: file), reformatted)
            // A comment added after setup must survive both a no-op repair and a refused disconnect.
            let commented = Data("// Local customization\n".utf8) + reformatted
            try commented.write(to: file)
            try Integration.claude.configure(enabled: true, at: file, bridge: bridge)
            do { try Integration.claude.configure(enabled: false, at: file, bridge: bridge); check(false) }
            catch { check(error.localizedDescription.lowercased().contains("comment")) }
            checkEqual(try Data(contentsOf: file), commented)

            let duplicates = Data(#"{"include":true,"include":false}"#.utf8)
            try duplicates.write(to: file)
            do { try Integration.claude.configure(enabled: true, at: file, bridge: bridge); check(false) }
            catch { checkEqual(try Data(contentsOf: file), duplicates) }
        }
    }

    func testSettingsWriteFailures() throws {
        try withDirectory { root in
            let file = root.appendingPathComponent("settings.json")
            let bytes = Data(#"{"other":true}"#.utf8)
            let manager = FileManager.default
            let backup = file.appendingPathExtension("orbitcue-backup")
            try bytes.write(to: file)
            let stale = Data(#"{"other":false}"#.utf8)
            do { try SettingsFile.save(["other": true, "added": 1], to: file, replacing: stale); check(false) }
            catch { checkEqual(try Data(contentsOf: file), bytes) }
            checkFalse(manager.fileExists(atPath: backup.path))
            try manager.createDirectory(at: backup, withIntermediateDirectories: false)
            do { try Integration.enableClaudeUsage(at: file, bridge: root); check(false) }
            catch { checkEqual(try Data(contentsOf: file), bytes) }
            try manager.removeItem(at: backup)
            let target = root.appendingPathComponent("managed.json")
            try manager.moveItem(at: file, to: target)
            try manager.createSymbolicLink(at: file, withDestinationURL: target)
            do { try Integration.claude.configure(enabled: true, at: file, bridge: root); check(false) }
            catch {
                checkEqual(try Data(contentsOf: target), bytes)
                checkEqual(try manager.destinationOfSymbolicLink(atPath: file.path), target.path)
            }
        }
    }

    func testSettingsBackups() throws {
        try withDirectory { root in
            let file = root.appendingPathComponent("hooks.json")
            let original = Data(#"{"untouched":"original"}"#.utf8)
            try original.write(to: file)
            let manager = FileManager.default
            try manager.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
            let permanent = file.appendingPathExtension("orbitcue-backup")
            let neighbor = root.appendingPathComponent("hooks.json.keep.orbitcue-backup")
            try Data("unrelated".utf8).write(to: neighbor)
            func backups() throws -> [URL] {
                try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter {
                    $0.lastPathComponent.hasPrefix("hooks.json.") && $0.lastPathComponent.hasSuffix(".orbitcue-backup")
                        && $0.lastPathComponent != permanent.lastPathComponent && $0.lastPathComponent != neighbor.lastPathComponent
                }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            }
            var expected: [Data] = []
            for n in 1...8 {
                let bridge = root.appendingPathComponent("test-bridge-\(n)")
                expected.append(try Data(contentsOf: file))
                try Integration.codex.configure(enabled: true, at: file, bridge: bridge)
                let copies = try backups()
                checkEqual(copies.count, min(n, 5))
                let liveMode = try manager.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
                checkEqual(liveMode?.intValue, 0o640)
                checkEqual(try copies.map { try Data(contentsOf: $0) }, Array(expected.suffix(5)))
                checkEqual(try Data(contentsOf: permanent), original)
                checkEqual(try Data(contentsOf: neighbor), Data("unrelated".utf8))
                for copy in copies + [permanent] {
                    let attributes = try manager.attributesOfItem(atPath: copy.path)
                    checkEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
                }
                try Integration.codex.configure(enabled: true, at: file, bridge: bridge)
                checkEqual(try backups(), copies)
            }
            let claude = root.appendingPathComponent("settings.json")
            try Integration.claude.configure(enabled: true, at: claude, bridge: root)
            let created = try Data(contentsOf: claude)
            let mode = try manager.attributesOfItem(atPath: claude.path)[.posixPermissions] as? NSNumber
            checkEqual(mode?.intValue, 0o600)
            try Integration.enableClaudeUsage(at: claude, bridge: root)
            let wrapped = try Data(contentsOf: claude)
            try Integration.disableClaudeUsage(at: claude)
            let names = try manager.contentsOfDirectory(atPath: root.path)
            let snapshots = names.filter { $0.hasPrefix("settings.json.") && $0.hasSuffix(".orbitcue-backup")
                && $0 != "settings.json.orbitcue-backup" }.sorted()
            checkEqual(try snapshots.map { try Data(contentsOf: root.appendingPathComponent($0)) }, [created, wrapped])
            checkEqual(try backups().count, 5)
        }
    }
}
