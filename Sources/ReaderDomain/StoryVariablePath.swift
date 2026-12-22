import Foundation

/// Tavern's add commands append the supplied argument to an array. A step is
/// a numeric element, even when an explicit add of the same digits is text.
public enum StoryVariableAddition: Sendable {
    case value(String), number(Double)

    public static let increment = Self.number(1)
    public static let decrement = Self.number(-1)

    private func render(_ value: Double) -> String {
        Int(exactly: value).map(String.init) ?? String(value)
    }

    func updated(_ current: String?) -> Any? {
        let before = current ?? ""
        let left = before.trimmingCharacters(in: .whitespacesAndNewlines)
        let delta: String
        switch self {
        case .value(let text): delta = text
        case .number(let value):
            guard value.isFinite else { return nil }
            delta = render(value)
        }
        if left.hasPrefix("["), var array = StoryVariablePath.json(left) as? [Any] {
            switch self {
            case .value: array.append(delta)
            case .number(let value): array.append(value)
            }
            return array
        }
        let right = delta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let a = Double(left.isEmpty ? "0" : left), a.isFinite else { return before + delta }
        guard let b = Double(right.isEmpty ? "0" : right), b.isFinite else {
            // getLocalVariable / getGlobalVariable coerce numeric strings.
            // The add commands use an empty prefix for the resulting zero.
            return (left.isEmpty ? before : a == 0 ? "" : render(a)) + delta
        }
        let sum = a + b
        guard sum.isFinite else { return nil }
        return render(sum)
    }

    public func applying(to current: String?) -> String {
        updated(current).flatMap(StoryVariablePath.text) ?? current ?? ""
    }
}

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
        if let literal = variables[path] { return literal }
        let keys = path.components(separatedBy: ".")
        guard keys.count > 1, let first = keys.first, let root = variables[first] else { return nil }
        var node = json(root)
        for key in keys.dropFirst() {
            if let array = node as? [Any], let i = Int(key), array.indices.contains(i) { node = array[i] }
            else { node = (node as? [String: Any])?[key] }
        }
        return node.flatMap(text)
    }

    /// nil value removes the leaf. Return the root whose persisted value changed.
    static func write(_ value: Any?, at path: String, in variables: inout [String: String]) -> String? {
        // Legacy saves and YJ_VARS can contain literal dotted keys alongside
        // an unrelated root. Always write to the same key a read would use.
        if variables[path] != nil {
            variables[path] = value.flatMap(text)
            return path
        }
        let keys = path.components(separatedBy: ".")
        guard let root = keys.first, !keys.contains("") else { return nil }
        if keys.count == 1 { variables[root] = value.flatMap(text); return root }
        var node: Any? = variables[root].map { json($0) ?? $0 }
        var trail: [(Any?, String)] = []
        for key in keys.dropFirst() {
            if let node, !(node is [String: Any]), !(node is [Any]), !(node is NSNull) {
                // A new dotted name must not turn an existing scalar into an object.
                guard let encoded = value.flatMap(text) else { return nil }
                variables[path] = encoded
                return path
            }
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
