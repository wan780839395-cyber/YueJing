import Foundation
import Testing
@testable import ReaderDomain

struct StoryTavernServiceTests {
    private typealias Service = StoryTavernService

    @MainActor @Test func routeApprovalIsExactAndRevocable() async throws {
        let origin = "https://fixture.invalid/st/"
        for route in [
            "GET /api/plugins/../settings", "POST /api/plugins/test/*", "GET /api/plugins/test?value=x",
            "GET /api/plugins/test/%2f", "GET /api/plugins//test", "GET /api/settings", "DELETE /api/plugins/test"
        ] {
            #expect(Service.Grant(endpoint: origin, routes: route, fetchCSRF: false) == nil)
        }
        let valid = try #require(Service.Grant(endpoint: origin, routes: "POST /api/plugins/test", fetchCSRF: true))
        var current: Service.Grant?
        var network = true
        var reviews = 0
        var sends = 0
        @MainActor func rejected(
            _ path: String, body: String? = nil, approve: Bool = false, revoke: Bool = false
        ) async -> Service.Failure? {
            do {
                _ = try await Service.perform(
                    method: "POST", path: path, body: body, permission: { current }, networkAllowed: { network },
                    approve: { _ in
                        reviews += 1
                        if revoke { current = nil }
                        return approve
                    }, send: { _, _ in
                        sends += 1
                        return Service.Reply(status: 200, contentType: "application/json", bytes: Data())
                    }
                )
                return nil
            } catch { return error as? Service.Failure }
        }
        let path = "/api/plugins/test"
        let off = await rejected(path)
        #expect(off == .disabled)
        current = valid
        network = false
        let networkOff = await rejected(path)
        #expect(networkOff == .networkDisabled)
        network = true
        for route in [path + "/admin", path + "?pass=1", "https://outside.invalid" + path] {
            let denied = await rejected(route)
            #expect(denied == .forbidden)
        }
        for payload in [#"{"metadata":{"api_key":"x"}}"#, #"[{"messages":[]}]"#, "unstructured"] {
            let unsafe = await rejected(path, body: payload)
            #expect(unsafe == .unsafeBody)
        }
        #expect(reviews == 0)
        let refusal = await rejected(path)
        #expect(refusal == .denied)
        let revoked = await rejected(path, approve: true, revoke: true)
        #expect(revoked == .revoked)
        #expect(reviews == 2 && sends == 0)
    }

    @MainActor @Test func transportUsesOnlyExplicitlyApprovedData() async throws {
        let path = "/api/plugins/test/info"
        let grant = try #require(Service.Grant(
            endpoint: "https://fixture.invalid/st/", routes: "GET " + path + "\nPOST " + path, fetchCSRF: true
        ))
        let mock = Data(#"{"result":"ok"}"#.utf8)
        var approved: Data?
        var requests = 0
        for method in ["GET", "POST"] {
            let result = try await Service.perform(
                method: method, path: path, body: method == "POST" ? #"{"mode":"example"}"# : nil,
                permission: { grant }, networkAllowed: { true }, approve: { request in
                    approved = request.body
                    return true
                }, send: { outgoing, valid in
                    requests += 1
                    let authorized = valid()
                    #expect(authorized)
                    #expect(outgoing.target.absoluteString == "https://fixture.invalid/st/api/plugins/test/info")
                    #expect(outgoing.method == method && outgoing.body == approved)
                    if method == "GET" {
                        #expect(outgoing.csrfURL == nil && outgoing.body == nil)
                    } else {
                        #expect(outgoing.csrfURL?.absoluteString == "https://fixture.invalid/st/csrf-token")
                        let data = try #require(outgoing.body)
                        #expect(try JSONDecoder().decode([String: String].self, from: data) == ["mode": "example"])
                    }
                    return Service.Reply(status: 200, contentType: "application/json", bytes: mock)
                }
            )
            #expect(result.status == 200 && result.bytes == mock)
        }
        #expect(requests == 2)
        do {
            _ = try await Service.perform(
                method: "GET", path: path, body: nil, permission: { grant }, networkAllowed: { true },
                approve: { _ in true }, send: { _, _ in
                    Service.Reply(status: 302, contentType: "text/plain", bytes: Data())
                }
            )
            Issue.record("The service followed a redirect")
        } catch let error as Service.Failure {
            #expect(error == .redirected)
            #expect(!error.summary.contains(path) && !error.summary.contains(grant.endpoint))
        }
    }

    @MainActor @Test func queryNamesAreBoundToTheMethodAndEveryValueIsReviewed() async throws {
        let origin = "https://fixture.invalid/st/"
        let path = "/api/plugins/demo/list"
        for invalid in [
            "?token", "?Api_Key", "?session_id", "?accessToken", "?password", "?cookie", "?redirect",
            "?prompt", "?messages", "?book", "?lang=zh", "?lang&lang", "?x&", "?%", "?encoded%2Dname",
            "?*", "?x\nGET " + path + "?y"
        ] {
            #expect(Service.Grant(endpoint: origin, routes: "GET " + path + invalid, fetchCSRF: false) == nil)
        }
        let routes = "GET " + path + "?offset&lang\nPOST " + path + "?mode"
        #expect(Service.Grant(endpoint: "https://user:example@fixture.invalid/", routes: routes, fetchCSRF: false) == nil)
        let grant = try #require(Service.Grant(endpoint: origin, routes: routes, fetchCSRF: true))
        var reviews: [Service.Request] = []
        var sends = 0
        @MainActor func exercise(_ method: String, _ address: String) async -> Service.Failure? {
            do {
                _ = try await Service.perform(
                    method: method, path: address, body: nil, permission: { grant }, networkAllowed: { true },
                    approve: { request in reviews.append(request); return true },
                    send: { request, _ in
                        sends += 1
                        #expect(request.target == reviews.last?.target)
                        #expect(request.body == nil && !request.allowsContext)
                        return .init(status: 200, contentType: "text/plain", bytes: Data())
                    }
                )
                return nil
            } catch { return error as? Service.Failure }
        }
        for invalid in [
            "?other=1", "?mode=ok", "?LANG=one", "?lang=one&lang=two", "?lang=one&", "?%6Cang=one",
            "?lang=%GG", "?lang=%0d%0a", "?lang=value#fragment", "?lang=x?other=y", "?lang=token%3Dx",
            "?lang=%7B%22messages%22%3A%5B%5D%7D",
            "?lang=https%3A%2F%2Fuser%3Apass%40outside.invalid", "?lang=%E2%80%AE"
        ] {
            let result = await exercise("GET", path + invalid)
            #expect(result == .forbidden)
        }
        let crossed = await exercise("POST", path + "?lang=zh")
        let outside = await exercise("GET", "//outside.invalid" + path + "?lang=zh")
        #expect(crossed == .forbidden && outside == .forbidden && reviews.isEmpty && sends == 0)
        let query = "?offset=10&lang=%E4%B8%AD+%2B%26%3D"
        let first = await exercise("GET", path + query)
        let second = await exercise("POST", path + "?mode=safe")
        let third = await exercise("GET", path)
        #expect(first == nil && second == nil && third == nil && sends == 3)
        let get = try #require(reviews.first)
        #expect(get.target.absoluteString == "https://fixture.invalid/st/api/plugins/demo/list?offset=10&lang=%E4%B8%AD%20%2B%26%3D")
        #expect(get.query == ["offset": "10", "lang": "中 +&="])
        #expect(get.csrfURL == nil && reviews.last?.query.isEmpty == true)
        let post = try #require(reviews.first(where: { $0.method == "POST" }))
        #expect(post.query == ["mode": "safe"] && post.csrfURL?.absoluteString == origin + "csrf-token")
        let persisted = String(decoding: try JSONEncoder().encode(grant), as: UTF8.self)
        #expect(!persisted.contains("offset=") && !persisted.contains("mode=safe") && !persisted.contains("%E4"))
    }

    @MainActor @Test func oldGrantsStayRestrictedAndContextRequiresOneExplicitPostAndLiveConsent() async throws {
        let origin = "https://fixture.invalid"
        let path = "/api/plugins/demo/check"
        let legacyData = Data(#"{"id":"00000000-0000-4000-8000-000000000001","endpoint":"https://fixture.invalid","routes":["POST /api/plugins/demo/check"],"fetchCSRF":false}"#.utf8)
        let legacy = try JSONDecoder().decode(Service.Grant.self, from: legacyData)
        #expect(legacy.contextRoute == nil)
        try await checkExtrasDiscovery(legacy: legacy)
        let context = "POST " + path + "?lang"
        let routes = "GET " + path + "\n" + context + "\nPOST " + path + "/other"
        for invalid in ["GET " + path, "POST " + path, context + "&other"] {
            #expect(Service.Grant(endpoint: origin, routes: routes, fetchCSRF: false, contextRoute: invalid) == nil)
        }
        let live = try #require(Service.Grant(endpoint: origin, routes: routes, fetchCSRF: false, contextRoute: context))
        let restored = try JSONDecoder().decode(Service.Grant.self, from: JSONEncoder().encode(live))
        #expect(live == restored)
        var current = legacy
        let chat = #"{"prompt":"sample","messages":[{"role":"user","content":"fixture <b>actual</b>"}]}"#
        var network = true
        var reviews = 0
        var sends = 0
        var reviewed: Data?
        @MainActor func exercise(_ address: String, _ payload: String, mode: String = "approve") async -> Service.Failure? {
            do {
                _ = try await Service.perform(
                    method: "POST", path: address, body: payload, permission: { current }, networkAllowed: { network },
                    approve: { request in
                        reviews += 1
                        reviewed = request.body
                        #expect(request.allowsContext && request.query == ["lang": "zh"])
                        if mode == "replace" { current = legacy }
                        if mode == "disable" { network = false }
                        return mode != "deny"
                    }, send: { request, _ in
                        sends += 1
                        #expect(request.body == reviewed)
                        if mode == "revoke" { current = legacy }
                        return .init(status: 200, contentType: "text/plain", bytes: Data())
                    }
                )
                return nil
            } catch { return error as? Service.Failure }
        }
        let legacyQuery = await exercise(path + "?lang=zh", chat)
        let legacyBody = await exercise(path, chat)
        let serialized = await exercise(path, #"{"data":"{\"messages\":[]}"}"#)
        #expect(legacyQuery == .forbidden && legacyBody == .unsafeBody && serialized == .unsafeBody)
        current = restored
        let other = await exercise(path + "/other", chat)
        #expect(other == .unsafeBody)
        let target = path + "?lang=zh"
        for payload in [
            #"{"messages":[{"api_key":"synthetic"}]}"#, #"{"nested":{"rawBook":"text"}}"#,
            #"{"messages":[{"password":"test"}]}"#, #"{"metadata":{"chapter_text":"text"}}"#,
            #"{"data":"{\"rawBook\":\"text\"}"}"#,
            #"{"content":"https://user:pass@outside.invalid/path"}"#, #"{"content":"Bearer example"}"#,
            #"{"headers":{"Authorization":"test"}}"#, #"{"originalText":"sample"}"#
        ] {
            let blocked = await exercise(target, payload)
            #expect(blocked == .unsafeBody)
        }
        #expect(reviews == 0 && sends == 0)
        let denied = await exercise(target, chat, mode: "deny")
        let replaced = await exercise(target, chat, mode: "replace")
        current = live
        let offline = await exercise(target, chat, mode: "disable")
        #expect(denied == .denied && replaced == .revoked && offline == .revoked && sends == 0)
        network = true
        let success = await exercise(target, chat)
        let revoked = await exercise(target, chat, mode: "revoke")
        #expect(success == nil && revoked == .revoked && reviews == 5 && sends == 2)
        let bytes = try #require(reviewed)
        let body = String(decoding: bytes, as: UTF8.self)
        #expect(body.contains("fixture <b>actual</b>") && body.contains("sample"))
    }

    @MainActor private func checkExtrasDiscovery(legacy: Service.Grant) async throws {
        let origin = "https://extras.invalid:5100"
        let classify = "POST /api/classify?lang"
        let routes = classify + "\nPOST /api/summarize"
        #expect(!legacy.isExtras && legacy.modulesURL == nil)
        #expect(Service.Grant(endpoint: origin, routes: routes, fetchCSRF: false) == nil)
        for invalid in ["GET /api/plugins/a", "GET /api/modules?name", "POST /api/modules",
                        "GET /api/classify?api_key", "GET /api/../secret", "GET /api/backends/other"] {
            #expect(Service.Grant(endpoint: origin, routes: invalid, fetchCSRF: false, isExtras: true) == nil)
        }
        for site in [origin + "/folder", origin + "?key=example", "https://name@example.invalid"] {
            #expect(Service.Grant(endpoint: site, routes: routes, fetchCSRF: false, isExtras: true) == nil)
        }
        let extras = try #require(Service.Grant(endpoint: origin, routes: routes, fetchCSRF: false,
                                               contextRoute: classify, isExtras: true))
        let other = try #require(Service.Grant(endpoint: "https://replacement.invalid", routes: "", fetchCSRF: false, isExtras: true))
        #expect(other.routes == ["GET /api/modules"])
        #expect(extras.modulesURL?.absoluteString == origin + "/api/modules")
        let stored = try JSONEncoder().encode(extras)
        #expect(try JSONDecoder().decode(Service.Grant.self, from: stored) == extras)
        let body = #"{"modules":["classify","silero-tts","classify"],"unrelated":"discard"}"#
        var reviews = 0
        var sends = 0
        @MainActor func probe(_ value: String, grant requested: Service.Grant? = nil, mode: String = "allow",
                              status: Int = 200) async throws -> Service.Extras {
            let grant = requested ?? extras
            var live = grant
            return try await Service.discoverExtras(
                grant: grant, permission: { live }, networkAllowed: { mode != "offline" },
                approve: { request in
                    reviews += 1
                    #expect(request.target == grant.modulesURL && request.method == "GET")
                    #expect(request.body == nil && request.query.isEmpty && request.csrfURL == nil)
                    if mode == "replaced" { live = other }
                    return mode != "deny"
                }, send: { _, valid in
                    sends += 1
                    let authorized = valid()
                    #expect(authorized)
                    if mode == "late" { live = other }
                    return .init(status: status, contentType: "application/json", bytes: Data(value.utf8))
                }
            )
        }
        let modes: [(String, Service.Failure)] = [("legacy", .disabled), ("offline", .networkDisabled),
                                                 ("deny", .denied), ("replaced", .revoked), ("late", .revoked)]
        for (mode, failure) in modes {
            do {
                _ = try await probe(body, grant: mode == "legacy" ? legacy : extras, mode: mode)
                Issue.record("Extras accepted a rejected, stale or unapproved discovery")
            } catch let error as Service.Failure { #expect(error == failure) }
        }
        #expect(sends == 1 && reviews == 3)
        for (raw, status) in [(body, 403), ("{}", 200), (#"{"modules":[1]}"#, 200),
                              (#"{"modules":["good","https://outside.invalid"]}"#, 200)] {
            do {
                _ = try await probe(raw, status: status)
                Issue.record("Extras accepted a malformed list")
            } catch let error as Service.Failure { #expect(error == .invalidModules) }
        }
        let active = try await probe(body)
        let renewed = try await probe(body)
        let empty = try await probe(#"{"modules":[]}"#, grant: other)
        #expect(active.id != renewed.id && active.grant == extras && empty.modules.isEmpty)
        #expect(active.modules == ["classify", "silero-tts"])
        #expect(!String(decoding: stored, as: UTF8.self).contains("silero-tts"))
        var posted = 0
        @MainActor func post(_ path: String, _ payload: String) async -> Service.Failure? {
            do {
                _ = try await Service.perform(method: "POST", path: path, body: payload, permission: { active.grant },
                    networkAllowed: { true }, approve: { request in
                        #expect(request.target.absoluteString == origin + path && request.csrfURL == nil)
                        #expect(request.query == ["lang":"zh"] && request.body != nil && request.allowsContext)
                        return true
                    }, send: { _, _ in
                        posted += 1
                        return .init(status: 200, contentType: "application/json", bytes: Data())
                    })
                return nil
            } catch { return error as? Service.Failure }
        }
        let route = "/api/classify?lang=zh"
        let text = #"{"text":"sample"}"#
        let permitted = await post(route, text)
        let forbidden = await post("/api/classify?other=x", text)
        let wrong = await post("/api/summarize", text)
        let protected = await post(route, #"{"apiKey":"example"}"#)
        #expect(permitted == nil && forbidden == .forbidden && wrong == .unsafeBody && protected == .unsafeBody)
        #expect(posted == 1)
    }
}
