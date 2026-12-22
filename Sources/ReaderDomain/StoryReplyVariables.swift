import Foundation

/// Interpret complete blocks in document order. All mutations are attempt-local deltas.
enum StoryReplyVariables {
    static let blocks = try! NSRegularExpression(pattern: #"(?s)<(YJ_VARS|state|plot-log)>(.*?)</\1>"#)

    static func stage(_ narration: String, context: inout StoryPluginContext) {
        var current = context.macroVariables
        for key in context.removedVariables { current.removeValue(forKey: key) }
        // A later tool or hook may have recreated a key removed by a prompt macro.
        current.merge(context.pendingVariables) { _, new in new }
        func write(_ key: String, _ value: Any?) {
            guard let root = StoryVariablePath.write(value, at: key, in: &current) else { return }
            context.pendingVariables[root] = current[root]
            if current[root] == nil { context.removedVariables.insert(root) } else { context.removedVariables.remove(root) }
        }
        func apply(_ op: String, _ path: String, _ value: Any?) {
            let old = StoryVariablePath.read(path, in: current)
            switch op {
            case "set": if let value { write(path, value) }
            case "del": write(path, nil)
            case "bump":
                guard let n = Double(old ?? "0"), let d = Double(value.flatMap(StoryVariablePath.text) ?? "1"), (n+d).isFinite else { return }
                write(path, n+d)
            case "push":
                guard let value, var array = (old.flatMap(StoryVariablePath.json) ?? []) as? [Any] else { return }
                array.append(value); write(path, array)
            default: break
            }
        }
        func operation(_ row: [String: Any]) {
            if let op = (row["op"] ?? row["type"]) as? String, let path = (row["path"] ?? row["key"]) as? String {
                apply(op, path, row["value"] ?? row["by"] ?? row["delta"]); return
            }
            for op in ["set", "bump", "push", "del"] {
                if let fields = row[op] as? [String: Any] { for (path, value) in fields { apply(op, path, value) } }
                if op == "del", let keys = row[op] as? [String] { for key in keys { write(key, nil) } }
                if op == "del", let key = row[op] as? String { write(key, nil) }
            }
        }
        let text = narration as NSString
        // A tag begun before the continuation may only now have its closing tag.
        for match in blocks.matches(in: narration, range: NSRange(location: 0, length: text.length))
            where NSMaxRange(match.range) > context.previousReplyUTF16Count {
            let tag = text.substring(with: match.range(at: 1)), raw = text.substring(with: match.range(at: 2))
            if tag == "YJ_VARS" {
                // Preserve legacy assignment semantics, including literal keys containing dots.
                guard let pairs = try? JSONDecoder().decode([String: String].self, from: Data(raw.utf8)) else { continue }
                for (key, value) in pairs {
                    current[key] = value; context.pendingVariables[key] = value; context.removedVariables.remove(key)
                }
            } else if tag == "state" {
                if let state = StoryVariablePath.json(raw) as? [String: Any] { for (key, value) in state { write(key, value) } }
                else { for (key, value) in StoryImmersiveTemplateRenderer.extract(raw) { write(key, value) } }
            } else if let rows = StoryVariablePath.json(raw) as? [[String: Any]] { rows.forEach(operation) }
            else if let row = StoryVariablePath.json(raw) as? [String: Any] { operation(row) }
            else {
                for line in raw.split(whereSeparator: \.isNewline) {
                    if let row = StoryVariablePath.json(String(line)) as? [String: Any] { operation(row); continue }
                    let parts = line.split(maxSplits: 2, whereSeparator: \.isWhitespace).map(String.init)
                    guard parts.count >= 2 else { continue }
                    var value = parts.count == 3 ? parts[2].trimmingCharacters(in: .whitespaces) : nil
                    if let raw = value, raw.hasPrefix("=") { value = raw.dropFirst().trimmingCharacters(in: .whitespaces) }
                    apply(parts[0], parts[1], value.flatMap { StoryVariablePath.json($0) ?? $0 })
                }
            }
        }
    }
}
