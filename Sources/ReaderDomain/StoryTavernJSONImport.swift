import CryptoKit
import Foundation

/// Small, content-free facts for the review sheet and the installed plugin row.
/// These are textual indicators, not a receipt that the plugin ran.
public struct StoryTavernHelperSummary: Codable, Equatable, Sendable {
    public let enabled: Bool?
    public let buttonEnabled: Bool?
    public let buttonCount: Int
    public let visibleButtonCount: Int
    public let sourceBytes: Int
    public let derivedID: Bool
    public let assignsFetch: Bool
    public let networkAPIs: [String]
    public let storageAPIs: [String]

    init(enabled: Bool?, buttonEnabled: Bool?, buttonCount: Int, visibleButtonCount: Int,
         sourceBytes: Int, derivedID: Bool, assignsFetch: Bool, features: Set<String>) {
        self.enabled = enabled
        self.buttonEnabled = buttonEnabled
        self.buttonCount = buttonCount
        self.visibleButtonCount = visibleButtonCount
        self.sourceBytes = sourceBytes
        self.derivedID = derivedID
        self.assignsFetch = assignsFetch
        networkAPIs = ["fetch", "XMLHttpRequest", "WebSocket", "axios", "ajax"].filter(features.contains)
        storageAPIs = ["localStorage", "sessionStorage", "indexedDB"].filter(features.contains)
    }

    static func validateControls(_ object: [String: Any]) throws {
        let failure = StoryTavernJSONImport.Failure.invalidControls
        if let enabled = object["enabled"], !(enabled is Bool) { throw failure }
        guard let button = object["button"] else { return }
        guard let group = button as? [String: Any] else { throw failure }
        if let enabled = group["enabled"], !(enabled is Bool) { throw failure }
        guard let raw = group["buttons"] else { return }
        guard let rows = raw as? [[String: Any]] else { throw failure }
        for row in rows {
            if let visible = row["visible"], !(visible is Bool) { throw failure }
        }
    }

    static func visibleButtons(_ rows: [[String: Any]], enabled: Bool?) -> [String] {
        guard enabled != false else { return [] }
        var seen = Set<String>()
        return rows.compactMap { row in
            guard row["visible"] as? Bool != false, let name = row["name"] as? String,
                  name.contains(where: { !$0.isWhitespace }), seen.insert(name).inserted else { return nil }
            // The event key is the author's exact string. Keep hidden and duplicate
            // rows in the helper bundle even though they don't add an action here.
            return name
        }
    }

    static func identity(source: String, fields: String, tools: [StoryDeclarativePluginSpec.Tool]) -> String {
        // Never use a filename, import position or display name alone as a storage key.
        // Fields are the sanitized, sorted helper JSON; encoded JSON cannot contain a raw NUL.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var digest = SHA256()
        digest.update(data: Data(fields.utf8))
        digest.update(data: Data([0]))
        if let data = try? encoder.encode(tools) { digest.update(data: data) }
        digest.update(data: Data([0]))
        digest.update(data: Data(source.utf8))
        return "tavern-helper:" + digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// A prepared local import owns the exact reviewed bytes via its script and helper
/// fields. Saving must not reopen the picker URL or reparse a potentially changed file.
public enum StoryTavernJSONImport {
    public enum Failure: LocalizedError, Equatable {
        case unreadable, tooLarge, malformed, unsupported, preset, invalidControls, invalidScript
        case missingScript, missingIdentity, duplicateID, reservedID, damagedMetadata

        public var errorDescription: String? {
            switch self {
            case .unreadable: return "无法读取文件，请先在「文件」中下载到本机。"
            case .tooLarge: return "文件超过当前插件宿主的 64 MiB 读取上限。请按脚本分别导出。"
            case .malformed: return "无法解析 JSON，请检查文件是否完整。"
            case .invalidScript: return "没有读到可用的脚本，请选择包含正文的 UTF-8 文件。"
            case .unsupported: return "没有识别到酒馆助手脚本、插件规则、扩展清单或工具声明。"
            case .preset: return "这是带提示词顺序的完整预设，请从「叙事预设」导入。"
            case .invalidControls: return "脚本开关或按钮设置格式有误。请检查 enabled、buttons 和 visible。"
            case .missingScript: return "酒馆助手脚本缺少有效的 content 正文，请重新导出脚本。"
            case .missingIdentity: return "插件缺少有效的名称或标识。"
            case .duplicateID: return "有多个插件指向同一标识。请分别导出或调整目标，避免相互覆盖。"
            case .reservedID: return "该标识属于共享库，不能作为普通插件导入。"
            case .damagedMetadata: return "无法完整读取助手数据和按钮设置，未保存脚本。"
            }
        }
    }

    public struct Item: Identifiable, Sendable {
        public let mapping: StoryTavernPluginMapper.Mapping
        public let tier: StoryPluginCompatibilityTier
        public let highlights: [String]
        public var id: String { mapping.spec.id }

        /// Only called after the user has chosen and reviewed a specific same-name
        /// installation. Keep its identity so per-plugin data and rollback stay attached.
        public func targeting(_ target: String) throws -> Self {
            guard target != id else { return self }
            let spec = mapping.spec
            guard mapping.helperSummary?.derivedID == true,
                  target == "tavern:\(spec.name)" || target.hasPrefix("tavern-helper:") else {
                throw Failure.missingIdentity
            }
            let renamed = StoryDeclarativePluginSpec(id: target, name: spec.name, enabled: spec.enabled,
                tools: spec.tools, rules: spec.rules, scriptSource: spec.scriptSource)
            return .init(mapping: .init(spec: renamed, unmappedFeatures: mapping.unmappedFeatures,
                format: mapping.format, scriptButtons: mapping.scriptButtons, info: mapping.info,
                helperScriptJSON: mapping.helperScriptJSON, helperSummary: mapping.helperSummary),
                tier: tier, highlights: highlights)
        }
    }

    private static func readFile(_ url: URL) throws -> Data {
        try Task.checkCancellation()
        guard url.isFileURL else { throw Failure.unreadable }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let properties = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              properties.isRegularFile == true, properties.isSymbolicLink != true else { throw Failure.unreadable }
        if let size = properties.fileSize, size > StoryTavernPluginMapper.scriptLimit { throw Failure.tooLarge }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw Failure.unreadable }
        return data
    }

    public static func inspect(_ url: URL) async throws -> [Item] {
        let data = try readFile(url)
        return try inspect(data, fallbackName: url.deletingPathExtension().lastPathComponent)
    }

    public enum ScriptFile: Sendable {
        case script(Item), json
    }

    /// Keep file access, source hashing and the capability scan outside the
    /// picker actor. A JSON export disguised as text still needs JSON review.
    public static func inspectScript(_ url: URL) async throws -> ScriptFile {
        let data = try readFile(url)
        guard data.count <= StoryTavernPluginMapper.scriptLimit else { throw Failure.tooLarge }
        guard let text = String(data: data, encoding: .utf8) else { throw Failure.invalidScript }
        try Task.checkCancellation()
        let mapping = StoryTavernPluginMapper.map(manifestJSON: nil, scriptSource: text, standaloneURL: url)
        guard mapping.format == .rawScript else { return .json }
        guard mapping.spec.scriptSource?.isEmpty == false else { throw Failure.invalidScript }
        try Task.checkCancellation()
        let tier = StoryTavernPluginMapper.compatibilityTier(
            for: mapping.spec, unmappedFeatures: mapping.unmappedFeatures, format: mapping.format
        )
        return .script(.init(mapping: mapping, tier: tier,
                             highlights: StoryTavernPluginMapper.unsupportedHighlights(for: mapping, tier: tier)))
    }

    public static func inspect(_ data: Data, fallbackName: String = "Tavern Plugin") throws -> [Item] {
        try Task.checkCancellation()
        guard data.count <= StoryTavernPluginMapper.scriptLimit else { throw Failure.tooLarge }
        let mappings: [StoryTavernPluginMapper.Mapping]
        do {
            mappings = try StoryTavernPluginMapper.importJSON(data, fallbackName: fallbackName)
        } catch let error as Failure { throw error }
        catch is CancellationError { throw CancellationError() }
        catch is DecodingError { throw Failure.unsupported }
        catch { throw Failure.malformed }

        var ids = Set<String>()
        return try mappings.map { mapping in
            try Task.checkCancellation()
            let spec = mapping.spec
            guard spec.id.contains(where: { !$0.isWhitespace }), spec.name.contains(where: { !$0.isWhitespace }) else {
                throw Failure.missingIdentity
            }
            guard !StoryTavernLibrary.isLibrary(spec.id) else { throw Failure.reservedID }
            guard ids.insert(spec.id).inserted else { throw Failure.duplicateID }
            if mapping.format == .tavernHelperScript {
                guard spec.scriptSource != nil else { throw Failure.missingScript }
                guard mapping.helperScriptJSON != nil, mapping.helperSummary != nil else { throw Failure.damagedMetadata }
            }
            let tier = StoryTavernPluginMapper.compatibilityTier(
                for: spec, unmappedFeatures: mapping.unmappedFeatures, format: mapping.format
            )
            return Item(mapping: mapping, tier: tier,
                        highlights: StoryTavernPluginMapper.unsupportedHighlights(for: mapping, tier: tier))
        }
    }
}
