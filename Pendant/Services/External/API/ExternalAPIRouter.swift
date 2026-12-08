import Foundation

/// The routes of the local interface (`/v1/...`). Knows nothing about sockets: a request goes in, a response comes out, so the
/// whole interface is testable. Who may call is decided by the injected `authenticate` (the token → app id lookup).
@MainActor
final class ExternalAPIRouter {
    static let version = "1"

    private let store: ExternalContentStore
    private let authenticate: (String) -> String?
    private let originAllowed: (String) -> Bool
    private let pair: (String, [String]) async -> PairingOutcome
    private let openPage: (String, String) -> Bool
    private var limiter: RateLimiter

    /// The answer of the pairing dialog.
    enum PairingOutcome {
        case approved(app: ExternalApp, token: String)
        case denied
        /// Another request is waiting for the user's answer.
        case busy
    }

    /// `authenticate`: bearer token → id of an app that is let in (nil: unknown token).
    /// `originAllowed`: whether a web page from this origin may call (nothing is allowed until the user lists sites).
    init(store: ExternalContentStore = .shared, limiter: RateLimiter = RateLimiter(),
         authenticate: @escaping (String) -> String?, originAllowed: @escaping (String) -> Bool = { _ in false },
         pair: @escaping (String, [String]) async -> PairingOutcome = { _, _ in .denied },
         openPage: @escaping (String, String) -> Bool = { _, _ in false }) {
        self.pair = pair
        self.openPage = openPage
        self.store = store
        self.limiter = limiter
        self.authenticate = authenticate
        self.originAllowed = originAllowed
    }

    /// Everything except pairing (which waits for the user) answers at once.
    func handle(_ request: APIRequest, now: Date = Date()) -> APIResponse {
        withCORS(route(request, now: now), for: request)
    }

    /// The entry of the server: `POST /v1/apps` shows the pairing dialog and answers when the user has decided.
    func handleAsync(_ request: APIRequest) async -> APIResponse {
        let path = request.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard request.method == "POST", path == "v\(Self.version)/apps" else { return handle(request) }
        return await pairing(request)
    }

    private func route(_ request: APIRequest, now: Date) -> APIResponse {
        if let refusal = refusal(for: request) { return refusal }
        if request.method == "OPTIONS" { return APIResponse(status: 204, body: Data()) }
        return authorizedRoute(request, now: now)
    }

    private func authorizedRoute(_ request: APIRequest, now: Date) -> APIResponse {
        let parts = request.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.first == "v\(Self.version)" else { return .error(404, "not_found", "Unknown path.") }
        let route = Array(parts.dropFirst())

        if route.isEmpty { return hello(request) }
        let appID: String
        switch caller(for: request, now: now) {
        case let .success(id): appID = id
        case let .failure(response): return response
        }
        switch (route.first, route.count) {
        case ("slots", 2): return slot(route[1], request, appID: appID, now: now)
        case ("assets", 2): return asset(route[1], request, appID: appID)
        case ("pages", _), ("events", 1): return pageRoute(route, request, appID: appID)
        case ("previews", 2...3): return previewRoute(Array(route.dropFirst()), request, appID: appID)
        case ("apps", 2...3) where route[1] == "self": return selfRoute(Array(route.dropFirst(2)), request, appID: appID)
        default: return .error(404, "not_found", "Unknown path.")
        }
    }

    private func hello(_ request: APIRequest) -> APIResponse {
        guard request.method == "GET" else { return .error(405, "method_not_allowed", "Use GET.") }
        return .json(["name": "Pendant", "version": Self.version, "slots": ExternalSlot.allCases.map(\.rawValue)])
    }

    /// The app behind the token, or the answer that turns the request away (no / wrong token, too many updates).
    private func caller(for request: APIRequest, now: Date) -> Swift.Result<String, APIResponse> {
        guard let token = Self.bearerToken(request.header("authorization")) else {
            return .failure(.error(401, "unauthorized", "Send Authorization: Bearer <token>."))
        }
        guard let appID = authenticate(token), store.app(appID) != nil else {
            return .failure(.error(401, "unauthorized", "The token is not valid."))
        }
        if request.method != "GET", let wait = limiter.take(appID, now: now) {
            var response = APIResponse.error(429, "rate_limited", "Too many requests.")
            response.extraHeaders["Retry-After"] = String(max(Int(wait.rounded(.up)), 1))
            return .failure(response)
        }
        return .success(appID)
    }

    /// A page in a browser always sends its origin; scripts and tools do not. Pages are refused unless the user listed the site.
    private func refusal(for request: APIRequest) -> APIResponse? {
        if let origin = request.header("origin"), !originAllowed(origin) {
            return .error(403, "origin_not_allowed", "Web pages may not use this interface unless the site is allowed in Pendant.")
        }
        if !Self.hostAllowed(request.header("host")) { return .error(403, "host_not_allowed", "Use 127.0.0.1 or localhost.") }
        return nil
    }

    // MARK: Pairing

    private static let maxNameLength = 32

    private func pairing(_ request: APIRequest) async -> APIResponse {
        // A web page never pairs: a person at the Mac decides, and a page must not be able to pop the dialog up.
        if request.header("origin") != nil { return .error(403, "origin_not_allowed", "Web pages cannot pair.") }
        if !Self.hostAllowed(request.header("host")) { return .error(403, "host_not_allowed", "Use 127.0.0.1 or localhost.") }
        guard let body = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
              let rawName = body["name"] as? String else {
            return .error(400, "invalid_json", "The body must be a JSON object with a name.")
        }
        let name = Self.cleanName(rawName)
        guard !name.isEmpty else { return .error(400, "invalid_name", "Give the app a name.") }
        let scopes = (body["scopes"] as? [String]) ?? ExternalApp.defaultScopes
        guard !scopes.isEmpty, Set(scopes).isSubset(of: ExternalApp.allScopes) else {
            return .error(400, "invalid_scopes", "Scopes are \(ExternalApp.allScopes.joined(separator: ", ")).")
        }
        switch await pair(name, Array(Set(scopes)).sorted()) {
        case let .approved(app, token):
            return .json(["id": app.id, "name": app.name, "token": token, "scopes": app.scopes ?? []])
        case .denied:
            return .error(403, "pairing_denied", "The user did not allow this app.")
        case .busy:
            return .error(409, "pairing_busy", "Another pairing request is waiting for an answer.")
        }
    }

    /// Single line, no control characters, at most 32 characters.
    static func cleanName(_ raw: String) -> String {
        let scalars = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != "\u{2028}" && $0 != "\u{2029}" }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces).prefix(maxNameLength).description
    }

    // MARK: CORS

    /// A page the user allowed may read the answer (also an error): the exact origin is echoed, never `*`.
    private func withCORS(_ response: APIResponse, for request: APIRequest) -> APIResponse {
        guard let origin = request.header("origin"), originAllowed(origin) else { return response }
        var response = response
        response.extraHeaders["Access-Control-Allow-Origin"] = origin
        response.extraHeaders["Vary"] = "Origin"
        response.extraHeaders["Access-Control-Expose-Headers"] = "Retry-After"
        if request.method == "OPTIONS" {
            response.extraHeaders["Access-Control-Allow-Methods"] = "GET, PUT, POST, DELETE, OPTIONS"
            response.extraHeaders["Access-Control-Allow-Headers"] = "Authorization, Content-Type"
            response.extraHeaders["Access-Control-Max-Age"] = "600"
            // Chrome asks before a public page may reach a local address (Private Network Access).
            if request.header("access-control-request-private-network") == "true" {
                response.extraHeaders["Access-Control-Allow-Private-Network"] = "true"
            }
        }
        return response
    }

    // MARK: Slots

    private func slot(_ name: String, _ request: APIRequest, appID: String, now: Date) -> APIResponse {
        guard let slot = ExternalSlot(rawValue: name) else { return .error(404, "not_found", "The slot is left or right.") }
        guard store.app(appID)?.allows("slot.\(slot.rawValue)") == true else {
            return .error(403, "scope_denied", "This app was not allowed to use the \(slot.rawValue) half.")
        }
        switch request.method {
        case "PUT":
            guard let content = try? JSONDecoder().decode(ExternalSlotContent.self, from: request.body) else {
                return .error(400, "invalid_json", "The body must be a JSON object with text, symbol, image, tint, progress, badge or ttl.")
            }
            if let image = content.image, store.image(appID, image) == nil {
                return .error(400, "unknown_image", "Upload the image first with PUT /v1/assets/\(image).")
            }
            store.setContent(appID, slot, content, now: now)
            return .ok()
        case "DELETE":
            store.clear(appID, slot)
            return .ok()
        default:
            return .error(405, "method_not_allowed", "Use PUT or DELETE.")
        }
    }

    // MARK: Pages and events

    private func pageRoute(_ route: [String], _ request: APIRequest, appID: String) -> APIResponse {
        switch (route.first, route.count) {
        case ("pages", 2): page(route[1], request, appID: appID)
        case ("pages", 3) where route[2] == "open": open(route[1], request, appID: appID)
        case ("events", 1): events(request, appID: appID)
        default: .error(404, "not_found", "Unknown path.")
        }
    }

    private static let maxPageBytes = 64 * 1024

    private func page(_ id: String, _ request: APIRequest, appID: String) -> APIResponse {
        if let refusal = pageRefusal(id, appID: appID) { return refusal }
        switch request.method {
        case "PUT":
            guard request.body.count <= Self.maxPageBytes else { return .error(413, "page_too_large", "A page is at most 64 KB.") }
            guard let page = try? JSONDecoder().decode(ExternalPage.self, from: request.body) else {
                return .error(400, "invalid_json", "The body must be a page: title and body (an element with a type).")
            }
            if let problem = page.problem() { return .error(422, "invalid_page", problem) }
            switch store.setPage(appID, id: id, page) {
            case .success: return .ok()
            case .failure: return .error(422, "page_limit", "An app has at most \(ExternalContentStore.maxPagesPerApp) pages.")
            }
        case "DELETE":
            store.removePage(appID, id: id)
            return .ok()
        default:
            return .error(405, "method_not_allowed", "Use PUT or DELETE.")
        }
    }

    private func pageRefusal(_ id: String, appID: String) -> APIResponse? {
        guard store.app(appID)?.allows("page") == true else {
            return .error(403, "scope_denied", "This app was not allowed to use pages.")
        }
        guard let pattern = Self.assetName, id.wholeMatch(of: pattern) != nil else {
            return .error(400, "invalid_name", "Page ids use letters, digits, dot, dash and underscore (up to 64).")
        }
        return nil
    }

    /// Asks Pendant to show the page. Whether it really opens is the user's setting; the answer says which happened.
    private func open(_ id: String, _ request: APIRequest, appID: String) -> APIResponse {
        if let refusal = pageRefusal(id, appID: appID) { return refusal }
        guard request.method == "POST" else { return .error(405, "method_not_allowed", "Use POST.") }
        guard store.page(appID, id) != nil else { return .error(404, "not_found", "Send the page first with PUT /v1/pages/\(id).") }
        return .json(["ok": true, "opened": openPage(appID, id)])
    }

    /// What happened since event `after` (`?after=<number>` or the `Last-Event-ID` header). Asking for `text/event-stream` (or
    /// `?stream=1`) keeps the connection open and sends the events as they happen; otherwise the answer is a JSON list.
    private func events(_ request: APIRequest, appID: String) -> APIResponse {
        guard request.method == "GET" else { return .error(405, "method_not_allowed", "Use GET.") }
        let after = request.query["after"].flatMap(Int.init) ?? request.header("last-event-id").flatMap(Int.init) ?? 0
        let list = store.events(of: appID, after: after)
        let wantsStream = request.header("accept")?.contains("text/event-stream") == true || request.query["stream"] == "1"
        if wantsStream {
            var response = APIResponse(status: 200, body: Data())
            response.stream = .init(appID: appID, backlog: list.reduce(Data()) { $0 + $1.sse })
            return response
        }
        return .json(["events": list.map(\.json), "next": list.last?.number ?? max(after, 0)])
    }

    // MARK: Assets

    fileprivate static let assetName = try? Regex("^[A-Za-z0-9._-]{1,64}$")

    private func asset(_ name: String, _ request: APIRequest, appID: String) -> APIResponse {
        guard let pattern = Self.assetName, name.wholeMatch(of: pattern) != nil else {
            return .error(400, "invalid_name", "Image names use letters, digits, dot, dash and underscore (up to 64).")
        }
        switch request.method {
        case "PUT":
            let type = request.header("content-type")?.lowercased() ?? ""
            guard type.hasPrefix("image/png") || type.hasPrefix("image/gif") else {
                return .error(415, "unsupported_type", "Send the file as image/png or image/gif.")
            }
            switch store.setImage(appID, name: name, data: request.body) {
            case .success: return .ok()
            case let .failure(failure): return Self.response(for: failure)
            }
        case "DELETE":
            store.removeImage(appID, name: name)
            return .ok()
        default:
            return .error(405, "method_not_allowed", "Use PUT or DELETE.")
        }
    }

    fileprivate static func response(for failure: ExternalImage.Failure) -> APIResponse {
        switch failure {
        case .tooLarge:
            .error(413, "image_too_large", "The file is larger than \(ExternalImage.maxBytes / 1024) KB.")
        case .notAnImage:
            .error(400, "invalid_image", "The file is not a readable PNG or GIF.")
        case let .tooBig(side):
            .error(422, "image_too_big", "The image is \(side) px on a side; the limit is \(ExternalImage.maxSide).")
        case .tooManyFrames:
            .error(422, "image_limit",
                   "Too many frames (limit \(ExternalImage.maxFrames)) or images (limit \(ExternalContentStore.maxAssetsPerApp)).")
        }
    }

    // MARK: Helpers

    static func bearerToken(_ header: String?) -> String? {
        guard let header else { return nil }
        let parts = header.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let token = parts[1].trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }

    /// Only the loopback names: a page cannot reach the interface through its own domain pointing at 127.0.0.1 (DNS rebinding).
    static func hostAllowed(_ host: String?) -> Bool {
        guard let host else { return false }
        let name = host.split(separator: ":", maxSplits: 1).first.map(String.init)?.lowercased() ?? host.lowercased()
        return name == "127.0.0.1" || name == "localhost"
    }
}

extension ExternalAPIRouter {
    /// `GET /v1/apps/self` says who the token belongs to; `DELETE` removes the app; `/v1/apps/self/icon` sets its icon.
    fileprivate func selfRoute(_ rest: [String], _ request: APIRequest, appID: String) -> APIResponse {
        if rest == ["icon"] { return icon(request, appID: appID) }
        if rest == ["island"] {
            guard request.method == "GET" else { return .error(405, "method_not_allowed", "Use GET.") }
            return .json(store.islandState(of: appID).json)
        }
        guard rest.isEmpty else { return .error(404, "not_found", "Unknown path.") }
        if request.method == "GET" {
            let app = store.app(appID)
            return .json(["id": appID, "name": app?.name ?? "", "scopes": app?.scopes ?? ExternalApp.defaultScopes])
        }
        guard request.method == "DELETE" else { return .error(405, "method_not_allowed", "Use GET or DELETE.") }
        store.unregister(id: appID)
        return .ok()
    }

    /// `PUT` with JSON (`symbol`, `tint`) or with a PNG (`Content-Type: image/png`); `DELETE` goes back to the default icon.
    fileprivate func icon(_ request: APIRequest, appID: String) -> APIResponse {
        switch request.method {
        case "DELETE":
            store.setIcon(appID, nil)
            return .ok()
        case "PUT":
            if request.header("content-type")?.lowercased().hasPrefix("image/png") == true {
                guard request.body.count <= ExternalAppIcon.maxPNGBytes else {
                    return .error(413, "image_too_large", "An icon is at most \(ExternalAppIcon.maxPNGBytes / 1024) KB.")
                }
                switch ExternalImage.decode(request.body) {
                case let .success(image) where !image.isAnimated:
                    store.setIcon(appID, ExternalAppIcon(png: request.body))
                    return .ok()
                case .success:
                    return .error(400, "invalid_image", "An icon is a single PNG image.")
                case let .failure(failure):
                    return Self.response(for: failure)
                }
            }
            guard let icon = try? JSONDecoder().decode(ExternalAppIcon.self, from: request.body), icon.png == nil else {
                return .error(400, "invalid_json", "Send symbol and tint as JSON, or a PNG with Content-Type: image/png.")
            }
            let clean = icon.sanitized
            store.setIcon(appID, clean.symbol == nil && clean.tint == nil ? nil : clean)
            return .ok()
        default:
            return .error(405, "method_not_allowed", "Use PUT or DELETE.")
        }
    }
}

extension ExternalAPIRouter {
    /// `PUT` / `DELETE /v1/previews/{id}`: the line under the swollen capsule (shown on hover; popping it up comes with `show`).
    fileprivate func previewRoute(_ rest: [String], _ request: APIRequest, appID: String) -> APIResponse {
        let id = rest[0]
        guard let pattern = Self.assetName, id.wholeMatch(of: pattern) != nil else {
            return .error(400, "invalid_name", "Preview ids use letters, digits, dot, dash and underscore (up to 64).")
        }
        guard rest.count == 1 else { return .error(404, "not_found", "Unknown path.") }
        switch request.method {
        case "PUT":
            guard let preview = try? JSONDecoder().decode(ExternalPreview.self, from: request.body) else {
                return .error(400, "invalid_json", "The body must be a preview: items (each with a text), align, separator.")
            }
            if let problem = preview.problem() { return .error(422, "invalid_preview", problem) }
            if let image = preview.items.compactMap(\.image).first(where: { store.image(appID, $0) == nil }) {
                return .error(400, "unknown_image", "Upload the image first with PUT /v1/assets/\(image).")
            }
            guard store.setPreview(appID, id: id, preview) else {
                return .error(422, "preview_limit", "An app has at most \(ExternalContentStore.maxPreviewsPerApp) previews.")
            }
            return .ok()
        case "DELETE":
            store.removePreview(appID, id: id)
            return .ok()
        default:
            return .error(405, "method_not_allowed", "Use PUT or DELETE.")
        }
    }
}
