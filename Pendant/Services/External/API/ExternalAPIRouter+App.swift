import Foundation

extension ExternalAPIRouter {
    /// `GET /v1/apps/self` says who the token belongs to; `DELETE` removes the app; `/v1/apps/self/icon` sets its icon.
    func selfRoute(_ rest: [String], _ request: APIRequest, appID: String) -> APIResponse {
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
    func icon(_ request: APIRequest, appID: String) -> APIResponse {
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
    func previewRoute(_ rest: [String], _ request: APIRequest, appID: String) -> APIResponse {
        let id = rest[0]
        guard let pattern = Self.assetName, id.wholeMatch(of: pattern) != nil else {
            return .error(400, "invalid_name", "Preview ids use letters, digits, dot, dash and underscore (up to 64).")
        }
        if rest.count == 2, rest[1] == "show" { return showPreview(id, request, appID: appID) }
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

    /// `POST /v1/previews/{id}/show` with `seconds` and `position` (where the text goes on a secondary island).
    func showPreview(_ id: String, _ request: APIRequest, appID: String) -> APIResponse {
        guard request.method == "POST" else { return .error(405, "method_not_allowed", "Use POST.") }
        guard store.app(appID)?.allows("preview") == true else {
            return .error(403, "scope_denied", "This app was not allowed to pop up previews.")
        }
        let body = request.body.isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        guard let body else { return .error(400, "invalid_json", "The body must be a JSON object with seconds and position.") }
        let seconds = (body["seconds"] as? Double) ?? ExternalContentStore.defaultPopupSeconds
        let position = (body["position"] as? String).map(ExternalPopup.Position.init(rawValue:)) ?? .middle
        guard let position else { return .error(400, "invalid_position", "position is left, middle or right.") }
        func answer(_ shown: String, _ state: ExternalIslandState) -> APIResponse {
            .json(["ok": true, "shown": shown].merging(state.json) { $1 })
        }
        switch store.showPreview(appID, id: id, seconds: seconds, position: position) {
        case let .shown(state): return answer(state.island.rawValue, state)
        case let .queued(state): return answer("queued", state)
        case let .off(state): return answer("off", state)
        case .unknownPreview: return .error(404, "not_found", "Send the preview first with PUT /v1/previews/\(id).")
        case let .tooSoon(wait):
            let gap = Int(ExternalContentStore.popupInterval)
            var response = APIResponse.error(429, "too_soon", "Pop-ups of one app are at least \(gap) s apart.")
            response.extraHeaders["Retry-After"] = String(Int(wait.rounded(.up)))
            return response
        }
    }
}
