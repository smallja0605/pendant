import Foundation
import Testing
@testable import Pendant

/// Popping up a preview (POST /v1/previews/{id}/show): scope, island state, queueing, the rate limit and the inserted text.
@MainActor
struct ExternalPopupTests {
    private let screen = ObjectIdentifier(NSObject())

    private func makeRouter(scopes: [String] = ExternalApp.allScopes) -> (ExternalContentStore, ExternalAPIRouter) {
        let defaults = UserDefaults(suiteName: "pendant.test.popups.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        let store = ExternalContentStore(defaults: defaults, settings: { settings })
        store.register(id: "demo", name: "Demo", scopes: scopes)
        store.capsuleBusy = { false }
        store.setContent("demo", .left, ExternalSlotContent(text: "1"))
        let router = ExternalAPIRouter(store: store, authenticate: { $0 == "t" ? "demo" : nil }, originAllowed: { _ in false })
        return (store, router)
    }

    private func call(_ router: ExternalAPIRouter, _ method: String, _ path: String, _ body: String = "") -> APIResponse {
        router.handle(APIRequest(method: method, path: path, headers: ["host": "127.0.0.1", "authorization": "Bearer t"],
                                 body: Data(body.utf8)))
    }

    private func json(_ response: APIResponse) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: response.body) as? [String: Any]) ?? [:]
    }

    private let preview = ##"{"items":[{"text":"CPU 72%"},{"text":"64°C"}],"separator":"·"}"##

    @Test func showingNeedsThePreviewScopeAndAKnownPreview() {
        let (_, router) = makeRouter(scopes: ["slot.left", "slot.right"])
        #expect(call(router, "POST", "/v1/previews/ex1/show").status == 403)
        let (_, full) = makeRouter()
        #expect(call(full, "POST", "/v1/previews/ex1/show").status == 404)
        #expect(call(full, "GET", "/v1/previews/ex1/show").status == 405)
    }

    @Test func offTheIslandsItAnswersOff() {
        let (store, router) = makeRouter()
        #expect(call(router, "PUT", "/v1/previews/ex1", preview).status == 200)
        let response = call(router, "POST", "/v1/previews/ex1/show")
        #expect(response.status == 200)
        #expect(json(response)["shown"] as? String == "off")
        #expect(store.popups["demo"] == nil)
    }

    @Test func onASecondaryIslandItShowsThenRefusesTooSoon() {
        let (store, router) = makeRouter()
        _ = call(router, "PUT", "/v1/previews/ex1", preview)
        store.reportIslands(from: screen, placed: ["ext.demo": ExternalIslandState(island: .secondary, side: .right)])
        let first = call(router, "POST", "/v1/previews/ex1/show", #"{"seconds":2,"position":"left"}"#)
        #expect(json(first)["shown"] as? String == "secondary")
        #expect(json(first)["side"] as? String == "right")
        let again = call(router, "POST", "/v1/previews/ex1/show")
        #expect(again.status == 429)
        #expect(again.extraHeaders["Retry-After"] == "3")
    }

    @Test func aBadPositionIsRefused() {
        let (store, router) = makeRouter()
        _ = call(router, "PUT", "/v1/previews/ex1", preview)
        store.reportIslands(from: screen, placed: ["ext.demo": ExternalIslandState(island: .main)])
        #expect(call(router, "POST", "/v1/previews/ex1/show", #"{"position":"top"}"#).status == 400)
        #expect(json(call(router, "POST", "/v1/previews/ex1/show", #"{"position":"right"}"#))["shown"] as? String == "main")
    }

    @Test func aBusyCapsuleQueuesThePopup() {
        let (store, router) = makeRouter()
        _ = call(router, "PUT", "/v1/previews/ex1", preview)
        store.reportIslands(from: screen, placed: ["ext.demo": ExternalIslandState(island: .main)])
        store.capsuleBusy = { true }
        #expect(json(call(router, "POST", "/v1/previews/ex1/show"))["shown"] as? String == "queued")
    }

    @Test func theRateLimitCountsFromTheLastPopup() {
        let (store, router) = makeRouter()
        _ = call(router, "PUT", "/v1/previews/ex1", preview)
        store.reportIslands(from: screen, placed: ["ext.demo": ExternalIslandState(island: .main)])
        let start = Date()
        #expect(store.showPreview("demo", id: "ex1", seconds: 4, position: .middle, now: start) == .shown(.init(island: .main)))
        #expect(store.showPreview("demo", id: "ex1", seconds: 4, position: .middle, now: start + 1) == .tooSoon(2))
        #expect(store.showPreview("demo", id: "ex1", seconds: 4, position: .middle, now: start + 3) == .shown(.init(island: .main)))
    }

    @Test func thePreviewSettingsHaveDefaultsAndAreKept() {
        let (store, _) = makeRouter()
        #expect(store.app("demo")?.previewWidth == ExternalApp.defaultPreviewWidth)
        #expect(store.app("demo")?.previewScrollsOn == true)
        store.setPreviewSettings("demo", maxWidth: 200, scrolls: false)
        store.register(id: "demo", name: "Demo 2", scopes: ExternalApp.allScopes)
        #expect(store.app("demo")?.previewWidth == 200)
        #expect(store.app("demo")?.previewScrollsOn == false)
    }
}
