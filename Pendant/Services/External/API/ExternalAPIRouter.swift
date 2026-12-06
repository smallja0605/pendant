import Foundation

/// The routes of the local interface (`/v1/...`). Knows nothing about sockets: a request goes in, a response comes out, so the
/// whole interface is testable. Who may call is decided by the injected `authenticate` (the token → app id lookup).
@MainActor
final class ExternalAPIRouter {
    static let version = "1"

    private let store: ExternalContentStore
    private let authenticate: (String) -> String?
    private let originAllowed: (String) -> Bool
    private var limiter: RateLimiter

    /// `authenticate`: bearer token → id of an app that is let in (nil: unknown token).
    /// `originAllowed`: whether a web page from this origin may call (nothing is allowed until the user lists sites).
    init(store: ExternalContentStore = .shared, limiter: RateLimiter = RateLimiter(),
         authenticate: @escaping (String) -> String?, originAllowed: @escaping (String) -> Bool = { _ in false }) {
        self.store = store
        self.limiter = limiter
        self.authenticate = authenticate
        self.originAllowed = originAllowed
    }

    func handle(_ request: APIRequest, now: Date = Date()) -> APIResponse {
        if let refusal = refusal(for: request) { return refusal }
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
        case ("apps", 2) where route[1] == "self":
            guard request.method == "DELETE" else { return .error(405, "method_not_allowed", "Use DELETE.") }
            store.unregister(id: appID)
            return .ok()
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

    // MARK: Slots

    private func slot(_ name: String, _ request: APIRequest, appID: String, now: Date) -> APIResponse {
        guard let slot = ExternalSlot(rawValue: name) else { return .error(404, "not_found", "The slot is left or right.") }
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

    // MARK: Assets

    private static let assetName = try? Regex("^[A-Za-z0-9._-]{1,64}$")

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

    private static func response(for failure: ExternalImage.Failure) -> APIResponse {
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
