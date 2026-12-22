import Foundation

/// An explicit route list for a user's server. No origin, headers, credentials or
/// chat data are inferred from the active model or from a script's Request object.
public enum StoryTavernService {
    public struct Grant: Codable, Sendable, Equatable, Identifiable {
        public let id: UUID
        public let endpoint: String
        public let routes: [String]
        public let fetchCSRF: Bool
        /// Exact POST declaration, including its permitted query names. Older
        /// grants have no such field and remain ineligible for chat payloads.
        public let contextRoute: String?
        /// Optional for legacy grants. A plugin-service grant cannot be
        /// upgraded to an Extras grant by a new route or a page request.
        private let extras: Bool?
        public var isExtras: Bool { extras == true }
        public var modulesURL: URL? {
            guard isExtras, let url = StoryTavernServerAddress(endpoint)?.url else { return nil }
            return url.appendingPathComponent("api", isDirectory: false).appendingPathComponent("modules", isDirectory: false)
        }

        public init?(endpoint: String, routes: String, fetchCSRF: Bool, contextRoute: String? = nil, isExtras: Bool = false) {
            guard let address = StoryTavernServerAddress(endpoint), address.url.port.map({ (1...65535).contains($0) }) ?? true,
                  !address.url.path.split(separator: "/").contains("..") else { return nil }
            if isExtras {
                guard !fetchCSRF, let parsed = URLComponents(url: address.url, resolvingAgainstBaseURL: false),
                      ["", "/"].contains(parsed.percentEncodedPath) else { return nil }
            }
            var accepted: [String] = []
            var declarations: [String: String] = [:]
            let declared = isExtras ? "GET /api/modules\n" + routes : routes
            for line in declared.split(whereSeparator: \.isNewline) {
                let fields = line.split(whereSeparator: \.isWhitespace)
                if fields.isEmpty { continue }
                guard fields.count == 2 else { return nil }
                let verb = fields[0].uppercased()
                let route = verb + " " + String(fields[1])
                guard let declaration = Route(route, extras: isExtras) else { return nil }
                if let existing = declarations[declaration.key] {
                    guard existing == route else { return nil }
                    continue
                }
                declarations[declaration.key] = route
                accepted.append(route)
            }
            guard !accepted.isEmpty else { return nil }
            if let contextRoute {
                guard contextRoute.hasPrefix("POST "), accepted.contains(contextRoute) else { return nil }
            }
            self.id = UUID()
            self.endpoint = address.url.absoluteString
            self.routes = accepted
            self.fetchCSRF = fetchCSRF
            self.contextRoute = contextRoute
            self.extras = isExtras ? true : nil
        }
    }

    /// A successful discovery is an in-memory capability for this probe only.
    /// It cannot be restored from defaults, a plugin manifest, or script state.
    public struct Extras: Sendable, Equatable, Identifiable {
        public let id: UUID
        public let grant: Grant
        public let modules: [String]
        fileprivate init(grant: Grant, modules: [String]) {
            id = UUID()
            self.grant = grant
            self.modules = modules
        }
    }

    public struct Request: Sendable {
        public let method: String
        public let target: URL
        public let query: [String: String]
        public let allowsContext: Bool
        public let csrfURL: URL?
        public let body: Data?
    }

    public struct Reply: Sendable {
        public let status: Int
        public let contentType: String
        public let bytes: Data

        public init(status: Int, contentType: String, bytes: Data) {
            self.status = status
            self.contentType = contentType
            self.bytes = bytes
        }
    }

    public enum Failure: String, Error, Sendable, Equatable {
        case disabled, networkDisabled, forbidden, unsafeBody, denied, revoked, csrf, redirected, cancelled, failed, invalidModules

        public var summary: String {
            switch self {
            case .disabled: "未启用自用酒馆服务，本次未连接"
            case .networkDisabled: "外部联网已关闭，本次未连接"
            case .forbidden: "请求方法、路径或查询参数未获授权，本次未连接"
            case .unsafeBody: "请求含受保护字段或格式不受支持，本次未连接"
            case .denied: "用户拒绝本次连接"
            case .revoked: "连接授权已变更，已中止"
            case .csrf: "未取得同站点防伪令牌，未提交插件请求"
            case .redirected: "服务器要求重定向，已阻止跳转"
            case .cancelled: "连接已取消"
            case .failed: "请求失败，未记录地址、请求或响应内容"
            case .invalidModules: "Extras 未返回有效模块列表，请核对服务类型及访问权限。"
            }
        }
    }

    private static func validSegment(_ segment: Substring) -> Bool {
        !segment.isEmpty && segment != "." && segment != ".." && segment.utf8.allSatisfy { byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
                || byte == 45 || byte == 46 || byte == 95
        }
    }

    private static func validPath(_ input: String, extras: Bool) -> Bool {
        let segments = input.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        if extras {
            guard input.hasPrefix("/api/"), segments.count >= 2,
                  !["plugins", "backends", "secrets"].contains(segments[1].lowercased()) else { return false }
        } else {
            guard input.hasPrefix("/api/plugins/"), segments.count >= 3 else { return false }
        }
        return segments.allSatisfy(validSegment)
    }

    /// Query declarations carry names, never values. No prefix matching, case
    /// folding, encoded names, empty segments, wildcards or duplicate keys.
    private struct Route {
        let key: String
        let queryNames: Set<String>

        init?(_ text: String, extras: Bool) {
            let fields = text.split(separator: " ", maxSplits: 1)
            guard fields.count == 2, fields[0] == "GET" || fields[0] == "POST" else { return nil }
            let components = fields[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            guard let path = components.first, StoryTavernService.validPath(String(path), extras: extras),
                  path != "/api/modules" || text == "GET /api/modules" else { return nil }
            key = String(fields[0]) + " " + String(path)
            var names: Set<String> = []
            if components.count == 2 {
                for name in components[1].split(separator: "&", omittingEmptySubsequences: false) {
                    guard StoryTavernService.validSegment(name), !StoryTavernService.isProtectedKey(String(name), context: false),
                          names.insert(String(name)).inserted else { return nil }
                }
            }
            queryNames = names
        }
    }

    private static func isProtectedKey(_ key: String, context: Bool) -> Bool {
        let name = key.precomposedStringWithCompatibilityMapping.lowercased().filter(\.isLetter)
        if ["api", "key", "auth", "csrf", "headers", "userpass", "pwd", "bearer", "sessionid", "sessionkey",
            "url", "uri", "endpoint", "host", "proxy", "redirect", "redirecturl", "callbackurl"].contains(name) { return true }
        if ["apikey", "accesskey", "privatekey", "modelkey", "authorization", "credential", "cookie",
            "password", "passphrase", "secret", "novel", "chapter", "book", "originaltext", "originalcontent",
            "sourcetext", "rawtext", "fulltext", "manuscript", "原书", "原著", "密钥", "密码"].contains(where: { name.contains($0) }) { return true }
        if name.contains("token") && !["maxtokens", "tokencount", "maxoutputtokens", "maxcompletiontokens"].contains(name) {
            return true
        }
        return !context && ["messages", "message", "chat", "history", "prompt", "conversation", "context",
                             "input", "text", "content", "instruction", "聊天", "提示词"].contains(where: { name.contains($0) })
    }

    private static func hasUnreviewableValue(_ value: String) -> Bool {
        // Encoded userinfo, credential assignments and bidi control overrides
        // are inappropriate even in a consented chat payload.
        let pattern = #"(?i)//[^\s/?#]*@|\bbearer\s+[a-z0-9._~+/\-]+=*|\bbasic\s+[a-z0-9+/\-]+={1,2}|\b(?:api[_-]?key|auth(?:orization)?|cookie|password|secret|(?:access[_-]?|refresh[_-]?)?token)["']?\s*[:=]|[\u202A-\u202E\u2066-\u2069]"#
        if value.range(of: pattern, options: .regularExpression) != nil { return true }
        return value.contains("%") && value.removingPercentEncoding?.range(of: pattern, options: .regularExpression) != nil
    }

    private static func hasProtectedFields(_ value: Any, context: Bool) -> Bool {
        if let text = value as? String {
            if hasUnreviewableValue(text) { return true }
            // Some extensions serialize a second JSON object into a "data"
            // field. Its field names must obey the same route permissions.
            if let first = text.first(where: { !$0.isWhitespace }), first == "{" || first == "[",
               let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) {
                return hasProtectedFields(object, context: context)
            }
            return false
        }
        if let array = value as? [Any] { return array.contains { hasProtectedFields($0, context: context) } }
        guard let fields = value as? [String: Any] else { return false }
        return fields.contains { key, field in
            isProtectedKey(key, context: context) || hasUnreviewableValue(key) || hasProtectedFields(field, context: context)
        }
    }

    private static func makeRequest(grant: Grant, method: String, path: String, body: String?) throws -> Request {
        let verb = method.uppercased()
        let parts = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard verb == "GET" || verb == "POST", let bare = parts.first, validPath(String(bare), extras: grant.isExtras),
              let declaration = grant.routes.first(where: { Route($0, extras: grant.isExtras)?.key == verb + " " + String(bare) }),
              let route = Route(declaration, extras: grant.isExtras),
              let root = StoryTavernServerAddress(grant.endpoint)?.url else { throw Failure.forbidden }
        if grant.isExtras {
            guard Grant(endpoint: grant.endpoint, routes: grant.routes.joined(separator: "\n"), fetchCSRF: grant.fetchCSRF,
                        contextRoute: grant.contextRoute, isExtras: true)?.routes == grant.routes else { throw Failure.forbidden }
        }
        var target = bare.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1), isDirectory: false) }
        var query: [String: String] = [:]
        if parts.count == 2 {
            let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            var encoded: [String] = []
            guard !parts[1].contains("#"), !parts[1].contains("?") else { throw Failure.forbidden }
            for entry in parts[1].split(separator: "&", omittingEmptySubsequences: false) {
                let pair = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard let first = pair.first else { throw Failure.forbidden }
                let name = String(first)
                let raw = pair.count == 2 ? String(pair[1]) : ""
                guard route.queryNames.contains(name), query[name] == nil,
                      let value = raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
                      value.rangeOfCharacter(from: .controlCharacters) == nil, !hasProtectedFields(value, context: false),
                      let escaped = value.addingPercentEncoding(withAllowedCharacters: safe) else { throw Failure.forbidden }
                query[name] = value
                encoded.append(name + "=" + escaped)
            }
            guard !encoded.isEmpty, var components = URLComponents(url: target, resolvingAgainstBaseURL: false) else {
                throw Failure.forbidden
            }
            components.percentEncodedQuery = encoded.joined(separator: "&")
            guard let address = components.url else { throw Failure.forbidden }
            target = address
        }
        let context = verb == "POST" && grant.contextRoute == declaration
        var payload: Data?
        if let body, !body.isEmpty {
            guard verb == "POST", let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)),
                  !hasProtectedFields(object, context: context),
                  let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
                throw Failure.unsafeBody
            }
            // The user's review and the subsequent request have exactly the same bytes.
            payload = data
        }
        let csrf = verb == "POST" && grant.fetchCSRF ? root.appendingPathComponent("csrf-token", isDirectory: false) : nil
        return Request(method: verb, target: target, query: query, allowsContext: context, csrfURL: csrf, body: payload)
    }

    /// The caller owns the live permission switch. Check it again after every
    /// suspension that can precede a request, and before exposing a response.
    @MainActor public static func perform(
        method: String, path: String, body: String?,
        permission: @escaping @MainActor () -> Grant?, networkAllowed: @escaping @MainActor () -> Bool,
        approve: @MainActor (Request) async -> Bool,
        send: @MainActor (Request, @MainActor () -> Bool) async throws -> Reply
    ) async throws -> Reply {
        guard let grant = permission() else { throw Failure.disabled }
        guard networkAllowed() else { throw Failure.networkDisabled }
        let request = try makeRequest(grant: grant, method: method, path: path, body: body)
        guard !Task.isCancelled else { throw Failure.cancelled }
        guard await approve(request) else { throw Task.isCancelled ? Failure.cancelled : Failure.denied }
        let isCurrent: @MainActor @Sendable () -> Bool = {
            !Task.isCancelled && permission() == grant && networkAllowed()
        }
        guard isCurrent() else { throw Failure.revoked }
        do {
            let result = try await send(request, isCurrent)
            guard isCurrent() else { throw Failure.revoked }
            guard (200...599).contains(result.status) else { throw Failure.failed }
            guard !(300...399).contains(result.status) else { throw Failure.redirected }
            return result
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Task.isCancelled ? Failure.cancelled : Failure.failed
        }
    }

    @MainActor public static func discoverExtras(
        grant: Grant, permission: @escaping @MainActor () -> Grant?, networkAllowed: @escaping @MainActor () -> Bool,
        approve: @MainActor (Request) async -> Bool,
        send: @MainActor (Request, @MainActor () -> Bool) async throws -> Reply
    ) async throws -> Extras {
        guard grant.isExtras, permission() == grant else { throw Failure.disabled }
        let response = try await perform(method: "GET", path: "/api/modules", body: nil,
            permission: { permission() == grant ? grant : nil }, networkAllowed: networkAllowed,
            approve: approve, send: send)
        guard !Task.isCancelled, permission() == grant, networkAllowed() else { throw Failure.revoked }
        guard (200...299).contains(response.status),
              let object = try? JSONSerialization.jsonObject(with: response.bytes) as? [String: Any],
              let modules = object["modules"] as? [String],
              modules.allSatisfy({ validSegment(Substring($0)) }) else { throw Failure.invalidModules }
        var seen = Set<String>()
        return Extras(grant: grant, modules: modules.filter { seen.insert($0).inserted })
    }
}
