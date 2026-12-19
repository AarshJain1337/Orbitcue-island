import Foundation

/// Foundation validates and decodes JSON5, but its dictionaries do not retain
/// source order. Keep a separate order for each object, including hook arrays.
struct SettingsJSON {
    enum Issue: LocalizedError {
        case comments, ambiguous
        var errorDescription: String? {
            switch self {
            case .comments: "File unchanged. Move comments out before retrying."
            case .ambiguous: "File unchanged. Check for duplicate keys or unsupported formatting."
            }
        }
    }

    private var keys: [String] = []
    private var children: [String: SettingsJSON] = [:]
    private var elements: [(value: NSObject, layout: SettingsJSON)] = []

    static func encode(_ object: [String: Any], replacing previous: Data?) throws -> Data? {
        guard let previous else {
            guard !object.isEmpty else { return nil }
            return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        }
        guard let old = try JSONSerialization.jsonObject(with: previous, options: .json5Allowed) as? [String: Any]
        else { throw Issue.ambiguous }
        // Avoid normalizing formatting or creating backups for a no-op repair.
        if (old as NSDictionary).isEqual(to: object) { return nil }
        guard JSONSerialization.isValidJSONObject(object) else { throw Issue.ambiguous }
        var order = try memberOrder(in: previous)[...]
        let layout = try SettingsJSON(old, order: &order)
        guard order.isEmpty else { throw Issue.ambiguous }
        let bytes = Data(try layout.render(object, indent: "").utf8)
        guard let result = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              (result as NSDictionary).isEqual(to: object) else { throw Issue.ambiguous }
        return bytes
    }

    /// Record the keys of every object in opening-brace order. Since the input
    /// already parsed, only strings, comments and member delimiters matter here.
    private static func memberOrder(in data: Data) throws -> [[String]] {
        guard !data.contains(0), String(data: data, encoding: .utf8) != nil else { throw Issue.ambiguous }
        var result: [[String]] = []
        var stack: [Int] = []
        var start = data.startIndex
        var quote: UInt8?
        var escaped = false
        for i in data.indices {
            let byte = data[i]
            if let delimiter = quote {
                if escaped { escaped = false }
                else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == delimiter { quote = nil }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "'"): quote = byte
            case UInt8(ascii: "/"): throw Issue.comments
            case UInt8(ascii: "{"):
                stack.append(result.count)
                result.append([])
                start = i + 1
            case UInt8(ascii: "}"):
                guard stack.popLast() != nil else { throw Issue.ambiguous }
            case UInt8(ascii: ","): start = i + 1
            case UInt8(ascii: ":"):
                // Let the same JSON5 parser decode escaped, single-quoted or unquoted keys.
                let token = Data("{".utf8) + data[start..<i] + Data(":0}".utf8)
                guard let current = stack.last,
                      let pair = try JSONSerialization.jsonObject(with: token, options: .json5Allowed) as? [String: Any],
                      let name = pair.keys.first else { throw Issue.ambiguous }
                result[current].append(name)
            default: break
            }
        }
        guard stack.isEmpty, quote == nil else { throw Issue.ambiguous }
        return result
    }

    private init() {}

    private init(_ value: Any, order: inout ArraySlice<[String]>) throws {
        if let object = value as? [String: Any] {
            guard let names = order.popFirst(), names.count == object.count, Set(names) == Set(object.keys)
            else { throw Issue.ambiguous }
            keys = names
            for key in names {
                guard let item = object[key] else { throw Issue.ambiguous }
                children[key] = try SettingsJSON(item, order: &order)
            }
        } else if let list = value as? [NSObject] {
            for item in list {
                elements.append((item, try SettingsJSON(item, order: &order)))
            }
        }
    }

    private func render(_ value: Any, indent: String) throws -> String {
        func literal(_ item: Any) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: item, options: [.fragmentsAllowed, .withoutEscapingSlashes])
            return String(decoding: data, as: UTF8.self)
        }
        let next = indent + "  "
        func block(_ open: String, _ lines: [String], _ close: String) -> String {
            guard !lines.isEmpty else { return open + close }
            return open + "\n" + next + lines.joined(separator: ",\n" + next) + "\n" + indent + close
        }
        if let object = value as? [String: Any] {
            let names = keys.filter { object[$0] != nil } + object.keys.filter { children[$0] == nil }.sorted()
            let lines = try names.map { name -> String in
                guard let item = object[name] else { throw Issue.ambiguous }
                return try literal(name) + ": " + (children[name] ?? SettingsJSON()).render(item, indent: next)
            }
            return block("{", lines, "}")
        }
        if let list = value as? [Any] {
            // Removing an OrbitCue hook can shift a neighboring user's entry.
            // Follow surviving entries so their nested order shifts with them.
            var remaining = elements[...]
            let lines = try list.map { item -> String in
                let match = remaining.firstIndex { $0.value.isEqual(item) } ?? remaining.indices.first
                guard let match else { return try SettingsJSON().render(item, indent: next) }
                let layout = remaining[match].layout
                remaining = remaining.suffix(from: match + 1)
                return try layout.render(item, indent: next)
            }
            return block("[", lines, "]")
        }
        return try literal(value)
    }
}
