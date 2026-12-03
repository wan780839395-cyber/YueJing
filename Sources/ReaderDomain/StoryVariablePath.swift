import Foundation

/// The store keeps one string per root. Only nested writes serialize an object;
/// existing plain string variables remain wire-compatible.
enum StoryVariablePath {
    static func json(_ text: String) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)
    }

    static func text(_ value: Any) -> String? {
        if let value = value as? String { return value }
        guard let bytes = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func read(_ path: String, in variables: [String: String]) -> String? {
        let keys = path.components(separatedBy: ".")
        guard let first = keys.first, let root = variables[first] else { return variables[path] }
        guard keys.count > 1 else { return root }
        var node = json(root)
        for key in keys.dropFirst() {
            if let array = node as? [Any], let i = Int(key), array.indices.contains(i) { node = array[i] }
            else { node = (node as? [String: Any])?[key] }
        }
        return node.flatMap(text) ?? variables[path]
    }

    /// nil value removes the leaf. Return the root whose persisted value changed.
    static func write(_ value: Any?, at path: String, in variables: inout [String: String]) -> String? {
        let keys = path.components(separatedBy: ".")
        guard let root = keys.first, !keys.contains("") else { return nil }
        if keys.count == 1 { variables[root] = value.flatMap(text); return root }
        var node: Any? = variables[root].flatMap(json)
        var trail: [(Any?, String)] = []
        for key in keys.dropFirst() {
            trail.append((node, key))
            if let array = node as? [Any], let i = Int(key), array.indices.contains(i) { node = array[i] }
            else { node = (node as? [String: Any])?[key] }
        }
        if value == nil, node == nil { return nil }
        node = value
        for (parent, key) in trail.reversed() {
            if var array = parent as? [Any] {
                guard let index = Int(key), array.indices.contains(index) else { return nil }
                if let node { array[index] = node } else { array.remove(at: index) }
                node = array
            } else {
                var object = parent as? [String: Any] ?? [:]
                object[key] = node
                node = object
            }
        }
        guard let encoded = node.flatMap(text) else { return nil }
        variables[root] = encoded
        return root
    }
}
