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
}
