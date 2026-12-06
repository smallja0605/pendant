import Foundation
import Testing
@testable import Pendant

/// Pages (E4): validation, the endpoints, events and the tab they get in the open capsule.
@MainActor
struct ExternalPageTests {
    private let samplePage = ##"""
    {"title":"Demo","symbol":"chart.bar.fill","width":6,"body":{"type":"vstack","children":[
      {"type":"text","text":"12 / 20","style":"title"},{"type":"progress","value":0.6},
      {"type":"button","id":"refresh","label":"Refresh"}]}}
    """##

    private func make(scopes: [String]? = ["slot.left", "slot.right", "page"], mayOpen: Bool = true)
        -> (ExternalAPIRouter, ExternalContentStore, opened: OpenedBox) {
        let defaults = UserDefaults(suiteName: "pendant.test.pages.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        let store = ExternalContentStore(defaults: defaults, settings: { settings })
        store.register(id: "demo", name: "Demo", scopes: scopes)
        let box = OpenedBox()
        let router = ExternalAPIRouter(store: store, authenticate: { $0 == "t" ? "demo" : nil },
                                       openPage: { app, page in
                                           box.calls.append("\(app)/\(page)")
                                           return mayOpen
                                       })
        return (router, store, box)
    }

    final class OpenedBox { var calls: [String] = [] }

    private func call(_ router: ExternalAPIRouter, _ method: String, _ path: String, body: String = "", query: [String: String] = [:])
        -> APIResponse {
        router.handle(APIRequest(method: method, path: path, headers: ["host": "127.0.0.1:1", "authorization": "Bearer t"],
                                 body: Data(body.utf8), query: query))
    }

    @Test func aGoodPageIsStoredAndRemoved() {
        let (router, store, _) = make()
        #expect(call(router, "PUT", "/v1/pages/main", body: samplePage).status == 200)
        #expect(store.page("demo", "main")?.cells == 6)
        #expect(store.pageIDs(of: "demo") == ["main"])
        #expect(call(router, "DELETE", "/v1/pages/main").status == 200)
        #expect(store.page("demo", "main") == nil)
    }

    @Test func badPagesAreRefused() {
        let (router, _, _) = make()
        #expect(call(router, "PUT", "/v1/pages/a", body: "nope").status == 400)
        #expect(call(router, "PUT", "/v1/pages/a", body: ##"{"title":"x","body":{"type":"web"}}"##).status == 422)
        #expect(call(router, "PUT", "/v1/pages/a", body: ##"{"title":"","body":{"type":"spacer"}}"##).status == 422)
        #expect(call(router, "PUT", "/v1/pages/a", body: ##"{"title":"x","body":{"type":"button"}}"##).status == 422)
        #expect(call(router, "PUT", "/v1/pages/a", body: ##"{"title":"x","body":{"type":"text","tint":"red"}}"##).status == 422)
        #expect(call(router, "PUT", "/v1/pages/bad name", body: samplePage).status == 400)
    }

    @Test func deepOrHugePagesAreRefused() {
        var node = PageNode(type: "spacer")
        for _ in 0..<ExternalPage.maxDepth { node = PageNode(type: "vstack", children: [node]) }
        #expect(ExternalPage(title: "x", body: node).problem() != nil)
        let wide = PageNode(type: "vstack", children: Array(repeating: PageNode(type: "spacer"), count: ExternalPage.maxChildren + 1))
        #expect(ExternalPage(title: "x", body: wide).problem() != nil)
        let fine = PageNode(type: "vstack", children: Array(repeating: PageNode(type: "spacer"), count: ExternalPage.maxChildren))
        #expect(ExternalPage(title: "x", body: fine).problem() == nil)
    }

    @Test func anAppHasAtMostEightPages() {
        let (router, _, _) = make()
        for index in 0..<ExternalContentStore.maxPagesPerApp {
            #expect(call(router, "PUT", "/v1/pages/p\(index)", body: samplePage).status == 200)
        }
        #expect(call(router, "PUT", "/v1/pages/extra", body: samplePage).status == 422)
        #expect(call(router, "PUT", "/v1/pages/p0", body: samplePage).status == 200) // replacing is fine
    }

    @Test func pagesNeedTheScope() {
        let (router, _, _) = make(scopes: ["slot.left"])
        #expect(call(router, "PUT", "/v1/pages/main", body: samplePage).status == 403)
        #expect(call(router, "POST", "/v1/pages/main/open").status == 403)
    }

    @Test func openAnswersWhetherItOpened() {
        let (router, _, box) = make()
        #expect(call(router, "POST", "/v1/pages/main/open").status == 404) // not sent yet
        _ = call(router, "PUT", "/v1/pages/main", body: samplePage)
        let response = call(router, "POST", "/v1/pages/main/open")
        #expect(response.status == 200 && String(data: response.body, encoding: .utf8)?.contains("\"opened\":true") == true)
        #expect(box.calls == ["demo/main"])
        let (closed, _, _) = make(mayOpen: false)
        _ = call(closed, "PUT", "/v1/pages/main", body: samplePage)
        #expect(String(data: call(closed, "POST", "/v1/pages/main/open").body, encoding: .utf8)?.contains("\"opened\":false") == true)
    }

    @Test func buttonEventsReachTheApp() throws {
        let (router, store, _) = make()
        store.emitButton("demo", page: "main", id: "refresh")
        store.emitButton("demo", page: "main", id: "again")
        let all = try JSONSerialization.jsonObject(with: call(router, "GET", "/v1/events").body) as? [String: Any]
        #expect((all?["events"] as? [[String: Any]])?.count == 2)
        #expect(all?["next"] as? Int == 2)
        let later = try JSONSerialization.jsonObject(with: call(router, "GET", "/v1/events", query: ["after": "1"]).body) as? [String: Any]
        let events = later?["events"] as? [[String: Any]]
        #expect(events?.count == 1 && events?.first?["button"] as? String == "again")
    }

    @Test func eventsStayWithTheirApp() {
        var log = ExternalEventLog()
        log.append(appID: "a", type: "button", page: "p", button: "x")
        log.append(appID: "b", type: "button", page: "p", button: "y")
        #expect(log.events(of: "a", after: 0).count == 1)
        for _ in 0..<(ExternalEventLog.capacity + 20) { log.append(appID: "a", type: "button", page: "p", button: "z") }
        #expect(log.events(of: "a", after: 0).count == ExternalEventLog.capacity)
    }

    @Test func removingTheAppRemovesItsPages() {
        let (router, store, _) = make()
        _ = call(router, "PUT", "/v1/pages/main", body: samplePage)
        store.emitButton("demo", page: "main", id: "refresh")
        store.unregister(id: "demo")
        #expect(store.pageIDs(of: "demo").isEmpty)
        #expect(store.events(of: "demo", after: 0).isEmpty)
    }

    @Test func theQueryIsParsed() {
        guard case let .request(request) = HTTPParser.parse(Data("GET /v1/events?after=7&x=a%20b HTTP/1.1\r\nHost: h\r\n\r\n".utf8)) else {
            Issue.record("not parsed")
            return
        }
        #expect(request.path == "/v1/events" && request.query["after"] == "7" && request.query["x"] == "a b")
    }

    @Test func moduleIDsRoundTrip() {
        let id = ExternalPageModule.moduleID(appID: "ab12", pageID: "my.page-1")
        let parts = ExternalPageModule.parts(of: id)
        #expect(parts?.appID == "ab12" && parts?.pageID == "my.page-1")
        #expect(ExternalPageModule.parts(of: "media") == nil)
    }

    /// The example page in docs/EXTERNAL-API.md must stay valid.
    @Test func theDocumentedExamplePageIsValid() throws {
        let json = #"""
        {"title":"今日","symbol":"sun.max","width":5,"body":{"type":"vstack","children":[
          {"type":"text","text":"步數","style":"caption"},
          {"type":"progress","value":0.7,"tint":"#30D158"},
          {"type":"list","items":[{"text":"早餐","detail":"320 kcal","symbol":"fork.knife"}]},
          {"type":"button","id":"refresh","label":"更新","symbol":"arrow.clockwise"}]}}
        """#
        let page = try JSONDecoder().decode(ExternalPage.self, from: Data(json.utf8))
        #expect(page.problem() == nil)
    }
}
