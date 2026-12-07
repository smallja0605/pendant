import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Pendant

// MARK: - Parser, responses, limiter (pure)

struct HTTPParserTests {
    private func parse(_ text: String) -> HTTPParser.Result { HTTPParser.parse(Data(text.utf8)) }

    @Test func readsMethodPathHeadersAndBody() {
        let text = "PUT /v1/slots/left?x=1 HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 2\r\nAuthorization: Bearer abc\r\n\r\n{}"
        guard case let .request(request) = parse(text) else { Issue.record("not parsed"); return }
        #expect(request.method == "PUT")
        #expect(request.path == "/v1/slots/left")
        #expect(request.header("AUTHORIZATION") == "Bearer abc")
        #expect(request.body == Data("{}".utf8))
    }

    @Test func waitsForTheRestOfTheRequest() {
        guard case .incomplete = parse("GET /v1 HTTP/1.1\r\nHost: x") else { Issue.record("should wait"); return }
        guard case .incomplete = parse("PUT /v1/x HTTP/1.1\r\nContent-Length: 5\r\n\r\nab") else { Issue.record("should wait"); return }
    }

    @Test func refusesMalformedAndOversizedRequests() {
        func status(_ result: HTTPParser.Result) -> Int? { if case let .failure(response) = result { response.status } else { nil } }
        #expect(status(parse("nonsense\r\n\r\n")) == 400)
        #expect(status(parse("GET /v1 HTTP/1.1\r\nBroken header\r\n\r\n")) == 400)
        #expect(status(parse("PUT /x HTTP/1.1\r\nContent-Length: 999999\r\n\r\n")) == 413)
        #expect(status(parse("PUT /x HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n")) == 501)
        #expect(status(HTTPParser.parse(Data(repeating: 65, count: HTTPParser.maxHeaderBytes + 10))) == 431)
    }

    @Test func responsesCarryLengthAndCloseTheConnection() {
        let text = String(data: APIResponse.error(404, "not_found", "x").serialized, encoding: .utf8) ?? ""
        #expect(text.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
        #expect(text.contains("Connection: close"))
        #expect(text.contains("Content-Length: "))
        #expect(text.contains("\"code\":\"not_found\""))
    }
}

struct RateLimiterTests {
    @Test func allowsABurstThenWaitsThenRefills() {
        var limiter = RateLimiter(capacity: 3, rate: 1)
        let start = Date()
        #expect((0..<3).allSatisfy { _ in limiter.take("a", now: start) == nil })
        let wait = limiter.take("a", now: start)
        #expect(wait != nil && wait! > 0 && wait! <= 1)
        #expect(limiter.take("b", now: start) == nil) // another app has its own bucket
        #expect(limiter.take("a", now: start.addingTimeInterval(1.1)) == nil)
    }
}

// MARK: - Router

@MainActor
struct ExternalAPIRouterTests {
    private let token = UUID().uuidString

    private func make(limiter: RateLimiter = RateLimiter(), origins: @escaping (String) -> Bool = { _ in false })
        -> (ExternalAPIRouter, ExternalContentStore) {
        let suite = "pendant.test.api.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let settings = AppSettings(defaults: defaults)
        let store = ExternalContentStore(defaults: defaults, settings: { settings })
        store.register(id: "demo", name: "Demo")
        let token = token
        let router = ExternalAPIRouter(store: store, limiter: limiter, authenticate: { $0 == token ? "demo" : nil }, originAllowed: origins)
        return (router, store)
    }

    private func call(_ router: ExternalAPIRouter, _ method: String, _ path: String, body: String = "", token: String? = nil,
                      headers: [String: String] = [:], data: Data? = nil, now: Date = Date()) -> APIResponse {
        var all = ["host": "127.0.0.1:47017"].merging(headers) { $1 }
        if let token { all["authorization"] = "Bearer \(token)" }
        return router.handle(APIRequest(method: method, path: path, headers: all, body: data ?? Data(body.utf8)), now: now)
    }

    @Test func helloNeedsNoToken() {
        let (router, _) = make()
        #expect(call(router, "GET", "/v1").status == 200)
    }

    @Test func everythingElseNeedsAValidToken() {
        let (router, _) = make()
        #expect(call(router, "PUT", "/v1/slots/left", body: "{}").status == 401)
        #expect(call(router, "PUT", "/v1/slots/left", body: "{}", token: "wrong").status == 401)
    }

    @Test func puttingASlotShowsItAndDeletingClearsIt() {
        let (router, store) = make()
        #expect(call(router, "PUT", "/v1/slots/right", body: ##"{"text":"8,420","tint":"#30D158"}"##, token: token).status == 200)
        #expect(store.content("demo", .right)?.text == "8,420")
        #expect(store.isLive("demo"))
        #expect(call(router, "DELETE", "/v1/slots/right", token: token).status == 200)
        #expect(!store.isLive("demo"))
    }

    @Test func badBodiesAndPathsAreRefused() {
        let (router, _) = make()
        #expect(call(router, "PUT", "/v1/slots/left", body: "not json", token: token).status == 400)
        #expect(call(router, "PUT", "/v1/slots/left", body: #"{"text":5}"#, token: token).status == 400)
        #expect(call(router, "PUT", "/v1/slots/middle", body: "{}", token: token).status == 404)
        #expect(call(router, "GET", "/v1/slots/left", token: token).status == 405)
        #expect(call(router, "PUT", "/v2/slots/left", token: token).status == 404)
        #expect(call(router, "PUT", "/v1/slots/left", body: #"{"image":"missing"}"#, token: token).status == 400)
    }

    @Test func uploadedImagesCanBeUsedAndBadOnesAreRefused() {
        let (router, store) = make()
        let png = pngData(side: 16)
        #expect(call(router, "PUT", "/v1/assets/pet", token: token, headers: ["content-type": "image/png"], data: png).status == 200)
        #expect(call(router, "PUT", "/v1/slots/left", body: #"{"image":"pet"}"#, token: token).status == 200)
        #expect(store.image("demo", "pet") != nil)
        #expect(call(router, "PUT", "/v1/assets/pet", token: token, headers: ["content-type": "text/plain"], data: png).status == 415)
        #expect(call(router, "PUT", "/v1/assets/big", token: token, headers: ["content-type": "image/png"], data: pngData(side: 65)).status == 422)
        #expect(call(router, "PUT", "/v1/assets/junk", token: token, headers: ["content-type": "image/gif"], data: Data("x".utf8)).status == 400)
        #expect(call(router, "PUT", "/v1/assets/bad name!", token: token, headers: ["content-type": "image/png"], data: png).status == 400)
    }

    @Test func webPagesAndForeignHostsAreRefused() {
        let (router, _) = make()
        #expect(call(router, "GET", "/v1", headers: ["origin": "https://evil.example"]).status == 403)
        #expect(call(router, "GET", "/v1", headers: ["host": "rebind.example:47017"]).status == 403)
        #expect(call(router, "GET", "/v1", headers: ["host": "localhost:47017"]).status == 200)
        let (allowing, _) = make(origins: { $0 == "https://ha.example" })
        #expect(call(allowing, "GET", "/v1", headers: ["origin": "https://ha.example"]).status == 200)
        #expect(call(allowing, "GET", "/v1", headers: ["origin": "https://other.example"]).status == 403)
    }

    @Test func updatesAreRateLimitedPerApp() {
        let (router, _) = make(limiter: RateLimiter(capacity: 2, rate: 1))
        let now = Date()
        #expect(call(router, "PUT", "/v1/slots/left", body: #"{"text":"1"}"#, token: token, now: now).status == 200)
        #expect(call(router, "PUT", "/v1/slots/left", body: #"{"text":"2"}"#, token: token, now: now).status == 200)
        let limited = call(router, "PUT", "/v1/slots/left", body: #"{"text":"3"}"#, token: token, now: now)
        #expect(limited.status == 429)
        #expect(limited.extraHeaders["Retry-After"] != nil)
    }

    @Test func anAppCanReadItsOwnID() throws {
        let (router, _) = make()
        let response = call(router, "GET", "/v1/apps/self", token: token)
        #expect(response.status == 200)
        let json = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        #expect(json["id"] as? String == "demo")
    }

    @Test func anAppSetsItsIconAsASymbolOrAPNG() {
        let (router, store) = make()
        #expect(call(router, "PUT", "/v1/apps/self/icon", body: ##"{"symbol":"flame.fill","tint":"#FF9F0A"}"##, token: token).status == 200)
        #expect(store.app("demo")?.icon == ExternalAppIcon(symbol: "flame.fill", tint: "#FF9F0A"))
        #expect(call(router, "PUT", "/v1/apps/self/icon", token: token, headers: ["content-type": "image/png"], data: pngData(side: 32)).status == 200)
        #expect(store.app("demo")?.icon?.png != nil)
        // Renaming (pairing again under the same id) keeps the icon.
        store.register(id: "demo", name: "Renamed")
        #expect(store.app("demo")?.icon?.png != nil)
        #expect(call(router, "DELETE", "/v1/apps/self/icon", token: token).status == 200)
        #expect(store.app("demo")?.icon == nil)
        #expect(call(router, "PUT", "/v1/apps/self/icon", body: "nope", token: token).status == 400)
        #expect(call(router, "PUT", "/v1/apps/self/icon", token: token, headers: ["content-type": "image/png"], data: pngData(side: 65)).status == 422)
        #expect(call(router, "GET", "/v1/apps/self/icon", token: token).status == 405)
        #expect(call(router, "GET", "/v1/apps/self/other", token: token).status == 404)
        #expect(call(router, "GET", "/v1/apps", token: token).status == 404)
    }

    @Test func anAppCanRemoveItself() {
        let (router, store) = make()
        #expect(call(router, "DELETE", "/v1/apps/self", token: token).status == 200)
        #expect(store.apps.isEmpty)
        #expect(call(router, "PUT", "/v1/slots/left", body: #"{"text":"1"}"#, token: token).status == 401)
    }

    private func pngData(side: Int) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}

// MARK: - The real server on a loopback socket

@MainActor
struct ExternalAPIServerTests {
    @Test func answersOverARealSocketOnLoopbackOnly() async throws {
        let suite = "pendant.test.server.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let settings = AppSettings(defaults: defaults)
        let store = ExternalContentStore(defaults: defaults, settings: { settings })
        store.register(id: "demo", name: "Demo")
        let token = UUID().uuidString
        let service = ExternalAPIService()
        let port = try #require(service.start(port: 0, store: store, authenticate: { $0 == token ? "demo" : nil }))
        defer { service.stop() }

        func request(_ method: String, _ path: String, body: String? = nil, token: String? = nil, origin: String? = nil) async throws -> Int {
            var urlRequest = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
            urlRequest.httpMethod = method
            urlRequest.httpBody = body.map { Data($0.utf8) }
            if let token { urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            if let origin { urlRequest.setValue(origin, forHTTPHeaderField: "Origin") }
            let (_, response) = try await URLSession.shared.data(for: urlRequest)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        }

        #expect(try await request("GET", "/v1") == 200)
        #expect(try await request("PUT", "/v1/slots/left", body: #"{"text":"hi"}"#) == 401)
        #expect(try await request("PUT", "/v1/slots/left", body: #"{"text":"hi"}"#, token: token) == 200)
        #expect(store.content("demo", .left)?.text == "hi")
        #expect(try await request("GET", "/v1", origin: "https://evil.example") == 403)
    }

    @Test func aListenerTheSystemDropsComesBack() async throws {
        let server = ExternalAPIServer { _ in .ok() }
        let port = try #require(server.start(port: 0))
        defer { server.stop() }
        server.dropListenerForTesting()
        var answered = false
        for _ in 0..<40 where !answered {
            try await Task.sleep(for: .milliseconds(100))
            guard server.port != nil else { continue }
            answered = (try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/v1")!)) != nil
        }
        #expect(answered)
    }
}
