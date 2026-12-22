import Foundation
import ZIPFoundation

public enum StoryTavernPackageError: LocalizedError, Equatable {
    case invalidArchive, missingManifest, duplicatePath, unknownManifest, changed, outside, missing(String), damaged(String), invalidEntry, tooLarge, serverPluginUnsupported(String?)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive: return "无法读取 ZIP 文件，请确认压缩包完整且没有加密。"
        case .missingManifest: return "没有找到 manifest.json。请选择带扩展清单和入口脚本的 ZIP。"
        case .duplicatePath: return "包中存在重名资源，无法判断扩展应该读取哪一份。"
        case .unknownManifest: return "找不到选中的扩展清单，请重新选择文件。"
        case .changed: return "压缩包在预览期间发生了变化。请重新选择文件。"
        case .outside: return "入口或依赖指向所选扩展目录以外。本地导入不会访问外部地址。"
        case .missing(let path): return "压缩包缺少依赖文件「\(path)」。请检查是否需要作者发布的编译版。"
        case .damaged(let path): return "无法校验「\(path)」的解压结果。请换一份完整的 ZIP。"
        case .invalidEntry: return "这份清单没有可用的 JavaScript 入口。请确认它是酒馆前端扩展。"
        case .tooLarge: return "所选扩展解压后超过当前插件宿主的资源预算。请减少附加资源或改用精简发布版。"
        case .serverPluginUnsupported(let name):
            let label = name.map { "「\($0)」" } ?? "该压缩包"
            return "检测到\(label)是 SillyTavern 桌面端 Node 后端插件（Server Plugin）。iOS 离线环境无法运行 Node.js / Express 服务端，暂不支持直接导入；可在电脑端运行并通过局域网接入，或改用纯前端扩展版本。"
        }
    }
}

/// A Files-picker copy stays read-only. Inspect and prepare never install an
/// extension or evaluate its code. A multi-extension archive has no implicit winner.
public struct StoryTavernLocalPackage: Identifiable, Sendable {
    public struct Resource: Identifiable, Equatable, Sendable {
        public let path: String
        public let size: UInt64
        fileprivate let crc: UInt32
        public var id: String { path }
    }

    public struct Preview: Sendable {
        public let manifestPath: String
        public let result: StoryRemotePluginInstallResult
        public let additional: [Resource]
        public let included: [String]
        public let bytes: Int
        public let selected: Set<String>
        public let serverDependencyNote: String?
    }

    public let id = UUID()
    public let manifests: [String]
    private let url: URL
    private let index: [String: Resource]

    private init(url: URL, index: [String: Resource], manifests: [String]) {
        self.url = url
        self.index = index
        self.manifests = manifests
    }

    public static func inspect(_ url: URL) async throws -> Self {
        try Task.checkCancellation()
        guard url.isFileURL else { throw StoryTavernPackageError.invalidArchive }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let reader = try PackageReader(url: url)
        let index = await reader.index()
        let candidates = index.keys.filter {
            ($0 as NSString).lastPathComponent.lowercased() == "manifest.json"
        }.sorted()
        guard !candidates.isEmpty else {
            if let detected = await reader.detectServerPlugin() {
                throw StoryTavernPackageError.serverPluginUnsupported(detected.isEmpty ? nil : detected)
            }
            throw StoryTavernPackageError.missingManifest
        }
        let manifests = try await reader.manifests(in: candidates)
        guard !manifests.isEmpty else {
            if let detected = await reader.detectServerPlugin() {
                throw StoryTavernPackageError.serverPluginUnsupported(detected.isEmpty ? nil : detected)
            }
            throw StoryTavernPackageError.invalidEntry
        }
        return .init(url: url, index: index, manifests: manifests)
    }

    /// Resources selected explicitly can satisfy computed fetches or imports.
    /// Keep that set separate from the graph, including on a second preview.
    public func prepare(manifest: String, adding selected: Set<String> = []) async throws -> Preview {
        try Task.checkCancellation()
        guard manifests.contains(manifest) else { throw StoryTavernPackageError.unknownManifest }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let reader = try PackageReader(url: url)
        guard await reader.index() == index else { throw StoryTavernPackageError.changed }
        let location = try PackageLocation(manifest: manifest, file: url, manifests: manifests)
        for path in selected {
            guard location.owns(path), location.prefix + path != manifest, index[location.prefix + path] != nil else {
                throw StoryTavernPackageError.outside
            }
        }
        let result: StoryRemotePluginInstallResult
        do {
            // All URL resolution goes through the existing graph builder, with
            // its fetch function supplied unconditionally by this archive.
            let items = try await StoryTavernRemoteInstaller.prepareForOpenHost(from: location.manifest.absoluteString, including: selected) { target in
                let path = try location.relativePath(of: target)
                return try await reader.read(path, in: location)
            }
            guard items.count == 1, let item = items.first, item.isManifestPlugin, item.bundle != nil else {
                throw StoryTavernPackageError.invalidEntry
            }
            result = item
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as StoryTavernPackageError {
            throw error
        } catch StoryTavernBuildManifest.Failure.outside {
            throw StoryTavernPackageError.outside
        } catch StoryTavernBuildManifest.Failure.unavailableHost(let name) {
            throw StoryTavernBuildManifest.Failure.unavailableHost(name)
        } catch let error as URLError where error.code == .dataLengthExceedsMaximum {
            throw StoryTavernPackageError.tooLarge
        } catch {
            try Task.checkCancellation()
            if let reason = await reader.lastFailure() { throw reason }
            throw StoryTavernPackageError.invalidEntry
        }
        guard let bundle = result.bundle else { throw StoryTavernPackageError.invalidEntry }
        let size = (bundle.cssText?.utf8.count ?? 0) + bundle.files.values.reduce(0) { $0 + $1.count }
        var paths = Set(bundle.files.keys)
        if let css = bundle.cssPath { paths.insert(css) }
        var available: [Resource] = []
        for entry in index.values where entry.path.hasPrefix(location.prefix) {
            try Task.checkCancellation()
            let path = String(entry.path.dropFirst(location.prefix.count))
            guard location.owns(path), (!paths.contains(path) || selected.contains(path)), entry.path != manifest else { continue }
            available.append(.init(path: path, size: entry.size, crc: entry.crc))
        }
        try Task.checkCancellation()
        guard selected.isSubset(of: paths) else { throw StoryTavernPackageError.invalidEntry }
        let hasServerFolder = index.keys.contains { path in
            let lower = path.lowercased()
            return lower.contains("/server/") || lower.hasPrefix("server/")
                || lower.contains("/server-plugins/") || lower.hasPrefix("server-plugins/")
        }
        let callsServerPluginAPI = bundle.files.contains { path, data in
            let ext = (path as NSString).pathExtension.lowercased()
            guard ["js", "mjs", "cjs", "ts"].contains(ext), data.count <= 2_000_000 else { return false }
            let text = String(decoding: data, as: UTF8.self)
            return text.contains("/api/plugins/")
        }
        let serverNote: String? = (hasServerFolder || callsServerPluginAPI)
            ? "检测到该扩展引用了酒馆桌面后端插件接口（/api/plugins/）或附带服务端目录。前端界面可正常加载，但依赖桌面 Node 后端的部分功能在 iOS 离线环境下不会生效，需搭配电脑端或局域网服务使用。"
            : nil
        return Preview(manifestPath: manifest, result: result, additional: available.sorted { $0.path < $1.path },
                       included: paths.sorted(), bytes: size, selected: selected, serverDependencyNote: serverNote)
    }
}

private struct PackageLocation: Sendable {
    let prefix: String
    let root: URL
    let manifest: URL

    private let nested: Set<String>

    init(manifest path: String, file: URL, manifests: [String]) throws {
        let leaf = (path as NSString).lastPathComponent
        let parent = String(path.dropLast(leaf.count))
        prefix = parent
        nested = Set(manifests.compactMap { other in
            guard other != path, other.hasPrefix(parent) else { return nil }
            let relative = String(other.dropFirst(parent.count))
            let folder = (relative as NSString).deletingLastPathComponent
            return folder.isEmpty ? nil : folder
        })
        var folder = parent.split(separator: "/").last.map(String.init) ?? file.deletingPathExtension().lastPathComponent
        for suffix in ["-main", "-master"] where folder.hasSuffix(suffix) && folder.count > suffix.count {
            folder.removeLast(suffix.count)
            break
        }
        // Keep the same relative depth as public/scripts/extensions/third-party.
        guard let base = URL(string: "https://package.invalid/scripts/extensions/third-party/"),
              !folder.isEmpty, folder != ".", folder != ".." else { throw StoryTavernPackageError.invalidArchive }
        root = base.appendingPathComponent(folder, isDirectory: true)
        manifest = root.appendingPathComponent(leaf)
    }

    /// The nearest extension manifest owns a resource. A web-app icon
    /// manifest or an unrelated JSON file does not split an extension in two.
    func owns(_ path: String) -> Bool {
        guard PackageReader.normalized(path) == path else { return false }
        if nested.isEmpty { return true }
        for slash in path.indices where path[slash] == "/" {
            if nested.contains(String(path[..<slash])) { return false }
        }
        return true
    }

    func relativePath(of target: URL) throws -> String {
        let target = target.standardized
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard target.scheme == root.scheme, target.host == root.host, target.port == nil,
              target.user == nil, target.password == nil, target.path.hasPrefix(base) else {
            throw StoryTavernPackageError.outside
        }
        let relative = String(target.path.dropFirst(base.count))
        guard owns(relative) else { throw StoryTavernPackageError.outside }
        return relative
    }
}

/// ZIPFoundation has a seekable archive handle. All reads stay on its actor.
/// Paths are dictionary keys only. No member is ever extracted to a filesystem URL.
private actor PackageReader {
    private let archive: Archive
    private let entries: [String: ZIPFoundation.Entry]
    private var cache: [String: Data] = [:]
    private var size = 0
    private var failure: StoryTavernPackageError?

    init(url: URL) throws {
        let archive: Archive
        do { archive = try Archive(url: url, accessMode: .read) }
        catch { throw StoryTavernPackageError.invalidArchive }
        var entries: [String: ZIPFoundation.Entry] = [:]
        for entry in archive {
            try Task.checkCancellation()
            guard entry.type == .file, let path = Self.normalized(entry.path),
                  !path.hasPrefix("__MACOSX/"), (path as NSString).lastPathComponent != ".DS_Store" else { continue }
            guard entries.updateValue(entry, forKey: path) == nil else { throw StoryTavernPackageError.duplicatePath }
        }
        self.archive = archive
        self.entries = entries
    }

    static func normalized(_ name: String) -> String? {
        var path = name
        while path.hasPrefix("./") { path.removeFirst(2) }
        guard !path.isEmpty, !path.contains("\\"), !path.contains("\0"), !path.hasPrefix("/"),
              !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
        else { return nil }
        return path
    }

    func index() -> [String: StoryTavernLocalPackage.Resource] {
        var files: [String: StoryTavernLocalPackage.Resource] = [:]
        for (name, entry) in entries {
            files[name] = .init(path: name, size: entry.uncompressedSize, crc: entry.checksum)
        }
        return files
    }

    func manifests(in candidates: [String]) throws -> [String] {
        if candidates.count == 1 { return candidates }
        var roots: [String] = []
        var failure: StoryTavernPackageError?
        for path in candidates {
            try Task.checkCancellation()
            guard let entry = entries[path] else { continue }
            do {
                let data = try unpack(entry, path: path, capacity: StoryPluginBundleStorage.maxBundleBytes)
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let js = object["js"] as? String, !js.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                roots.append(path)
            } catch let error as StoryTavernPackageError { failure = error }
        }
        if roots.isEmpty, let failure { throw failure }
        self.failure = nil
        return roots
    }

    func lastFailure() -> StoryTavernPackageError? { failure }

    /// Detect SillyTavern desktop Node.js Server Plugins (Express router plugins) without evaluating code.
    func detectServerPlugin() -> String? {
        var packageName: String?
        var hasServerCue = entries.keys.contains { path in
            let lower = path.lowercased()
            return lower.hasPrefix("server-plugins/") || lower.contains("/server-plugins/")
        }
        let packagePaths = entries.keys.filter {
            ($0 as NSString).lastPathComponent.lowercased() == "package.json"
        }.sorted { $0.count < $1.count }
        for path in packagePaths.prefix(2) {
            guard let entry = entries[path], entry.uncompressedSize <= 128_000,
                  let data = try? unpack(entry, path: path, capacity: 128_000),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if packageName == nil, let name = obj["name"] as? String {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { packageName = trimmed }
            }
            let deps = (obj["dependencies"] as? [String: Any])?.keys.map { $0.lowercased() } ?? []
            let keywords = (obj["keywords"] as? [String])?.map { $0.lowercased() } ?? []
            let desc = (obj["description"] as? String ?? "").lowercased()
            if deps.contains("express") || deps.contains("fastify") || deps.contains("koa")
                || keywords.contains(where: { $0.contains("server-plugin") || $0.contains("server plugin") })
                || desc.contains("server plugin") {
                hasServerCue = true
            }
        }
        if !hasServerCue {
            let entryCandidates = entries.keys.filter { path in
                let lower = (path as NSString).lastPathComponent.lowercased()
                return lower == "index.js" || lower == "index.mjs" || lower == "index.cjs" || lower == "plugin.js"
            }.sorted { $0.count < $1.count }
            let markers = [
                "module.exports", "exports.init", "export async function init(", "export function init(",
                "require('express')", "require(\"express\")", "router.post(", "router.get(", "router.use("
            ]
            for path in entryCandidates.prefix(3) {
                guard let entry = entries[path], entry.uncompressedSize <= 256_000,
                      let data = try? unpack(entry, path: path, capacity: 256_000) else { continue }
                let text = String(decoding: data, as: UTF8.self)
                let hits = markers.filter { text.contains($0) }.count
                if hits >= 2 || (text.contains("init(") && text.contains("router.")) {
                    hasServerCue = true
                    break
                }
            }
        }
        self.failure = nil
        return hasServerCue ? (packageName ?? "") : nil
    }

    func read(_ path: String, in location: PackageLocation) throws -> Data {
        try Task.checkCancellation()
        let key = location.prefix + path
        guard location.owns(path) else {
            failure = .outside
            throw StoryTavernPackageError.outside
        }
        guard let entry = entries[key] else {
            failure = .missing(path)
            throw StoryTavernPackageError.missing(path)
        }
        if let data = cache[key] { return data }
        let bytes = try unpack(entry, path: path, capacity: StoryPluginBundleStorage.maxBundleBytes - size)
        size += bytes.count
        cache[key] = bytes
        return bytes
    }

    private func unpack(_ entry: ZIPFoundation.Entry, path: String, capacity: Int) throws -> Data {
        guard entry.uncompressedSize <= UInt64(capacity) else {
            failure = .tooLarge
            throw StoryTavernPackageError.tooLarge
        }
        var data = Data()
        do {
            let crc = try archive.extract(entry, skipCRC32: false) { part in
                try Task.checkCancellation()
                guard part.count <= capacity - data.count else { throw StoryTavernPackageError.tooLarge }
                data.append(part)
            }
            guard crc == entry.checksum, entry.uncompressedSize == UInt64(data.count) else {
                throw StoryTavernPackageError.damaged(path)
            }
        } catch {
            try Task.checkCancellation()
            let reason = error as? StoryTavernPackageError ?? .damaged(path)
            failure = reason
            throw reason
        }
        return data
    }
}
