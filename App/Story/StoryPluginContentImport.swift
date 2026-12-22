import Foundation
import ReaderDomain

/// Direct file imports keep the downloaded bytes on the native side.
/// The first approval covers the exact GET. A second one covers the parsed
/// content, its destination and the branch that requested it.
struct StoryPluginContentImport: Sendable {
    struct Notice: Sendable {
        let title: String
        let message: String
        let action: String
    }

    /// The extension cannot request a global scope, choose a character key,
    /// overwrite a document, or supply a path to read. Keep the review and
    /// the store operation bound to the same text and native cast snapshot.
    struct Document: Sendable {
        private let session: StorySession
        private let title: String
        private let text: String

        init(_ request: [String: Any], session: StorySession) throws {
            guard Set(request.keys).isSubset(of: ["type", "session", "name", "text", "pageID", "callId"]),
                  request["type"] as? String == "saveDataBankText",
                  request["session"] as? String == session.id.uuidString,
                  let name = request["name"] as? String, !name.isEmpty,
                  name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\").union(.controlCharacters)) == nil,
                  let text = request["text"] as? String, !text.utf8.contains(0), text.contains(where: { !$0.isWhitespace })
            else { throw StoryDataBankError.invalidText }
            let title = (name as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw StoryDataBankError.invalidText }
            self.session = session
            self.title = title
            self.text = text
        }

        var notice: Notice {
            Notice(title: "加入本局资料库？", message: """
            确认后新增一份资料，原有资料保留。仅用于本局，按内容检索。相关段落可能随未来的生成请求发送给你配置的模型。

            标题 \(title)

            \(text)
            """, action: "仅添加到本局")
        }

        func save(in store: LibraryStore) async throws -> StoryDataBankItem {
            try Task.checkCancellation()
            return try await store.saveStoryDocument(text, title: title, mode: .related, scope: .chat, for: session)
        }
    }

    enum Failure: Error {
        case invalid, offline, download, unsupported, identity

        var message: String {
            switch self {
            case .invalid: "需要无需登录的 HTTPS 文件直链。阅境没有外部 UUID 查询服务。"
            case .offline: "插件外部联网已关闭。可在「故事配置」中选择本地角色卡或世界书文件。"
            case .download: "下载失败。请核对文件直链，阅境不会跟随重定向或登录外部服务。"
            case .unsupported: "无法识别文件。请选择角色卡 PNG、APNG、CHARX、JSON 或独立世界书 JSON。"
            case .identity: "世界书含身份限定条目。请在本局的世界书导入页面选择本地文件并重新指定归属。"
            }
        }
    }

    struct Preview: Sendable {
        fileprivate enum Payload: Sendable {
            case character(Data, String)
            case lorebook([StoryWorldBookEntry])
        }

        let notice: Notice
        fileprivate let sessionID: UUID
        fileprivate let payload: Payload

        func save(in store: LibraryStore, archive: StoryCharacterCardArchive = .shared) async throws -> String {
            try Task.checkCancellation()
            switch payload {
            case let .character(bytes, format):
                _ = try await archive.importCard(bytes, fileExtension: format)
                return "character"
            case let .lorebook(entries):
                let count = try await store.importScopedStoryWorldBook(entries, owner: .session, sessionID: sessionID)
                guard count == entries.count else { throw Failure.unsupported }
                return "lorebook"
            }
        }
    }

    let target: URL
    let sessionID: UUID
    private let filename: String

    init(_ request: [String: Any], sessionID: UUID) throws {
        guard Set(request.keys).isSubset(of: ["type", "session", "url", "preserveFileName", "pageID", "callId"]),
              request["type"] as? String == "importFromExternalUrl", request["session"] as? String == sessionID.uuidString,
              let raw = request["url"] as? String, raw.lowercased().hasPrefix("https://"),
              !raw.contains("\\"), raw.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = URL(string: raw), url.scheme?.lowercased() == "https", !(url.host ?? "").isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil, !url.lastPathComponent.isEmpty,
              !url.hasDirectoryPath else { throw Failure.invalid }
        let suggested = request["preserveFileName"] ?? url.lastPathComponent
        guard let name = suggested as? String, name != ".", name != "..",
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil
        else { throw Failure.invalid }
        self.sessionID = sessionID
        target = url
        filename = name
    }

    var downloadNotice: Notice {
        Notice(title: "下载角色卡或世界书？", message: """
        阅境将向下列地址发送一次 HTTPS 请求，下载时不会自动附带账号凭据、Cookie 或聊天正文。插件可能把这些信息写入网址，路径和查询参数都会发送给对方。请先核对完整链接，发现敏感内容请取消。

        \(target.absoluteString)

        文件名 \(filename)
        下载后会先显示导入预览。取消预览时不保存文件。
        """, action: "仅下载并预览")
    }

    /// Share the service transport's redirect and authentication policy.
    /// Never use cookies from another operation, including another import.
    @MainActor
    func load(allowed: @MainActor () -> Bool) async throws -> Preview {
        try Task.checkCancellation()
        guard allowed() else { throw Failure.offline }
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        let session = URLSession(configuration: config, delegate: StoryServiceRequestPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let file: URL
        let response: URLResponse
        do { (file, response) = try await session.download(from: target) }
        catch {
            try Task.checkCancellation()
            throw Failure.download
        }
        defer { try? FileManager.default.removeItem(at: file) }
        try Task.checkCancellation()
        guard allowed() else { throw Failure.offline }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == target else {
            throw Failure.download
        }
        return try await inspect(file)
    }

    private func inspect(_ file: URL) async throws -> Preview {
        try Task.checkCancellation()
        return try preview(Data(contentsOf: file, options: .mappedIfSafe))
    }

    func preview(_ data: Data) throws -> Preview {
        try Task.checkCancellation()
        let source = "\(target.absoluteString)\n文件名 \(filename)"
        let binary = data.starts(with: [137, 80, 78, 71]) || data.starts(with: [80, 75, 3, 4])
        if !binary {
            let bytes = data.starts(with: [239, 187, 191]) ? Data(data.dropFirst(3)) : data
            guard let root = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else {
                throw Failure.unsupported
            }
            if root["entries"] != nil {
                guard var entries = try? StoryTavernCardParser.parseStandaloneWorldBook(data: bytes),
                      !entries.isEmpty else { throw Failure.unsupported }
                guard !entries.contains(where: { $0.triggers.wasIdentityBound == true }) else { throw Failure.identity }
                let fallback = (filename as NSString).deletingPathExtension
                var lines = [source, "共 \(entries.count) 条。确认后追加到当前分支，本局所有成员可使用这些设定。原有条目保留，同名组会合并显示。"]
                for index in entries.indices {
                    try Task.checkCancellation()
                    let entry = entries[index]
                    let group = entry.groupName ?? (entry.hasPortableGroup ? nil : fallback)
                    entries[index].groupName = StoryWorldBookGroupSettings.normalizedGroupName(group)
                    lines.append("\(entries[index].groupName ?? "未分组") · \(entry.enabled ? "启用" : "停用") · \(entry.name ?? "")\n\(entry.content)")
                }
                let notice = Notice(title: "导入本局世界书？", message: lines.joined(separator: "\n\n"), action: "仅追加到本局")
                return Preview(notice: notice, sessionID: sessionID, payload: .lorebook(entries))
            }
            // Other ST documents (including scripts and presets) can also
            // contain "name". Require a character shape before parsing one.
            let fields = root["data"] as? [String: Any] ?? root
            guard ["description", "personality", "first_mes", "char_persona", "char_greeting"].contains(where: {
                fields[$0] is String
            }) else { throw Failure.unsupported }
        }
        guard let card = try? StoryTavernCardParser.parse(data: data), !card.name.isEmpty else {
            throw Failure.unsupported
        }
        let message = """
        \(source)

        角色 \(card.name)
        作者 \(card.creator ?? "未署名")
        世界书 \(card.worldBookEntries.count) 条，正则 \(card.regexRules.count) 条，脚本 \(card.helperScripts.count) 个。
        仅保存原文件到本机角色卡库。当前角色保持不变，本次导入不会执行卡内脚本。

        \(card.description)

        \(card.firstMessage)
        """
        let notice = Notice(title: "保存到本机角色卡库？", message: message, action: "保存角色卡")
        return Preview(notice: notice, sessionID: sessionID,
                       payload: .character(data, (filename as NSString).pathExtension))
    }
}
