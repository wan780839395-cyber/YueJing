import CryptoKit
import Darwin
import Foundation

/// Stores plugin metadata in settings and keeps large script payloads in Application Support.
public enum StoryDeclarativePluginStorage {
    public static let defaultsKey = "story.tavern.declarativePlugins"
    public static let hasScriptMapKey = "story.tavern.declarativePluginHasScript"

    private static let versionsKey = "story.tavern.declarativePluginVersions"
    private static let lifecycleKey = "story.tavern.declarativePluginLifecycle"
    fileprivate static let storageLock = NSRecursiveLock()

    /// One offline reverse install. The previous grant is deliberately
    /// excluded. UI metadata is opaque to the storage and execution layers.
    public struct Rollback: Codable, Sendable {
        public let spec: StoryDeclarativePluginSpec
        public let bundle: StoryPluginBundleStorage.Bundle?
        public let version: String?
        public let metadata: Data?
        public let revision: UUID
        fileprivate let versionHash: String?
    }

    private static func rollbackURL(_ id: String, directory: URL?) -> URL {
        scriptFileURL(forPluginID: id, directory: directory).deletingPathExtension().appendingPathExtension("previous")
    }

    public static func hasRollback(forPluginID id: String, directory: URL? = nil) -> Bool {
        storageLock.lock(); defer { storageLock.unlock() }
        let file = rollbackURL(id, directory: directory)
        return (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    public static func pendingRollback(forPluginID id: String, directory: URL? = nil) throws -> Rollback? {
        storageLock.lock(); defer { storageLock.unlock() }
        let file = rollbackURL(id, directory: directory)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard hasRollback(forPluginID: id, directory: directory),
              let data = try? Data(contentsOf: file),
              let result = try? JSONDecoder().decode(Rollback.self, from: data),
              result.spec.id == id, !result.spec.enabled, result.bundle == nil || result.bundle?.pluginID == id else {
            throw StoryPluginRemoteFetchError.incompleteBundle
        }
        return result
    }

    /// Stage all data before replacing any live file. Keep the old inode in
    /// its own directory so a failed publication can undo completed renames
    /// even when no space remains for another copy of the plugin.
    private struct FileChange {
        let target: URL
        let replacement: URL?
        let previous: URL?

        init(target: URL, bytes: Data?) throws {
            self.target = target
            let manager = FileManager.default
            let parent = target.deletingLastPathComponent()
            let exists = manager.fileExists(atPath: target.path)
            if exists {
                let attributes = try manager.attributesOfItem(atPath: target.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else {
                    throw StoryPluginRemoteFetchError.bundleWriteFailed
                }
            }
            if bytes != nil { try manager.createDirectory(at: parent, withIntermediateDirectories: true) }
            let temp = parent.appendingPathComponent(".incoming-" + UUID().uuidString)
            let retained = parent.appendingPathComponent(".retained-" + UUID().uuidString)
            do {
                if let bytes { try bytes.write(to: temp, options: .withoutOverwriting) }
                if exists {
                    do { try manager.linkItem(at: target, to: retained) }
                    catch { try manager.copyItem(at: target, to: retained) }
                }
            } catch {
                try? manager.removeItem(at: temp)
                try? manager.removeItem(at: retained)
                throw error
            }
            replacement = bytes == nil ? nil : temp
            previous = exists ? retained : nil
        }

        func publish(_ file: URL?) throws {
            if let file {
                guard Darwin.rename(file.path, target.path) == 0 else { throw StoryPluginRemoteFetchError.bundleWriteFailed }
            } else if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
        }

        func discard(keepPrevious: Bool = false) {
            if let replacement { try? FileManager.default.removeItem(at: replacement) }
            if let previous, !keepPrevious { try? FileManager.default.removeItem(at: previous) }
        }
    }

    private static func publishFiles(_ changes: [(URL, Data?)], defaults: UserDefaults,
                                     disabled: Data?, original: Data?) throws {
        var staged = [FileChange]()
        var published = 0
        var unrecovered = Set<URL>()
        defer {
            for file in staged { file.discard(keepPrevious: unrecovered.contains(file.target)) }
        }
        do {
            for (target, payload) in changes {
                try Task.checkCancellation()
                staged.append(try FileChange(target: target, bytes: payload))
            }
            if let disabled { defaults.set(disabled, forKey: defaultsKey) }
            for file in staged {
                try Task.checkCancellation()
                try file.publish(file.replacement)
                published += 1
            }
            try Task.checkCancellation()
        } catch {
            for file in staged.prefix(published).reversed() {
                do { try file.publish(file.previous) }
                catch { unrecovered.insert(file.target) }
            }
            // Never re-enable code if the filesystem would not restore it.
            if unrecovered.isEmpty, let original, disabled != nil { defaults.set(original, forKey: defaultsKey) }
            if error is CancellationError, unrecovered.isEmpty { throw CancellationError() }
            throw StoryPluginRemoteFetchError.bundleWriteFailed
        }
    }

    /// Only event names are queued. Importing an enabled flag, reading a
    /// preview or inspecting a bundle must never load its entry module.
    public struct LifecycleTicket: Codable, Equatable, Sendable {
        public fileprivate(set) var revision: UUID
        public fileprivate(set) var pending: [String]
        fileprivate let onEnable: Bool
    }

    private static func lifecycle(_ defaults: UserDefaults) -> [String: LifecycleTicket] {
        guard let bytes = defaults.data(forKey: lifecycleKey),
              let rows = try? JSONDecoder().decode([String: LifecycleTicket].self, from: bytes) else { return [:] }
        return rows
    }

    private static func saveLifecycle(_ rows: [String: LifecycleTicket], defaults: UserDefaults) {
        if rows.isEmpty { defaults.removeObject(forKey: lifecycleKey) }
        else if let data = try? JSONEncoder().encode(rows) { defaults.set(data, forKey: lifecycleKey) }
    }

    public static func lifecycleTicket(forPluginID id: String, defaults: UserDefaults = .standard) -> LifecycleTicket? {
        storageLock.lock(); defer { storageLock.unlock() }
        guard let ticket = lifecycle(defaults)[id], !ticket.pending.isEmpty,
              loadLight(defaults: defaults).contains(where: { $0.id == id && $0.enabled }) else { return nil }
        return ticket
    }

    /// Competing host pages must not repeat a setup hook. A failed or timed
    /// out hook may have produced side effects, so claiming precedes execution.
    public static func claimLifecycle(forPluginID id: String, revision: UUID,
                                      defaults: UserDefaults = .standard) -> [String]? {
        storageLock.lock(); defer { storageLock.unlock() }
        var rows = lifecycle(defaults)
        guard var ticket = rows[id], ticket.revision == revision,
              loadLight(defaults: defaults).contains(where: { $0.id == id && $0.enabled }) else { return nil }
        let pending = ticket.pending
        if !pending.isEmpty {
            ticket.pending = []
            rows[id] = ticket
            saveLifecycle(rows, defaults: defaults)
        }
        return pending
    }

    private static func copy(_ spec: StoryDeclarativePluginSpec, enabled: Bool, source: String?) -> StoryDeclarativePluginSpec {
        .init(id: spec.id, name: spec.name, enabled: enabled, tools: spec.tools, rules: spec.rules, scriptSource: source)
    }

    private static func source(_ spec: StoryDeclarativePluginSpec?) -> String? {
        guard let raw = spec?.scriptSource,
              raw.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) }) else { return nil }
        return raw
    }

    private static func sameDefinition(_ left: StoryDeclarativePluginSpec, _ right: StoryDeclarativePluginSpec) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(copy(left, enabled: false, source: nil)) == encoder.encode(copy(right, enabled: false, source: nil))
    }

    #if DEBUG && targetEnvironment(simulator)
    static var panelFixtureRoot: URL? {
        let env = ProcessInfo.processInfo.environment
        guard env["YUEJING_UI_TEST_V1"] == "pluginSettings", let raw = env["YUEJING_UI_TEST_SESSION"],
              let id = UUID(uuidString: raw) else { return nil }
        return FileManager.default.temporaryDirectory.appendingPathComponent("YueJing-UI-Fixtures", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }
    #endif

    public static func defaultDirectory() -> URL {
        #if DEBUG && targetEnvironment(simulator)
        if let panelFixtureRoot { return panelFixtureRoot.appendingPathComponent("Scripts", isDirectory: true) }
        #endif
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
        storageLock.lock(); defer { storageLock.unlock() }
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

    public struct PanelEntry: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
    }

    /// A menu is only an index. Never load every script, migrate old installs or
    /// infer a plugin's identity from a button label while opening the theater.
    public static func panelEntries(defaults: UserDefaults = .standard, directory: URL? = nil) -> [PanelEntry] {
        storageLock.lock(); defer { storageLock.unlock() }
        guard let data = defaults.data(forKey: defaultsKey),
              let specs = try? JSONDecoder().decode([StoryDeclarativePluginSpec].self, from: data) else { return [] }
        let flags = defaults.dictionary(forKey: hasScriptMapKey) as? [String: Bool] ?? [:]
        var seen = Set<String>()
        return specs.compactMap { spec in
            guard spec.enabled, !StoryTavernLibrary.isLibrary(spec.id), seen.insert(spec.id).inserted,
                  source(spec) != nil || (flags[spec.id] == true && FileManager.default.fileExists(
                    atPath: scriptFileURL(forPluginID: spec.id, directory: directory).path)) else { return nil }
            return PanelEntry(id: spec.id, title: spec.name.isEmpty ? spec.id : spec.name)
        }
    }

    public static func hasExternalScript(forPluginID id: String, defaults: UserDefaults = .standard, directory: URL? = nil) -> Bool {
        storageLock.lock(); defer { storageLock.unlock() }
        guard let data = defaults.data(forKey: defaultsKey),
              let specs = try? JSONDecoder().decode([StoryDeclarativePluginSpec].self, from: data),
              let match = specs.first(where: { $0.id == id }) else { return false }
        if source(match) != nil { return true }
        let flags = defaults.dictionary(forKey: hasScriptMapKey) as? [String: Bool]
        return flags?[id] == true && FileManager.default.fileExists(atPath: scriptFileURL(forPluginID: id, directory: directory).path)
    }

    /// Check a single mounted helper without migrating legacy inline scripts or
    /// loading unrelated script files. The host strips only surrounding whitespace.
    public static func matchesEnabledHelper(
        id: String, mountedSource: String, metadata: String,
        defaults: UserDefaults = .standard, directory: URL? = nil, bundleDirectory: URL? = nil
    ) -> Bool {
        storageLock.lock(); defer { storageLock.unlock() }
        guard !Task.isCancelled, !mountedSource.isEmpty,
              let data = defaults.data(forKey: defaultsKey),
              let specs = try? JSONDecoder().decode([StoryDeclarativePluginSpec].self, from: data),
              let match = specs.first(where: { $0.id.utf8.elementsEqual(id.utf8) }), match.enabled,
              let bundle = StoryPluginBundleStorage.load(forPluginID: id, directory: bundleDirectory),
              bundle.files.isEmpty, bundle.pluginID.utf8.elementsEqual(id.utf8),
              let helper = bundle.helperScriptJSON, helper.utf8.elementsEqual(metadata.utf8) else { return false }
        let script: String
        if let inline = source(match) {
            script = inline
        } else {
            let flags = defaults.dictionary(forKey: hasScriptMapKey) as? [String: Bool]
            guard flags?[id] == true,
                  let data = try? Data(contentsOf: scriptFileURL(forPluginID: id, directory: directory)),
                  let body = String(data: data, encoding: .utf8)
            else { return false }
            script = body
        }
        return script.trimmingCharacters(in: .whitespacesAndNewlines).utf8.elementsEqual(mountedSource.utf8)
    }

    /// A leftover file never grants a declarative row execution rights. Preserve
    /// stored local choices during the old inline-to-disk migration.
    public static func loadAll(defaults: UserDefaults = .standard, directory: URL? = nil) -> [StoryDeclarativePluginSpec] {
        load(defaults: defaults, directory: directory, enabledOnly: false, matching: nil)
    }

    /// A panel or turn only needs the enabled scripts. Filter the lightweight
    /// declarations before opening files. Only a full load migrates old data.
    public static func loadEnabled(matching id: String? = nil, defaults: UserDefaults = .standard,
                                   directory: URL? = nil) -> [StoryDeclarativePluginSpec] {
        load(defaults: defaults, directory: directory, enabledOnly: true, matching: id)
    }

    private static func load(defaults: UserDefaults, directory: URL?, enabledOnly: Bool,
                             matching id: String?) -> [StoryDeclarativePluginSpec] {
        storageLock.lock(); defer { storageLock.unlock() }
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([StoryDeclarativePluginSpec].self, from: data) else { return [] }
        let flags = defaults.dictionary(forKey: hasScriptMapKey) as? [String: Bool] ?? [:]
        var hasLegacy = false
        let hydrated: [StoryDeclarativePluginSpec] = decoded.compactMap { spec in
            if enabledOnly && !spec.enabled { return nil }
            if let id, id != spec.id { return nil }
            if source(spec) != nil {
                hasLegacy = true
                return spec
            }
            guard flags[spec.id] == true else { return copy(spec, enabled: spec.enabled, source: nil) }
            let file = scriptFileURL(forPluginID: spec.id, directory: directory)
            let diskScript = (try? Data(contentsOf: file)).flatMap { String(data: $0, encoding: .utf8) }
            return copy(spec, enabled: spec.enabled, source: diskScript)
        }
        if hasLegacy && !enabledOnly {
            // Only write legacy payloads. A failed read of an unrelated file
            // cannot erase it, and a failed migration leaves inline data intact.
            _ = saveAll(decoded, defaults: defaults, directory: directory)
        }
        return hydrated
    }

    /// Only the player's install action can supply enableNew. Files cannot
    /// opt themselves in. Reimports keep the local choice or revoke on change.
    @discardableResult
    public static func install(
        _ spec: StoryDeclarativePluginSpec, bundle: StoryPluginBundleStorage.Bundle? = nil, version: String? = nil,
        defaults: UserDefaults = .standard, directory: URL? = nil, bundleDirectory: URL? = nil,
        previousMetadata: Data? = nil, restoring revision: UUID? = nil, enableNew: Bool = false
    ) throws -> StoryDeclarativePluginSpec {
        storageLock.lock(); defer { storageLock.unlock() }
        try Task.checkCancellation()
        guard !spec.id.isEmpty, bundle == nil || bundle?.pluginID == spec.id else { throw StoryPluginRemoteFetchError.incompleteBundle }
        let file = scriptFileURL(forPluginID: spec.id, directory: directory)
        let fm = FileManager.default
        let incoming = source(spec).map { Data($0.utf8) }
        var flags = defaults.dictionary(forKey: hasScriptMapKey) as? [String: Bool] ?? [:]
        var versions = defaults.dictionary(forKey: versionsKey) as? [String: String] ?? [:]
        var versionHash: String? = Data(SHA256.hash(data: Data((version ?? "").utf8))).base64EncodedString()
        var specs: [StoryDeclarativePluginSpec] = []
        let previousData = defaults.data(forKey: defaultsKey)
        if let previousData {
            specs = try JSONDecoder().decode([StoryDeclarativePluginSpec].self, from: previousData)
        }
        let oldScript = fm.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        var identical = false
        let oldIndex = specs.firstIndex { $0.id == spec.id }
        var enabled = oldIndex == nil && enableNew && !StoryTavernLibrary.isLibrary(spec.id) && bundle?.library == nil
        if oldIndex == nil, let incoming, revision == nil,
           spec.id.hasPrefix("tavern-local:") || spec.id.hasPrefix("tavern-remote:") {
            // Old standalone installs shared one key. Don't infer an owner from
            // that key alone or run an identical installation a second time.
            if let legacy = specs.first(where: { $0.id == "tavern:Tavern Plugin" }) {
                let url = scriptFileURL(forPluginID: legacy.id, directory: directory)
                let previous = source(legacy).map { Data($0.utf8) } ?? (flags[legacy.id] == true ? try? Data(contentsOf: url) : nil)
                if previous == incoming {
                    var candidate = bundle
                    candidate?.pluginID = legacy.id
                    let old = StoryPluginBundleStorage.load(forPluginID: legacy.id, directory: bundleDirectory)
                    if candidate == old {
                        return copy(legacy, enabled: legacy.enabled, source: String(data: incoming, encoding: .utf8))
                    }
                    enabled = false
                }
            }
            // Two picker copies can have the same name and unrelated code.
            // Keep both, but don't start a possible upgrade alongside the old one.
            if spec.id.hasPrefix("tavern-local:"),
               specs.contains(where: { $0.id.hasPrefix("tavern-local:") && $0.name == spec.name }) {
                enabled = false
            }
        }
        let bundleFile = StoryPluginBundleStorage.bundleFileURL(forPluginID: spec.id, directory: bundleDirectory)
        let versionFile = file.deletingPathExtension().appendingPathExtension("version")
        let archiveFile = rollbackURL(spec.id, directory: directory)
        let oldBundle = StoryPluginBundleStorage.load(forPluginID: spec.id, directory: bundleDirectory)
        let oldVersion = fm.fileExists(atPath: versionFile.path) ? try String(contentsOf: versionFile, encoding: .utf8) : nil
        var changes: [(URL, Data?)] = []
        if let revision {
            guard oldIndex != nil, let archived = try pendingRollback(forPluginID: spec.id, directory: directory),
                  archived.revision == revision, archived.bundle == bundle, archived.version == version,
                  source(archived.spec).map({ Data($0.utf8) }) == incoming, try sameDefinition(archived.spec, spec) else {
                throw StoryPluginRemoteFetchError.incompleteBundle
            }
            versionHash = archived.versionHash
        }
        if let oldIndex {
            let old = specs[oldIndex]
            let previousSource = source(old).map { Data($0.utf8) } ?? (flags[spec.id] == true ? oldScript : nil)
            let previousText = previousSource.flatMap { String(data: $0, encoding: .utf8) }
            guard flags[spec.id] != true || previousText != nil,
                  oldBundle != nil || !fm.fileExists(atPath: bundleFile.path),
                  oldBundle == nil || oldBundle?.pluginID == spec.id else {
                throw StoryPluginRemoteFetchError.incompleteBundle
            }
            if revision == nil, spec.id.hasPrefix("tavern-local:"), let incoming, previousSource == incoming,
               oldBundle == nil, bundle == nil, version == nil, oldVersion == nil {
                // A file provider may rename an unchanged copy.
                return copy(old, enabled: old.enabled, source: spec.scriptSource)
            }
            if revision == nil, previousSource == incoming, versions[spec.id].map({ $0 == versionHash }) ?? true,
               oldBundle == bundle, try sameDefinition(old, spec) {
                identical = true
                enabled = old.enabled
            } else {
                let archived = Rollback(spec: copy(old, enabled: false, source: previousText), bundle: oldBundle,
                                        version: oldVersion, metadata: previousMetadata, revision: UUID(),
                                        versionHash: versions[spec.id])
                changes.append((archiveFile, try JSONEncoder().encode(archived)))
            }
        } else if fm.fileExists(atPath: archiveFile.path) {
            changes.append((archiveFile, nil))
        }
        let installed = copy(spec, enabled: enabled, source: source(spec))
        let light = copy(installed, enabled: enabled, source: nil)
        if let oldIndex { specs[oldIndex] = light }
        else { specs.append(light) }
        let encoded = try JSONEncoder().encode(specs)
        // Prevent a changed script inheriting the previous grant if interrupted
        // between publishing the script and its assets.
        var disabled: Data?
        if !identical, let oldIndex, let previousData {
            var rows = try JSONDecoder().decode([StoryDeclarativePluginSpec].self, from: previousData)
            rows[oldIndex] = copy(rows[oldIndex], enabled: false, source: rows[oldIndex].scriptSource)
            disabled = try JSONEncoder().encode(rows)
        }
        if oldVersion != version { changes.append((versionFile, version.map { Data($0.utf8) })) }
        if incoming != oldScript { changes.append((file, incoming)) }
        if oldBundle != bundle || (oldBundle == nil && fm.fileExists(atPath: bundleFile.path)) {
            let data = try bundle.map { try StoryPluginBundleStorage.encoded($0) }
            changes.append((bundleFile, data))
        }
        try publishFiles(changes, defaults: defaults, disabled: disabled, original: previousData)
        flags[spec.id] = incoming != nil
        versions[spec.id] = versionHash
        defaults.set(flags, forKey: hasScriptMapKey)
        defaults.set(versions, forKey: versionsKey)
        defaults.set(encoded, forKey: defaultsKey)
        if !identical {
            var rows = lifecycle(defaults)
            let event = oldIndex == nil ? "install" : "update"
            if incoming != nil, let bundle, bundle.files[bundle.entryPath] != nil,
               let hooks = bundle.manifest?.hooks, hooks[event] != nil || hooks["enable"] != nil {
                let onEnable = hooks["enable"] != nil
                var pending = hooks[event] == nil ? [] : [event]
                if enabled && onEnable { pending.append("enable") }
                rows[spec.id] = LifecycleTicket(revision: UUID(), pending: pending, onEnable: onEnable)
            } else {
                rows.removeValue(forKey: spec.id)
            }
            saveLifecycle(rows, defaults: defaults)
        }
        return installed
    }

    /// Update one user-reviewed row. A stale sheet cannot overwrite a newer
    /// installation, remove unrelated rows or replace a script with nil.
    public static func change(
        _ expected: StoryDeclarativePluginSpec, enabled: Bool?,
        defaults: UserDefaults = .standard, directory: URL? = nil, bundleDirectory: URL? = nil
    ) throws -> [StoryDeclarativePluginSpec] {
        storageLock.lock(); defer { storageLock.unlock() }
        var current = loadAll(defaults: defaults, directory: directory)
        guard let index = current.firstIndex(where: { $0.id == expected.id }),
              current[index].enabled == expected.enabled, try sameDefinition(current[index], expected),
              source(current[index]).map({ Data($0.utf8) }) == source(expected).map({ Data($0.utf8) }),
              let data = defaults.data(forKey: defaultsKey) else {
            throw StoryPluginRemoteFetchError.incompleteBundle
        }
        var saved = try JSONDecoder().decode([StoryDeclarativePluginSpec].self, from: data)
        guard saved.indices.contains(index), saved[index].id == expected.id else { throw StoryPluginRemoteFetchError.incompleteBundle }
        if let enabled {
            let flags = defaults.dictionary(forKey: hasScriptMapKey) as? [String: Bool]
            if enabled, flags?[expected.id] == true, source(current[index]) == nil { throw StoryPluginRemoteFetchError.incompleteBundle }
            saved[index] = copy(saved[index], enabled: enabled, source: saved[index].scriptSource)
            current[index] = copy(current[index], enabled: enabled, source: current[index].scriptSource)
        } else {
            saved.remove(at: index)
            current.remove(at: index)
        }
        let encoded = try JSONEncoder().encode(saved)
        if enabled == nil {
            let script = scriptFileURL(forPluginID: expected.id, directory: directory)
            let files = [script, script.deletingPathExtension().appendingPathExtension("version"),
                         rollbackURL(expected.id, directory: directory),
                         StoryPluginBundleStorage.bundleFileURL(forPluginID: expected.id, directory: bundleDirectory)]
            let present = files.filter { FileManager.default.fileExists(atPath: $0.path) }
            try publishFiles(present.map { ($0, nil) }, defaults: defaults, disabled: encoded, original: data)
        } else {
            defaults.set(encoded, forKey: defaultsKey)
        }
        var rows = lifecycle(defaults)
        if enabled == nil {
            rows.removeValue(forKey: expected.id)
            saveLifecycle(rows, defaults: defaults)
        } else if let enabled, enabled != expected.enabled, var ticket = rows[expected.id] {
            ticket.revision = UUID()
            ticket.pending.removeAll { $0 == "enable" }
            if enabled, ticket.onEnable { ticket.pending.append("enable") }
            rows[expected.id] = ticket
            saveLifecycle(rows, defaults: defaults)
        }
        if enabled == nil {
            var flags = defaults.dictionary(forKey: hasScriptMapKey) as? [String: Bool] ?? [:]
            flags.removeValue(forKey: expected.id)
            defaults.set(flags, forKey: hasScriptMapKey)
            var versions = defaults.dictionary(forKey: versionsKey) as? [String: String] ?? [:]
            versions.removeValue(forKey: expected.id)
            defaults.set(versions, forKey: versionsKey)
        }
        return current
    }

    /// Preserve declared external payloads when saving light rows. Publish
    /// lightweight metadata only after every changed payload has been saved.
    @discardableResult
    public static func saveAll(_ specs: [StoryDeclarativePluginSpec], defaults: UserDefaults = .standard, directory: URL? = nil) -> Bool {
        storageLock.lock(); defer { storageLock.unlock() }
        guard Set(specs.map(\.id)).count == specs.count else { return false }
        let dir = directory ?? defaultDirectory()
        let fm = FileManager.default
        var rollback: [(URL, Data?)] = []
        do {
            let priorData = defaults.data(forKey: defaultsKey)
            let prior = try priorData.map { try JSONDecoder().decode([StoryDeclarativePluginSpec].self, from: $0) } ?? []
            let oldFlags = defaults.dictionary(forKey: hasScriptMapKey) as? [String: Bool] ?? [:]
            var nextFlags: [String: Bool] = [:]
            var light: [StoryDeclarativePluginSpec] = []
            for spec in specs {
                let old = prior.first { $0.id == spec.id }
                let text = source(spec) ?? source(old)
                if let text {
                    let bytes = Data(text.utf8)
                    let target = scriptFileURL(forPluginID: spec.id, directory: dir)
                    let backup = fm.fileExists(atPath: target.path) ? try Data(contentsOf: target) : nil
                    if backup != bytes {
                        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                        try bytes.write(to: target, options: .atomic)
                        rollback.append((target, backup))
                    }
                }
                nextFlags[spec.id] = text != nil || (old != nil && oldFlags[spec.id] == true)
                light.append(copy(spec, enabled: spec.enabled, source: nil))
            }
            let encoded = try JSONEncoder().encode(light)
            defaults.set(nextFlags, forKey: hasScriptMapKey)
            defaults.set(encoded, forKey: defaultsKey)
            for old in prior where nextFlags[old.id] == nil && oldFlags[old.id] == true {
                try? fm.removeItem(at: scriptFileURL(forPluginID: old.id, directory: dir))
            }
            return true
        } catch {
            for (target, backup) in rollback.reversed() {
                if let backup { try? backup.write(to: target, options: .atomic) }
                else { try? fm.removeItem(at: target) }
            }
            return false
        }
    }
}

/// Persistent `localStorage` and `extensionSettings` backing store shared between interactive
/// plugin WebViews and headless pre/post-reply hook runners.
public final class StoryPluginWebStorageStore: @unchecked Sendable {
    public static let shared = StoryPluginWebStorageStore()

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

    private func readStorage() throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: storageFileURL.path) else { return [:] }
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: storageFileURL))
    }

    private func readSettings() throws -> Data {
        guard FileManager.default.fileExists(atPath: extensionSettingsFileURL.path) else { return Data("{}".utf8) }
        let data = try Data(contentsOf: extensionSettingsFileURL)
        guard try JSONSerialization.jsonObject(with: data) is [String: Any] else { throw Failure.invalid }
        return data
    }

    private enum Failure: Error { case conflict, invalid }

    /// The next whole page snapshot is a proposal. Apply only its changes
    /// against what this page actually saw. Do not sort by size or evict keys.
    @discardableResult
    public func replaceLocalStorage(_ next: [String: String], matching previous: [String: String]? = nil) -> Bool {
        lock.withLock {
            do {
                let current = try readStorage()
                var merged = current
                if let previous {
                    for key in Set(next.keys).union(previous.keys) where next[key] != previous[key] {
                        guard current[key] == previous[key] || current[key] == next[key] else { return false }
                        merged[key] = next[key]
                    }
                } else { merged = next }
                if merged == current { return true }
                let encoded = try JSONEncoder().encode(merged)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try encoded.write(to: storageFileURL, options: [.atomic])
                return true
            } catch { return false }
        }
    }

    public func loadLocalStorage() -> [String: String] {
        lock.withLock { (try? readStorage()) ?? [:] }
    }

    public func loadExtensionSettingsJSONData() -> Data {
        lock.withLock { (try? readSettings()) ?? Data("{}".utf8) }
    }

    /// NSDictionary comparison considers true and 1 equal. Canonical JSON
    /// preserves those types, absence vs null, and array order.
    private static func equivalent(_ a: Any?, _ b: Any?) throws -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .fragmentsAllowed]
        return try JSONSerialization.data(withJSONObject: a, options: options)
            == JSONSerialization.data(withJSONObject: b, options: options)
    }

    private static func combine(
        _ next: [String: Any], previous: [String: Any], current: [String: Any]
    ) throws -> [String: Any] {
        var result = current
        for key in Set(next.keys).union(previous.keys) {
            if try equivalent(previous[key], next[key]) { continue }
            if try equivalent(current[key], previous[key]) || equivalent(current[key], next[key]) {
                result[key] = next[key]
            } else if let desired = next[key] as? [String: Any],
                      let latest = current[key] as? [String: Any],
                      previous[key] == nil || previous[key] is [String: Any] {
                result[key] = try combine(desired, previous: previous[key] as? [String: Any] ?? [:], current: latest)
            } else { throw Failure.conflict }
        }
        return result
    }

    @discardableResult
    public func saveExtensionSettingsJSONData(_ data: Data, matching previous: Data? = nil) -> Bool {
        lock.withLock {
            do {
                guard let next = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
                let disk = try readSettings()
                if disk == data { return true }
                let encoded: Data
                if let previous, disk != previous {
                    guard let before = try JSONSerialization.jsonObject(with: previous) as? [String: Any],
                          let current = try JSONSerialization.jsonObject(with: disk) as? [String: Any] else { return false }
                    let merged = try Self.combine(next, previous: before, current: current)
                    if try Self.equivalent(merged, current) { return true }
                    encoded = try JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys])
                } else { encoded = data }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try encoded.write(to: extensionSettingsFileURL, options: [.atomic])
                return true
            } catch { return false }
        }
    }

    /// Keep this per-page value in sync with the page's view, including
    /// saves staged for a generation. Changes by another page stay on disk.
    public struct Page: Sendable {
        public private(set) var storage: [String: String] = [:]
        public private(set) var settings = Data("{}".utf8)
        public init() {}

        public mutating func load(from store: StoryPluginWebStorageStore = .shared) {
            storage = store.loadLocalStorage()
            settings = store.loadExtensionSettingsJSONData()
        }

        /// A warm document may outlive a different session's settings edit. Compare the
        /// page's own baseline, including JSON types, before presenting it interactively.
        public func isCurrent(in store: StoryPluginWebStorageStore = .shared) -> Bool {
            store.lock.withLock {
                do {
                    guard storage == (try store.readStorage()) else { return false }
                    let current = try store.readSettings()
                    if current == settings { return true }
                    return try StoryPluginWebStorageStore.equivalent(
                        JSONSerialization.jsonObject(with: settings), JSONSerialization.jsonObject(with: current)
                    )
                } catch { return false }
            }
        }

        public mutating func saveStorage(_ next: [String: String], to store: StoryPluginWebStorageStore = .shared) -> Bool {
            guard store.replaceLocalStorage(next, matching: storage) else { return false }
            storage = next
            return true
        }

        public mutating func saveSettings(_ next: Data, to store: StoryPluginWebStorageStore = .shared) -> Bool {
            guard store.saveExtensionSettingsJSONData(next, matching: settings) else { return false }
            settings = next
            return true
        }
    }
}

/// Multi-file bundle cache (`manifest.css` + relative `.js`/`.json` modules) stored on disk per plugin ID.
public enum StoryPluginBundleStorage {
    public struct Bundle: Codable, Equatable, Sendable {
        public fileprivate(set) var pluginID: String
        public var entryPath: String
        public var cssText: String?
        public var files: [String: Data]
        public var manifest: StoryTavernManifest?
        /// Optional for backward compatibility with extension and helper bundles.
        public var library: StoryTavernLibrary?
        /// Archival bytes for rollback/export only. The WebKit payload is built
        /// separately from the typed manifest and explicit public resources.
        public var originalManifest: Data?
        public var helperScriptJSON: String?
        public var manifestRoot: String?
        public var extensionFolder: String?
        public var cssPath: String?
        /// Only explicit worker entry points are eligible for the same-origin
        /// Blob bridge. Dependencies and arbitrary package assets stay separate.
        public var workerPaths: [String]?
        /// Direct Worker constructor literals and the exact installed paths
        /// they resolve to. A collision must not select a worker arbitrarily.
        public var workerAliases: [String: [String]]?
        public struct WorkerImport: Codable, Equatable, Sendable {
            public let start: Int, length: Int
            public let path: String
        }
        public var workerImports: [String: [WorkerImport]]?

        public var workerSources: [String: String] {
            var result = [String: String]()
            var paths = Set(workerPaths ?? [])
            for list in (workerImports ?? [:]).values {
                for item in list { paths.insert(item.path) }
            }
            for path in paths where ["js", "mjs", "json"].contains((path as NSString).pathExtension.lowercased()) {
                guard let data = files[path], let text = String(data: data, encoding: .utf8) else { continue }
                result[path] = text
            }
            return result
        }
        public var missingAssetCount: Int?

        public init(pluginID: String, entryPath: String = "index.js", cssText: String? = nil, files: [String: Data] = [:],
                    manifest: StoryTavernManifest? = nil, helperScriptJSON: String? = nil) {
            self.pluginID = pluginID
            self.entryPath = entryPath
            self.cssText = cssText
            self.files = files
            self.manifest = manifest
            self.helperScriptJSON = helperScriptJSON
        }
    }

    public static let maxBundleBytes = StoryBuffer.maxBytes

    public static func defaultDirectory() -> URL {
        #if DEBUG && targetEnvironment(simulator)
        if let root = StoryDeclarativePluginStorage.panelFixtureRoot {
            return root.appendingPathComponent("Bundles", isDirectory: true)
        }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("YueJing/StoryPluginBundles", isDirectory: true)
    }

    fileprivate static func bundleFileURL(forPluginID id: String, directory: URL? = nil) -> URL {
        let dir = directory ?? defaultDirectory()
        return dir.appendingPathComponent("\(pluginDigest(for: id)).json", isDirectory: false)
    }

    public static func pluginDigest(for id: String) -> String {
        let digest = SHA256.hash(data: Data(id.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // The legacy compatibility writer may only produce a scratch copy. A
    // caller passing a production path or a symlink must not change reviewed
    // modules without going through the installation and rollback transaction.
    static func scratchDirectory(_ directory: URL) throws -> URL {
        let files = FileManager.default
        let temp = files.temporaryDirectory
        let canonical = temp.resolvingSymlinksInPath().standardizedFileURL
        let parts = directory.pathComponents
        guard directory.isFileURL, (directory.host ?? "").isEmpty,
              directory.query == nil, directory.fragment == nil,
              let base = [temp, canonical].first(where: { parts.starts(with: $0.pathComponents) }),
              parts.count > base.pathComponents.count else { throw StoryPluginRemoteFetchError.bundleWriteFailed }
        var target = canonical
        for part in parts.dropFirst(base.pathComponents.count) {
            guard !part.isEmpty, part != ".", part != "..", !part.contains("/"), !part.contains("\0") else {
                throw StoryPluginRemoteFetchError.bundleWriteFailed
            }
            target.appendPathComponent(part, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard (try? files.destinationOfSymbolicLink(atPath: target.path)) == nil,
                  !files.fileExists(atPath: target.path, isDirectory: &isDirectory) || isDirectory.boolValue else {
                throw StoryPluginRemoteFetchError.bundleWriteFailed
            }
        }
        // Application Support can itself fall back to the temporary directory.
        for live in [defaultDirectory(), StoryDeclarativePluginStorage.defaultDirectory()] {
            let components = live.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            if target.pathComponents.starts(with: components, by: { $0.caseInsensitiveCompare($1) == .orderedSame }) {
                throw StoryPluginRemoteFetchError.bundleWriteFailed
            }
        }
        return target
    }

    static func publish(_ bundle: Bundle, directory requested: URL) throws {
        StoryDeclarativePluginStorage.storageLock.lock(); defer { StoryDeclarativePluginStorage.storageLock.unlock() }
        try Task.checkCancellation()
        let directory = try scratchDirectory(requested)
        let file = bundleFileURL(forPluginID: bundle.pluginID, directory: directory)
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil else {
            throw StoryPluginRemoteFetchError.bundleWriteFailed
        }
        do {
            if !bundle.files.isEmpty || bundle.cssText != nil || bundle.manifest != nil ||
                bundle.originalManifest != nil || bundle.helperScriptJSON != nil {
                try save(bundle, directory: directory)
            } else {
                // A standalone script must not inherit a previous installation's modules or CSS.
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw StoryPluginRemoteFetchError.bundleWriteFailed
        }
    }

    fileprivate static func encoded(_ bundle: Bundle) throws -> Data {
        let total = bundle.files.values.reduce(0) { $0 + $1.count } + (bundle.cssText?.utf8.count ?? 0)
        guard total <= maxBundleBytes else { throw StoryPluginRemoteFetchError.bundleWriteFailed }
        return try JSONEncoder().encode(bundle)
    }

    public static func save(_ bundle: Bundle, directory: URL? = nil) throws {
        StoryDeclarativePluginStorage.storageLock.lock(); defer { StoryDeclarativePluginStorage.storageLock.unlock() }
        let file = bundleFileURL(forPluginID: bundle.pluginID, directory: directory)
        let data = try encoded(bundle)
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    public static func load(forPluginID id: String, directory: URL? = nil) -> Bundle? {
        StoryDeclarativePluginStorage.storageLock.lock(); defer { StoryDeclarativePluginStorage.storageLock.unlock() }
        guard let data = try? Data(contentsOf: bundleFileURL(forPluginID: id, directory: directory)) else { return nil }
        return try? JSONDecoder().decode(Bundle.self, from: data)
    }

    public static func remove(forPluginID id: String, directory: URL? = nil) {
        StoryDeclarativePluginStorage.storageLock.lock(); defer { StoryDeclarativePluginStorage.storageLock.unlock() }
        try? FileManager.default.removeItem(at: bundleFileURL(forPluginID: id, directory: directory))
    }

    public static func asset(pluginID: String, path: String, directory: URL? = nil) -> (data: Data, mimeType: String)? {
        guard let bundle = load(forPluginID: pluginID, directory: directory) else { return nil }
        return asset(in: bundle, path: path)
    }

    public static func asset(in bundle: Bundle, path: String) -> (data: Data, mimeType: String)? {
        let normalized = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !normalized.isEmpty, !normalized.split(separator: "/").contains("..") else { return nil }
        if normalized == bundle.cssPath, let css = bundle.cssText {
            return (Data(css.utf8), mimeType(for: normalized))
        }
        for candidate in [normalized, normalized + ".js", normalized + ".mjs", normalized + "/index.js"] {
            if let hit = bundle.files[candidate] ?? bundle.files["./" + candidate] {
                return (hit, mimeType(for: candidate))
            }
        }
        return nil
    }

    public static func mimeType(for path: String) -> String {
        let lower = path.lowercased()
        if (lower as NSString).pathExtension.isEmpty || lower.hasSuffix(".js") || lower.hasSuffix(".mjs") { return "application/javascript; charset=utf-8" }
        if lower.hasSuffix(".css") { return "text/css; charset=utf-8" }
        if lower.hasSuffix(".json") { return "application/json; charset=utf-8" }
        if lower.hasSuffix(".html") || lower.hasSuffix(".htm") { return "text/html; charset=utf-8" }
        if lower.hasSuffix(".svg") { return "image/svg+xml" }
        switch (lower as NSString).pathExtension {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "avif": return "image/avif"
        case "ico": return "image/x-icon"
        case "woff", "woff2", "ttf", "otf": return "font/" + (lower as NSString).pathExtension
        case "txt", "hbs", "handlebars": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}
