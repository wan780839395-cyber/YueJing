import Foundation

public extension StoryPresetScheduledTask {
    /// A template supplies input to the JavaScript task too. Only the non-script path
    /// gets a second, native template scheduler.
    var usesBrowserHost: Bool {
        commands.localizedCaseInsensitiveContains("<<taskjs>>")
    }

    var hasLiteralNativeHook: Bool {
        StoryTavernPluginMapper.presetHook(self) != nil
    }

    var autoRunsInBrowser: Bool {
        usesBrowserHost && !disabled && autoEnabled &&
            (!requiresModelBinding || (assignedProfileID != nil && automaticModelCallsAllowed)) &&
            (!buttonActivated || presetStart || helperScriptJSON != nil)
    }
}

public enum StoryTavernHostPlan {
    public struct TaskEntry: Sendable, Encodable {
        public let task: StoryPresetScheduledTask
        public let scope: String
        public var autoRuns: Bool {
            task.autoRunsInBrowser && (scope != "preset" || !task.hasLiteralNativeHook)
        }
    }

    public static func entries(preset: StoryPresetVersion?, sessionID: UUID) -> [TaskEntry] {
        let presetTasks = (preset?.scheduledTasks ?? []).map { TaskEntry(task: $0, scope: "preset") }
        let global = StoryCustomScheduledTaskStore.load(scope: .global).map { TaskEntry(task: $0, scope: "global") }
        let local = StoryCustomScheduledTaskStore.load(scope: .character(sessionID)).map { TaskEntry(task: $0, scope: "character") }
        return presetTasks + local + global
    }

    public static func hasWork(preset: StoryPresetVersion?, sessionID: UUID) -> Bool {
        guard StoryCustomScheduledTaskStore.isMasterEnabled() else { return false }
        return preset?.hasBrowserProcessors == true || entries(preset: preset, sessionID: sessionID).contains { $0.autoRuns }
    }
}

public extension StoryPresetVersion {
    var hasBrowserProcessors: Bool {
        needsBrowserProcessing(allowTools: true)
    }

    func needsBrowserProcessing(allowTools: Bool) -> Bool {
        let bindings = StoryTavernHostData.object(toolBindingsJSON)
        if allowTools && bindings.values.contains(where: { value in
            guard let row = value as? [String: Any] else { return false }
            return row["enabled"] as? Bool == true && row["valid"] as? Bool != false &&
                (row["code"] is String || row["form"] is [String: Any])
        }) { return true }
        let processors = StoryTavernHostData.object(spresetJSON)
        return ["FinalRequestProcessing", "OutputPreprocessing"].contains { key in
            guard let row = processors[key] as? [String: Any], row["enabled"] as? Bool == true else { return false }
            if (row["script"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false { return true }
            guard allowTools, key == "OutputPreprocessing", row["consumeToolCalls"] as? Bool == true,
                  let formatter = row["toolCallFormatter"] as? [String: Any],
                  formatter["enabled"] as? Bool == true else { return false }
            return (formatter["script"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
    }
}

/// Only the supported manifest attributes cross into the WebKit page.
public struct StoryTavernManifest: Codable, Equatable, Sendable {
    public let name: String
    public let loadingOrder: Int
    public let requires: [String]
    public let dependencies: [String]
    public let optional: [String]
    public let interceptor: String?
    /// Optional so a bundle saved before lifecycle support still decodes.
    public let hooks: [String: String]?
    public let repositoryAlias: String?

    public init(json: String) {
        let fields = StoryTavernHostData.object(json)
        func names(_ key: String) -> [String] {
            if let object = fields[key] as? [String: Any] { return object.keys.sorted() }
            let array = fields[key] as? [Any] ?? [fields[key] ?? ""]
            return array.compactMap {
                let raw = ($0 as? String) ?? (($0 as? [String: Any])?["name"] as? String)
                let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed?.isEmpty == false ? trimmed : nil
            }
        }
        name = (fields["name"] as? String) ?? (fields["display_name"] as? String) ?? ""
        loadingOrder = (fields["loading_order"] as? Int) ?? Int(fields["loading_order"] as? String ?? "") ?? 0
        // Extras is a separate service. A local extension with the same name
        // cannot satisfy a required Extras module. Malformed non-arrays are
        // ignored for Extras, as in the upstream extension loader.
        requires = fields["requires"] is [Any] ? names("requires") : []
        dependencies = names("dependencies")
        optional = fields["optional"] is [Any] ? names("optional") : []
        interceptor = fields["generate_interceptor"] as? String
        let supported = ["activate", "install", "update", "enable", "disable", "delete", "clean"]
        let declared = fields["hooks"] as? [String: Any] ?? [:]
        var functions: [String: String] = [:]
        for key in supported {
            guard let export = declared[key] as? String, !export.isEmpty else { continue }
            functions[key] = export
        }
        hooks = functions.isEmpty ? nil : functions
        // Some archives have a branch suffix on the extracted folder. Only
        // expose the repository slug, never a homepage or remote URL.
        let repository = ((fields["repository"] as? [String: Any])?["url"] as? String) ?? (fields["repository"] as? String)
        let candidates = [repository, fields["homePage"] as? String, fields["homepage"] as? String]
        repositoryAlias = candidates.compactMap { raw -> String? in
            guard let raw, let url = URL(string: raw),
                  let host = url.host?.lowercased(), url.user == nil, url.password == nil,
                  ["github.com", "gitlab.com", "codeberg.org"].contains(host) else { return nil }
            let components = url.path.split(separator: "/")
            guard components.count >= 2 else { return nil }
            let slug = String(components[1])
            let name = slug.hasSuffix(".git") ? String(slug.dropLast(4)) : slug
            return name.isEmpty || name == "." || name == ".." ? nil : name
        }.first
    }
}

public enum StoryTavernHostData {
    public static func object(_ raw: String?) -> [String: Any] {
        guard let raw, let data = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) else { return [:] }
        return data as? [String: Any] ?? [:]
    }

    /// Keep a helper's structured variables separate from its JS source and chat variables.
    static func helperJSON(_ input: [String: Any]) -> String? {
        let fields = sanitized(input.filter { ["id", "name", "type", "button", "data", "enabled"].contains($0.key) })
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func sanitized(_ object: [String: Any]) -> [String: Any] {
        func clean(_ value: Any) -> Any {
            if let fields = value as? [String: Any] { return sanitized(fields) }
            if let array = value as? [Any] { return array.map(clean) }
            return value
        }
        let protected = ["apikey", "accesskey", "auth", "authorization", "bearer", "cookie", "password", "secret",
                         "token", "accesstoken", "refreshtoken", "secretkey", "headers", "customincludeheaders",
                         "automaticmodelcallsallowed", "assignedprofileid", "directapproval", "logupload",
                         "proxypassword", "apikeys", "privatekey", "secretaccesskey", "xapikey"]
        var result: [String: Any] = [:]
        for (key, value) in object {
            let canonical = key.lowercased().filter(\.isLetter)
            guard !protected.contains(canonical) else { continue }
            if ["api", "customapi", "proxy", "connection", "connectionmanager"].contains(canonical),
               let fields = value as? [String: Any] {
                let settings = fields.filter {
                    !["key", "url", "apiurl", "endpoint", "baseurl", "host", "proxyurl"].contains($0.key.lowercased().filter(\.isLetter))
                }
                result[key] = sanitized(settings)
            } else {
                result[key] = clean(value)
            }
        }
        return result
    }
}

/// Script state is branch-local. The filename uses only the session UUID, never
/// a path or identifier supplied by the extension. Legacy installations start empty.
public enum StoryTavernScriptState {
    /// Two imported characters can legitimately reuse the same TavernHelper
    /// script ID. Never borrow a prior speaker's values by looking up ID alone.
    public static func cardKey(scriptID: String, scope: String?) -> String? {
        guard let scope, !scope.isEmpty, !scriptID.isEmpty,
              let key = try? JSONSerialization.data(withJSONObject: [scope, "card", scriptID]) else { return nil }
        return String(decoding: key, as: UTF8.self)
    }

    public static func snapshot(sessionID: UUID) -> Data? {
        try? Data(contentsOf: file(sessionID))
    }

    public static func restore(_ data: Data?, sessionID: UUID) {
        let path = file(sessionID)
        guard let data else {
            try? FileManager.default.removeItem(at: path)
            return
        }
        guard let state = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]],
              let encoded = try? JSONSerialization.data(withJSONObject: state.mapValues(StoryTavernHostData.sanitized)) else { return }
        try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoded.write(to: path, options: .atomic)
    }

    public static func file(_ sessionID: UUID, directory: URL? = nil) -> URL {
        let base = directory ?? StoryPluginBundleStorage.defaultDirectory().deletingLastPathComponent()
        return base.appendingPathComponent("StoryScriptState", isDirectory: true)
            .appendingPathComponent(sessionID.uuidString + ".json")
    }

    public static func load(_ sessionID: UUID, directory: URL? = nil) -> [String: [String: Any]] {
        guard let data = try? Data(contentsOf: file(sessionID, directory: directory)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return [:] }
        return object
    }

    @MainActor public static func save(_ data: [String: Any], key: String, sessionID: UUID, directory: URL? = nil) throws {
        let path = file(sessionID, directory: directory)
        var all = load(sessionID, directory: directory)
        all[key] = StoryTavernHostData.sanitized(data)
        let encoded = try JSONSerialization.data(withJSONObject: all)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded.write(to: path, options: .atomic)
    }
}
