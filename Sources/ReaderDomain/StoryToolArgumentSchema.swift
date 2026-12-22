import CoreFoundation
import Foundation

/// Check only a tool that was actually called. The declaration is data, never
/// a script or a URL to resolve. Unknown provider annotations stay on the wire.
enum StoryToolArgumentSchema {
    typealias Object = [String: Any]

    static func accepts(_ arguments: Object, schema: Any?) -> Bool {
        guard let schema else { return true }
        return matches(arguments, schema, root: schema, references: [])
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }

    private static func hasType(_ value: Any, _ type: String) -> Bool {
        switch type {
        case "null": return value is NSNull
        case "string": return value is String
        case "array": return value is [Any]
        case "object": return value is Object
        case "boolean": return boolean(value) != nil
        case "integer", "number":
            guard let n = StoryHostGenerationRequest.number(value) else { return false }
            return type == "number" || n.doubleValue.rounded() == n.doubleValue
        default: return true // provider-specific type
        }
    }

    // NSNumber equality alone equates true with 1. Sorted JSON preserves
    // that distinction for enum/const values, including nested objects.
    private static func key(_ value: Any) -> Data? {
        try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
    }

    private static func resolve(_ ref: String, root: Any) -> Any? {
        if ref == "#" { return root }
        guard ref.hasPrefix("#/"), let path = String(ref.dropFirst(2)).removingPercentEncoding else { return nil }
        var item = root
        for token in path.components(separatedBy: "/") {
            let name = token.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
            if let child = (item as? Object)?[name] { item = child }
            else if let list = item as? [Any], let index = Int(name), list.indices.contains(index) { item = list[index] }
            else { return nil }
        }
        return item
    }

    private static func matches(_ value: Any, _ schema: Any, root: Any, references: Set<String>) -> Bool {
        var current = schema
        var visited = references
        // Flat definition tables can have long alias chains. Walk those
        // without growing the stack or copying a set at every link. A
        // child value starts a fresh path for legitimate recursive types.
        while let rule = current as? Object {
            if value is NSNull, boolean(rule["nullable"]) == true { return true }
            let ref = rule["$ref"] as? String
            if ref == nil || rule.count > 1 {
                guard constraints(value, rule, root: root, references: visited) else { return false }
            }
            guard let ref else { return true }
            guard visited.insert(ref).inserted, let target = resolve(ref, root: root) else { return false }
            current = target
        }
        return boolean(current) ?? true
    }

    private static func constraints(_ value: Any, _ rule: Object, root: Any, references: Set<String>) -> Bool {
        if let type = rule["type"] as? String, !hasType(value, type) { return false }
        if let types = rule["type"] as? [String], !types.contains(where: { hasType(value, $0) }) { return false }
        if let choices = rule["enum"] as? [Any] {
            guard let actual = key(value), choices.contains(where: { key($0) == actual }) else { return false }
        }
        if let fixed = rule["const"], key(value) != key(fixed) { return false }
        func same(_ node: Any) -> Bool { matches(value, node, root: root, references: references) }
        if let all = rule["allOf"] as? [Any], !all.allSatisfy(same) { return false }
        if let any = rule["anyOf"] as? [Any], !any.contains(where: same) { return false }
        if let one = rule["oneOf"] as? [Any], one.filter(same).count != 1 { return false }
        if let excluded = rule["not"], same(excluded) { return false }
        if let condition = rule["if"], let branch = rule[same(condition) ? "then" : "else"], !same(branch) { return false }

        func bound(_ field: String) -> Double? {
            rule[field].flatMap { StoryHostGenerationRequest.number($0)?.doubleValue }
        }
        func countFits(_ count: Int, _ unit: String) -> Bool {
            if let min = bound("min" + unit), Double(count) < min { return false }
            if let max = bound("max" + unit), Double(count) > max { return false }
            return true
        }
        func child(_ item: Any, _ node: Any) -> Bool { matches(item, node, root: root, references: []) }
        if let object = value as? Object {
            guard countFits(object.count, "Properties") else { return false }
            if let required = rule["required"] as? [String], !required.allSatisfy({ object[$0] != nil }) { return false }
            let fields = rule["properties"] as? Object ?? [:]
            let patterns = rule["patternProperties"] as? Object ?? [:]
            for (name, item) in object {
                var declared = false
                if let node = fields[name] {
                    guard child(item, node) else { return false }
                    declared = true
                }
                for (pattern, node) in patterns where name.range(of: pattern, options: .regularExpression) != nil {
                    guard child(item, node) else { return false }
                    declared = true
                }
                if !declared, let extra = rule["additionalProperties"], !child(item, extra) { return false }
            }
        } else if let array = value as? [Any] {
            guard countFits(array.count, "Items") else { return false }
            let tuple = rule["items"] as? [Any]
            let prefix = rule["prefixItems"] as? [Any] ?? tuple ?? []
            let tail = rule[tuple == nil ? "items" : "additionalItems"]
            var seen = Set<Data>()
            let unique = boolean(rule["uniqueItems"]) == true
            for (index, item) in array.enumerated() {
                if unique {
                    guard let id = key(item), seen.insert(id).inserted else { return false }
                }
                let node: Any? = prefix.indices.contains(index) ? prefix[index] : tail
                if let node, !child(item, node) { return false }
            }
        } else if let text = value as? String {
            if rule["minLength"] != nil || rule["maxLength"] != nil {
                guard countFits(text.unicodeScalars.count, "Length") else { return false }
            }
            if let pattern = rule["pattern"] as? String, text.range(of: pattern, options: .regularExpression) == nil { return false }
        } else if let number = StoryHostGenerationRequest.number(value) {
            let n = number.doubleValue
            if let min = bound("minimum"), n < min || (n == min && boolean(rule["exclusiveMinimum"]) == true) { return false }
            if let max = bound("maximum"), n > max || (n == max && boolean(rule["exclusiveMaximum"]) == true) { return false }
            if let min = bound("exclusiveMinimum"), n <= min { return false }
            if let max = bound("exclusiveMaximum"), n >= max { return false }
            if let step = bound("multipleOf"), step > 0 {
                let ratio = n / step
                if !ratio.isFinite || abs(ratio.rounded() - ratio) > ratio.ulp { return false }
            }
        }
        return true
    }
}
