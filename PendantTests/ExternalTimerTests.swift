import Foundation
import Testing
@testable import Pendant

/// A half's count-up timer: sent at start / pause / stop, counted by Pendant in between.
@MainActor
struct ExternalTimerTests {
    private func makeRouter() -> (ExternalContentStore, ExternalAPIRouter) {
        let defaults = UserDefaults(suiteName: "pendant.test.timer.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        let store = ExternalContentStore(defaults: defaults, settings: { settings })
        store.register(id: "demo", name: "Demo", scopes: ExternalApp.allScopes)
        let router = ExternalAPIRouter(store: store, authenticate: { $0 == "t" ? "demo" : nil }, originAllowed: { _ in false })
        return (store, router)
    }

    private func put(_ router: ExternalAPIRouter, _ body: String) -> Int {
        router.handle(APIRequest(method: "PUT", path: "/v1/slots/right",
                                 headers: ["host": "127.0.0.1", "authorization": "Bearer t"], body: Data(body.utf8))).status
    }

    @Test func aRunningTimerCountsFromWhenItArrived() throws {
        let (store, router) = makeRouter()
        #expect(put(router, #"{"symbol":"stopwatch","text":"x","timer":{"elapsed":754,"running":true}}"#) == 200)
        let content = try #require(store.content("demo", .right))
        #expect(content.text == nil)
        let timer = try #require(content.timer)
        let start = try #require(timer.received)
        #expect(timer.seconds(at: start) == 754)
        #expect(timer.seconds(at: start + 6.4) == 760)
    }

    @Test func aHeldTimerStaysPut() throws {
        let (store, router) = makeRouter()
        #expect(put(router, #"{"timer":{"elapsed":754,"running":false}}"#) == 200)
        let timer = try #require(store.content("demo", .right)?.timer)
        #expect(!timer.isRunning)
        #expect(timer.seconds(at: Date() + 100) == 754)
    }

    @Test func runningIsTheDefaultAndElapsedIsClamped() throws {
        let (store, router) = makeRouter()
        #expect(put(router, #"{"timer":{"elapsed":9999999}}"#) == 200)
        let timer = try #require(store.content("demo", .right)?.timer)
        #expect(timer.isRunning)
        #expect(timer.elapsed == ExternalTimer.maxElapsed)
        #expect(put(router, #"{"timer":{"elapsed":-5}}"#) == 200)
        #expect(store.content("demo", .right)?.timer?.elapsed == 0)
    }

    @Test func badTimersAreRefused() {
        let (_, router) = makeRouter()
        #expect(put(router, #"{"timer":{}}"#) == 400)
        #expect(put(router, #"{"timer":{"elapsed":"3"}}"#) == 400)
        #expect(put(router, #"{"timer":{"elapsed":3,"running":"yes"}}"#) == 400)
        #expect(put(router, #"{"timer":5}"#) == 400)
    }

    @Test func theTextGrowsAnHourField() {
        #expect(ExternalTimer.text(5) == "0:05")
        #expect(ExternalTimer.text(754) == "12:34")
        #expect(ExternalTimer.text(3723) == "1:02:03")
        #expect(ExternalTimer.text(359_999) == "99:59:59")
    }
}
