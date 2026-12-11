import CryptoKit
import Foundation

/// Persists plugin definitions in `UserDefaults` while keeping multi-megabyte script payloads
/// on disk under `Application Support` so scripts larger than iOS's 4 MiB `UserDefaults` cap
/// persist reliably without slowing settings sheets.
public enum StoryDeclarativePluginStorage {
    public static let defaultsKey = "story.tavern.declarativePlugins"
    public static let hasScriptMapKey = "story.tavern.declarativePluginHasScript"

    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("YueJing/StoryPlugins", isDirectory: true)
    }

    public static func scriptFileURL(forPluginID id: String, directory: URL? = nil) -> URL {
        let dir = directory ?? defaultDirectory()
        let digest = SHA256.hash(data: Data(id.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(hex).js", isDirectory: false)
    }

    /// Reads lightweight specs without loading multi-megabyte `.js` bodies from disk.
    public static func loadLight(defaults: UserDefaults = .standard) -> [StoryDeclarativePluginSpec] {
        guard let data = defaults.data(forKey: defaultsKey),
              let specs = try? JSONDecoder().decode([StoryDeclarativePluginSpec].self, from: data) else {
            return []
        }
        return specs.map { spec in
            StoryDeclarativePluginSpec(
                id: spec.id,
                name: spec.name,
                enabled: spec.enabled,
                tools: spec.tools,
                rules: spec.rules,
                scriptSource: nil
            )
        }
    }

    public static func hasExternalScript(forPluginID id: String, defaults: UserDefaults = .standard, directory: URL? = nil) -> Bool {
        if let map = defaults.dictionary(forKey: hasScriptMapKey) as? [String: Bool], let flagged = map[id] {
            if flagged { return true }
        }
        if FileManager.default.fileExists(atPath: scriptFileURL(forPluginID: id, directory: directory).path) {
            return true
        }
        if let data = defaults.data(forKey: defaultsKey),
           let specs = try? JSONDecoder().decode([StoryDeclarativePluginSpec].self, from: data),
           let match = specs.first(where: { $0.id == id }),
           let inline = match.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines),
           !inline.isEmpty {
            return true
        }
        return false
    }

    /// Loads specs and hydrates each plugin's `scriptSource` from disk (migrating legacy inline payloads automatically).
    public static func loadAll(defaults: UserDefaults = .standard, directory: URL? = nil) -> [StoryDeclarativePluginSpec] {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([StoryDeclarativePluginSpec].self, from: data) else {
            return []
        }
        let dir = directory ?? defaultDirectory()
        var migratedLegacy = false
        var hydrated: [StoryDeclarativePluginSpec] = []
        hydrated.reserveCapacity(decoded.count)

        for spec in decoded {
            let trimmedInline = spec.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let inline = trimmedInline, !inline.isEmpty {
                migratedLegacy = true
                hydrated.append(spec)
                continue
            }
            let fileURL = scriptFileURL(forPluginID: spec.id, directory: dir)
            let diskScript: String? = (try? Data(contentsOf: fileURL)).flatMap { bytes in
                let text = String(data: bytes, encoding: .utf8)
                return text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? text : nil
            }
            hydrated.append(StoryDeclarativePluginSpec(
                id: spec.id,
                name: spec.name,
                enabled: spec.enabled,
                tools: spec.tools,
                rules: spec.rules,
                scriptSource: diskScript
            ))
        }

        if migratedLegacy {
            saveAll(hydrated, defaults: defaults, directory: dir)
        }
        return hydrated
    }

    public static func saveAll(_ specs: [StoryDeclarativePluginSpec], defaults: UserDefaults = .standard, directory: URL? = nil) {
        let dir = directory ?? defaultDirectory()
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        var hasScriptMap: [String: Bool] = [:]
        var activeScriptFilenames = Set<String>()
        var lightSpecs: [StoryDeclarativePluginSpec] = []
        lightSpecs.reserveCapacity(specs.count)

        for spec in specs {
            let fileURL = scriptFileURL(forPluginID: spec.id, directory: dir)
            if let raw = spec.scriptSource,
               !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try? Data(raw.utf8).write(to: fileURL, options: [.atomic])
                hasScriptMap[spec.id] = true
                activeScriptFilenames.insert(fileURL.lastPathComponent)
            } else {
                try? fm.removeItem(at: fileURL)
                hasScriptMap[spec.id] = false
            }
            lightSpecs.append(StoryDeclarativePluginSpec(
                id: spec.id,
                name: spec.name,
                enabled: spec.enabled,
                tools: spec.tools,
                rules: spec.rules,
                scriptSource: nil
            ))
        }

        if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "js" && !activeScriptFilenames.contains(file.lastPathComponent) {
                try? fm.removeItem(at: file)
            }
        }

        defaults.set(hasScriptMap, forKey: hasScriptMapKey)
        if let encoded = try? JSONEncoder().encode(lightSpecs) {
            defaults.set(encoded, forKey: defaultsKey)
        }
    }
}

/// Persistent `localStorage` and `extensionSettings` backing store shared between interactive
/// plugin WebViews and headless pre/post-reply hook runners.
public final class StoryPluginWebStorageStore: @unchecked Sendable {
    public static let shared = StoryPluginWebStorageStore()
    private static let maxLocalStorageBytes = 4 * 1024 * 1024
    private static let maxExtensionSettingsBytes = 1024 * 1024

    private let lock = NSLock()
    private let directory: URL

    public init(directory: URL? = nil) {
        self.directory = directory ?? StoryDeclarativePluginStorage.defaultDirectory()
    }

    private var storageFileURL: URL {
        directory.appendingPathComponent("webstorage_v1.json", isDirectory: false)
    }

    private var extensionSettingsFileURL: URL {
        directory.appendingPathComponent("extension_settings_v1.json", isDirectory: false)
    }

    public func loadLocalStorage() -> [String: String] {
        lock.withLock {
            guard let data = try? Data(contentsOf: storageFileURL),
                  let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
                return [:]
            }
            return dict
        }
    }

    public func replaceLocalStorage(_ next: [String: String]) {
        lock.withLock {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var bounded = next
            if let data = try? JSONEncoder().encode(bounded), data.count > Self.maxLocalStorageBytes {
                var trimmed: [String: String] = [:]
                var total = 2
                for (key, value) in next.sorted(by: { $0.value.utf8.count < $1.value.utf8.count }) {
                    let rowCost = key.utf8.count + value.utf8.count + 8
                    guard total + rowCost <= Self.maxLocalStorageBytes else { continue }
                    trimmed[key] = value
                    total += rowCost
                }
                bounded = trimmed
            }
            if let encoded = try? JSONEncoder().encode(bounded) {
                try? encoded.write(to: storageFileURL, options: [.atomic])
            }
        }
    }

    public func loadExtensionSettingsJSONData() -> Data {
        lock.withLock {
            guard let data = try? Data(contentsOf: extensionSettingsFileURL),
                  data.count <= Self.maxExtensionSettingsBytes,
                  (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
                return Data("{}".utf8)
            }
            return data
        }
    }

    public func saveExtensionSettingsJSONData(_ data: Data) {
        guard data.count <= Self.maxExtensionSettingsBytes,
              (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
            return
        }
        lock.withLock {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: extensionSettingsFileURL, options: [.atomic])
        }
    }
}

/// Multi-file bundle cache (`manifest.css` + relative `.js`/`.json` modules) stored on disk per plugin ID.
public enum StoryPluginBundleStorage {
    public struct Bundle: Codable, Equatable, Sendable {
        public let pluginID: String
        public var entryPath: String
        public var cssText: String?
        public var files: [String: Data]

        public init(pluginID: String, entryPath: String = "index.js", cssText: String? = nil, files: [String: Data] = [:]) {
            self.pluginID = pluginID
            self.entryPath = entryPath
            self.cssText = cssText
            self.files = files
        }
    }

    public static let maxBundleBytes = 8 * 1024 * 1024

    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("YueJing/StoryPluginBundles", isDirectory: true)
    }

    private static func bundleFileURL(forPluginID id: String, directory: URL? = nil) -> URL {
        let dir = directory ?? defaultDirectory()
        return dir.appendingPathComponent("\(pluginDigest(for: id)).json", isDirectory: false)
    }

    public static func pluginDigest(for id: String) -> String {
        let digest = SHA256.hash(data: Data(id.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func save(_ bundle: Bundle, directory: URL? = nil) {
        let dir = directory ?? defaultDirectory()
        let total = bundle.files.values.reduce(0) { $0 + $1.count } + (bundle.cssText?.utf8.count ?? 0)
        guard total <= maxBundleBytes else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(bundle) {
            try? data.write(to: bundleFileURL(forPluginID: bundle.pluginID, directory: dir), options: [.atomic])
        }
    }

    public static func load(forPluginID id: String, directory: URL? = nil) -> Bundle? {
        guard let data = try? Data(contentsOf: bundleFileURL(forPluginID: id, directory: directory)) else { return nil }
        return try? JSONDecoder().decode(Bundle.self, from: data)
    }

    public static func remove(forPluginID id: String, directory: URL? = nil) {
        try? FileManager.default.removeItem(at: bundleFileURL(forPluginID: id, directory: directory))
    }

    public static func asset(pluginID: String, path: String, directory: URL? = nil) -> (data: Data, mimeType: String)? {
        guard let bundle = load(forPluginID: pluginID, directory: directory) else { return nil }
        let normalized = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let hit = bundle.files[normalized] ?? bundle.files["./" + normalized] {
            return (hit, mimeType(for: normalized))
        }
        return nil
    }

    public static func mimeType(for path: String) -> String {
        let lower = path.lowercased()
        if lower.hasSuffix(".js") || lower.hasSuffix(".mjs") { return "application/javascript; charset=utf-8" }
        if lower.hasSuffix(".css") { return "text/css; charset=utf-8" }
        if lower.hasSuffix(".json") { return "application/json; charset=utf-8" }
        if lower.hasSuffix(".html") || lower.hasSuffix(".htm") { return "text/html; charset=utf-8" }
        if lower.hasSuffix(".svg") { return "image/svg+xml" }
        return "application/octet-stream"
    }
}
