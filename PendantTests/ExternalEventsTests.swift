import Foundation
import Testing
@testable import Pendant

/// Following events live (Server-Sent Events), taps, the slot action and the `pendant://` links (E5).
@MainActor
struct ExternalEventsTests {
    private func makeStore() -> (ExternalContentStore, AppSettings) {
        let defaults = UserDefaults(suiteName: "pendant.test.events.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        let store = ExternalContentStore(defaults: defaults, settings: { settings })
        store.register(id: "demo", name: "Demo", scopes: ExternalApp.allScopes)
        return (store, settings)
    }

    @Test func anEventIsWrittenAsAServerSentMessage() throws {
        var log = ExternalEventLog()
        let event = log.append(appID: "demo", type: "tap", slot: "left")
        let text = try #require(String(data: event.sse, encoding: .utf8))
        #expect(text.hasPrefix("id: 1\nevent: tap\ndata: {"))
        #expect(text.hasSuffix("\n\n"))
        #expect(text.contains("\"slot\":\"left\""))
        #expect(!text.contains("\"page\""))
    }

    @Test func tapsAndButtonsGoToTheSink() {
        let (store, _) = makeStore()
        var seen: [ExternalEvent] = []
        store.eventSink = { seen.append($0) }
        store.emitTap("demo", slot: .right)
        store.emitButton("demo", page: "main", id: "go")
        #expect(seen.map(\.type) == ["tap", "button"])
        #expect(seen.first?.slot == "right" && seen.last?.button == "go")
    }

    @Test func removingTheAppTellsTheServer() {
        let (store, _) = makeStore()
        var removed: [String] = []
        store.removedSink = { removed.append($0) }
        store.unregister(id: "demo")
        #expect(removed == ["demo"])
    }

    @Test func theRouterOpensAStreamWithWhatWasMissed() {
        let (store, _) = makeStore()
        store.emitButton("demo", page: "p", id: "a")
        store.emitButton("demo", page: "p", id: "b")
        let router = ExternalAPIRouter(store: store, authenticate: { $0 == "t" ? "demo" : nil })
        func get(_ headers: [String: String] = [:], query: [String: String] = [:]) -> APIResponse {
            router.handle(APIRequest(method: "GET", path: "/v1/events",
                                     headers: ["host": "127.0.0.1:1", "authorization": "Bearer t"].merging(headers) { $1 },
                                     body: Data(), query: query))
        }
        let stream = get(["accept": "text/event-stream", "last-event-id": "1"])
        #expect(stream.stream?.appID == "demo")
        let backlog = String(data: stream.stream?.backlog ?? Data(), encoding: .utf8) ?? ""
        #expect(backlog.contains("id: 2") && !backlog.contains("id: 1\n"))
        let head = String(data: stream.serialized, encoding: .utf8) ?? ""
        #expect(head.contains("Content-Type: text/event-stream") && !head.contains("Content-Length"))
        #expect(get().stream == nil) // without the Accept header it stays a plain JSON list
    }

    @Test func aStreamOverARealSocketGetsLiveEventsAndEndsWithTheApp() async throws {
        let (store, _) = makeStore()
        let service = ExternalAPIService()
        let port = try #require(service.start(port: 0, store: store, authenticate: { $0 == "t" ? "demo" : nil }))
        defer { service.stop() }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/events")!)
        request.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") == "text/event-stream")
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            store.emitButton("demo", page: "main", id: "go")
        }
        var lines: [String] = []
        for try await line in bytes.lines {
            lines.append(line)
            if line.hasPrefix("data:") { break }
        }
        #expect(lines.contains("event: button"))
        #expect(lines.contains { $0.contains("\"button\":\"go\"") })
    }

    // MARK: Action and links

    @Test func onlyKnownActionsAreKept() {
        #expect(ExternalSlotContent(text: "a", action: "event").sanitized.action == "event")
        #expect(ExternalSlotContent(text: "a", action: "launch-missiles").sanitized.action == nil)
    }

    @Test func linksOpenAPageAndNothingElse() {
        #expect(ExternalURL.parse(URL(string: "pendant://page/ab12/main")!) == .openPage(appID: "ab12", pageID: "main"))
        #expect(ExternalURL.parse(URL(string: "pendant://page/ab12")!) == nil)
        #expect(ExternalURL.parse(URL(string: "pendant://slot/left?text=hi")!) == nil)
        #expect(ExternalURL.parse(URL(string: "https://page/a/b")!) == nil)
    }

    @Test func aLinkOpensAPageOnlyWhenTheUserAllowsIt() {
        let (store, settings) = makeStore()
        let page = ExternalPage(title: "T", body: PageNode(type: "spacer"))
        _ = store.setPage("demo", id: "main", page)
        let controller = ExternalAPIController(settings: { settings })
        let url = URL(string: "pendant://page/demo/main")!
        #expect(!controller.handle(url: url, store: store))
        settings.externalAppsMayOpenPages = true
        #expect(controller.handle(url: url, store: store))
        #expect(!controller.handle(url: URL(string: "pendant://page/demo/missing")!, store: store))
    }

    // MARK: Island state

    @Test func theIslandStateFollowsContentPlacementAndTheSwitch() {
        let (store, settings) = makeStore()
        let screen = ObjectIdentifier(NSObject())
        #expect(store.islandState(of: "demo").island == .none)
        store.setContent("demo", .left, ExternalSlotContent(text: "1"))
        #expect(store.islandState(of: "demo").island == .waiting)
        store.reportIslands(from: screen, placed: ["ext.demo": ExternalIslandState(island: .secondary, side: .left)])
        #expect(store.islandState(of: "demo") == ExternalIslandState(island: .secondary, side: .left))
        // Another screen has it as the main island: the better place counts.
        let other = ObjectIdentifier(NSObject())
        store.reportIslands(from: other, placed: ["ext.demo": ExternalIslandState(island: .main)])
        #expect(store.islandState(of: "demo").island == .main)
        settings.setActivityRole("ext.demo", .hidden)
        #expect(store.islandState(of: "demo").island == .off)
    }

    @Test func changesOfTheIslandStateAreEventsButTheFirstStateIsNot() {
        let (store, _) = makeStore()
        var seen: [ExternalEvent] = []
        store.eventSink = { seen.append($0) }
        let screen = ObjectIdentifier(NSObject())
        store.reportIslands(from: screen, placed: [:])
        #expect(seen.isEmpty)
        store.setContent("demo", .left, ExternalSlotContent(text: "1"))
        store.reportIslands(from: screen, placed: ["ext.demo": ExternalIslandState(island: .secondary, side: .right)])
        store.reportIslands(from: screen, placed: ["ext.demo": ExternalIslandState(island: .secondary, side: .right)])
        #expect(seen.map(\.island) == ["secondary"])
        #expect(seen.first?.json["side"] as? String == "right")
        #expect(seen.first?.type == "island")
    }

    @Test func anAppCanAskWhereItIs() throws {
        let (store, _) = makeStore()
        let router = ExternalAPIRouter(store: store, authenticate: { $0 == "t" ? "demo" : nil }, originAllowed: { _ in false })
        let request = APIRequest(method: "GET", path: "/v1/apps/self/island",
                                 headers: ["host": "127.0.0.1", "authorization": "Bearer t"], body: Data())
        let response = router.handle(request)
        #expect(response.status == 200)
        let json = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        #expect(json["island"] as? String == "none")
    }
}
