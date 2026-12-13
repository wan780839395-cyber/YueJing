import Foundation
import ReaderDomain
import WebKit

/// Share only the immutable WebKit scripts. A new document gets its own
/// factories, globals and storage. No package fetch or user library is needed.
@MainActor
enum StoryTavernBuiltins {
    nonisolated static let resources = [
        "YueJingTavernCore", "YueJingTavernLib", "YueJingTavernHL", "YueJingTavernUI"
    ]
    nonisolated static let tokenizerResource = "YueJingTavernTokens"
    static let startupIssue = "__yjBuiltins"
    static let unavailable = "内置网页组件未能完整读取，部分扩展功能暂不可用。重新打开时会重试。"
    private static let common = Group(names: resources)
    private static let tokens = Group(names: [tokenizerResource])
    private static var frameRead: Task<[String: Data]?, Never>?

    /// Only documents with a projected resource URL need these bytes. A child
    /// must have its own jQuery bound to its document and its own Vue instance.
    static func frameResource(_ name: String) async -> Data? {
        guard StoryTavernFrameLibrary.names.contains(name) else { return nil }
        if let frameRead { return await frameRead.value?[name] }
        let task = Task { await readFrameSources() }
        frameRead = task
        guard let assets = await task.value else {
            frameRead = nil
            return nil
        }
        return assets[name]
    }

    nonisolated private static func readFrameSources() async -> [String: Data]? {
        guard let url = Bundle.main.url(forResource: "YueJingTavernFrames", withExtension: "json"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let files = try? JSONDecoder().decode([String: String].self, from: data),
              Set(files.keys) == StoryTavernFrameLibrary.names, files.values.allSatisfy({ !$0.isEmpty })
        else { return nil }
        return files.mapValues { Data($0.utf8) }
    }

    /// Concurrent openings share one read. A missing file must not leave a
    /// partial set of factories or a permanently failed initialization task.
    @MainActor
    final class Group {
        let names: [String]
        private(set) var scripts: [WKUserScript] = []
        private var reading: Task<Void, Never>?

        init(names: [String]) { self.names = names }

        func prepare(bundle: Bundle = .main) async {
            if !scripts.isEmpty { return }
            if let reading { await reading.value; return }
            let job = Task { @MainActor in
                guard let sources = await StoryTavernBuiltins.readSources(self.names, bundle: bundle) else { return }
                self.scripts = sources.map {
                    WKUserScript(source: $0, injectionTime: .atDocumentStart, forMainFrameOnly: true)
                }
            }
            reading = job
            await job.value
            reading = nil
        }
    }

    // WebKit may hand back a copied WKUserScript. Only compare this short
    // native header, never two complete library bodies, when identity differs.
    nonisolated private static func header(_ name: String) -> String {
        "// YueJing built-in \(name)\n"
    }

    /// File IO and UTF-8 decoding never run on the presentation actor.
    nonisolated private static func readSources(_ names: [String], bundle: Bundle) async -> [String]? {
        var result: [String] = []
        for name in names {
            guard let url = bundle.url(forResource: name, withExtension: "js"),
                  let source = try? String(contentsOf: url, encoding: .utf8), !source.isEmpty else { return nil }
            result.append(header(name) + source)
        }
        return result
    }

    static func prepare(inline: Bool = false) async {
        await common.prepare()
        if !inline { await tokens.prepare() }
    }

    /// Only a new panel presentation retries a degraded warm document.
    /// Keep that document alive until a complete replacement can be built.
    static func shouldReloadOnOpen(startupErrors: [String: String]) async -> Bool {
        guard startupErrors[startupIssue] != nil else { return false }
        await prepare()
        return !common.scripts.isEmpty && !tokens.scripts.isEmpty
    }

    /// A controller can host multiple successive documents. The inline pool
    /// may clear all scripts, while a persistent panel keeps the previous set.
    @discardableResult
    static func install(into controller: WKUserContentController, inline: Bool = false) -> Bool {
        guard !common.scripts.isEmpty else { return false }
        let existing = controller.userScripts
        var required = Array(zip(common.names, common.scripts))
        if !inline { required.append(contentsOf: zip(tokens.names, tokens.scripts)) }
        var missing = required.filter { item in !existing.contains(where: { $0 === item.1 }) }
        for script in existing where !missing.isEmpty && script.isForMainFrameOnly && script.injectionTime == .atDocumentStart {
            if required.contains(where: { $0.1 === script }) { continue }
            let bytes = script.source.utf8
            missing.removeAll { bytes.starts(with: header($0.0).utf8) }
        }
        for (_, script) in missing { controller.addUserScript(script) }
        return inline || !tokens.scripts.isEmpty
    }
}
