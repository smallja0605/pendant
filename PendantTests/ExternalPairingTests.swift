import Foundation
import Testing
@testable import Pendant

/// Pairing, tokens, scopes and the allowed-sites (CORS) rules of the external interface (E3).
@MainActor
struct ExternalPairingTests {
    private struct Rig {
        let store: ExternalContentStore
        let authority: ExternalAuthority
        let controller: ExternalAPIController
        let settings: AppSettings
        let router: ExternalAPIRouter
        let vault: MemoryTokenVault
        let keeper: MemoryTokenKeeper
        var answer: AnswerBox
    }

    private final class AnswerBox { var allow = true; var asked = 0; var grant: [String]? }

    private func make(allow: Bool = true) -> Rig {
        let defaults = UserDefaults(suiteName: "pendant.test.pair.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        let store = ExternalContentStore(defaults: defaults, settings: { settings })
        let vault = MemoryTokenVault()
        let keeper = MemoryTokenKeeper()
        let authority = ExternalAuthority(store: store, vault: vault, keeper: keeper)
        let box = AnswerBox()
        box.allow = allow
        let controller = ExternalAPIController(settings: { settings }, authority: { authority }, confirm: { _, scopes in
            box.asked += 1
            return box.allow ? (box.grant ?? scopes) : nil
        })
        let router = ExternalAPIRouter(store: store, authenticate: { authority.appID(forToken: $0) },
                                       originAllowed: { controller.originAllowed($0) },
                                       pair: { await controller.pairForTesting(name: $0, scopes: $1) })
        return Rig(store: store, authority: authority, controller: controller, settings: settings, router: router, vault: vault, keeper: keeper, answer: box)
    }

    private func request(_ method: String, _ path: String, body: String = "", token: String? = nil,
                         headers: [String: String] = [:]) -> APIRequest {
        var all = ["host": "127.0.0.1:47017"].merging(headers) { $1 }
        if let token { all["authorization"] = "Bearer \(token)" }
        return APIRequest(method: method, path: path, headers: all, body: Data(body.utf8))
    }

    private func pair(_ rig: Rig, _ body: String = #"{"name":"Demo"}"#) async -> (status: Int, json: [String: Any]) {
        let response = await rig.router.handleAsync(request("POST", "/v1/apps", body: body))
        let json = (try? JSONSerialization.jsonObject(with: response.body) as? [String: Any]) ?? [:]
        return (response.status, json)
    }

    @Test func pairingGivesATokenThatWorks() async {
        let rig = make()
        let result = await pair(rig)
        #expect(result.status == 200)
        let token = result.json["token"] as? String
        #expect(token?.hasPrefix("pnd_") == true)
        let put = rig.router.handle(request("PUT", "/v1/slots/left", body: #"{"text":"hi"}"#, token: token))
        #expect(put.status == 200)
        #expect(rig.store.apps.count == 1)
    }

    @Test func theTokenItselfIsNeverStored() async {
        let rig = make()
        let result = await pair(rig)
        let token = result.json["token"] as? String ?? ""
        let id = result.json["id"] as? String ?? ""
        #expect(rig.vault.fingerprint(for: id) == ExternalAuthority.fingerprint(of: token))
        #expect(rig.vault.fingerprint(for: id) != token)
        let saved = rig.store.apps.map { "\($0)" }.joined()
        #expect(!saved.contains(token))
    }

    @Test func theSettingsCanShowTheTokenUntilTheAppIsRemoved() async {
        let rig = make()
        let result = await pair(rig)
        let id = result.json["id"] as? String ?? ""
        #expect(rig.authority.token(for: id) == result.json["token"] as? String)
        rig.authority.revoke(id)
        #expect(rig.authority.token(for: id) == nil)
    }

    @Test func bothHalvesAreNamedAsTheSmallCapsule() {
        #expect(PairingPrompt.summary(["slot.left", "slot.right"]) == tr("小膠囊"))
        #expect(PairingPrompt.summary(["slot.left"]) == tr("小膠囊左半"))
        #expect(PairingPrompt.summary(["page", "slot.right", "slot.left"]) == tr("小膠囊") + "、" + tr("分頁"))
        #expect(PairingPrompt.summary(["preview"]) == tr("快速預覽"))
    }

    @Test func thePromptListsOnlyWhatWasAskedForAndHalvesAreOneBox() {
        let choices = PairingPrompt.choices(for: ["preview", "slot.right", "slot.left"])
        #expect(choices.map(\.scopes) == [["slot.left", "slot.right"], ["preview"]])
        #expect(PairingPrompt.granted(choices, ticked: [false, true]) == ["preview"])
        #expect(PairingPrompt.choices(for: ["page"]).count == 1)
    }

    @Test func takingAPermissionAwayClearsWhatItShowed() {
        let rig = make()
        rig.store.register(id: "a", name: "A", scopes: ExternalApp.allScopes)
        rig.store.setContent("a", .left, ExternalSlotContent(text: "1"))
        rig.store.setContent("a", .right, ExternalSlotContent(text: "2"))
        rig.store.setScopes("a", ["slot.right", "page"])
        #expect(rig.store.content("a", .left) == nil)
        #expect(rig.store.content("a", .right)?.text == "2")
        #expect(rig.store.app("a")?.scopes == ["slot.right", "page"])
    }

    @Test func anAppGetsOnlyWhatTheUserTicked() async {
        let rig = make()
        rig.answer.grant = ["page"]
        let result = await pair(rig, #"{"name":"Demo","scopes":["slot.left","slot.right","page"]}"#)
        #expect(result.status == 200)
        #expect(result.json["scopes"] as? [String] == ["page"])
        let token = result.json["token"] as? String
        #expect(rig.router.handle(request("PUT", "/v1/slots/left", body: #"{"text":"hi"}"#, token: token)).status == 403)
    }

    @Test func aRefusedPairingCreatesNothingAndWaitsBeforeAsking() async {
        let rig = make(allow: false)
        #expect(await pair(rig).status == 403)
        #expect(rig.store.apps.isEmpty)
        rig.answer.allow = true
        #expect(await pair(rig).status == 403) // inside the cool-down: not even asked
        #expect(rig.answer.asked == 1)
    }

    @Test func revokingEndsTheTokenAtOnce() async {
        let rig = make()
        let result = await pair(rig)
        let token = result.json["token"] as? String
        rig.authority.revoke(result.json["id"] as? String ?? "")
        #expect(rig.router.handle(request("PUT", "/v1/slots/left", body: #"{"text":"x"}"#, token: token)).status == 401)
        #expect(rig.store.apps.isEmpty)
        #expect(rig.vault.fingerprint(for: result.json["id"] as? String ?? "") == nil)
    }

    @Test func removingTheAppThroughTheApiEndsTheTokenToo() async {
        let rig = make()
        let token = await pair(rig).json["token"] as? String
        #expect(rig.router.handle(request("DELETE", "/v1/apps/self", token: token)).status == 200)
        #expect(rig.router.handle(request("PUT", "/v1/slots/left", body: #"{"text":"x"}"#, token: token)).status == 401)
    }

    @Test func aWebPageCannotPair() async {
        let rig = make()
        _ = rig.controller.allow(site: "https://ha.example.com")
        let response = await rig.router.handleAsync(request("POST", "/v1/apps", body: #"{"name":"x"}"#,
                                                            headers: ["origin": "https://ha.example.com"]))
        #expect(response.status == 403)
        #expect(rig.answer.asked == 0)
    }

    @Test func badPairingBodiesAreRefusedWithoutAsking() async {
        let rig = make()
        #expect(await pair(rig, "nope").status == 400)
        #expect(await pair(rig, #"{"name":"  "}"#).status == 400)
        #expect(await pair(rig, #"{"name":"x","scopes":["root"]}"#).status == 400)
        #expect(await pair(rig, #"{"name":"x","scopes":[]}"#).status == 400)
        #expect(rig.answer.asked == 0)
    }

    @Test func scopesFromANewerVersionAreLeftOutNotRefused() async {
        let rig = make()
        let answer = await pair(rig, #"{"name":"Newer","scopes":["slot.left","page","someday.feature"]}"#)
        #expect(answer.status == 200)
        #expect(rig.answer.asked == 1)
        #expect(answer.json["scopes"] as? [String] == ["page", "slot.left"])
    }

    @Test func scopesLimitWhatAnAppMayTouch() async {
        let rig = make()
        let token = await pair(rig, #"{"name":"Left only","scopes":["slot.left"]}"#).json["token"] as? String
        #expect(rig.router.handle(request("PUT", "/v1/slots/left", body: #"{"text":"a"}"#, token: token)).status == 200)
        #expect(rig.router.handle(request("PUT", "/v1/slots/right", body: #"{"text":"a"}"#, token: token)).status == 403)
    }

    @Test func namesAreCleaned() {
        #expect(ExternalAPIRouter.cleanName("  Home\nAssistant\u{7} ") == "HomeAssistant")
        #expect(ExternalAPIRouter.cleanName(String(repeating: "a", count: 80)).count == 32)
    }

    // MARK: Allowed sites

    @Test func originsAreNormalisedAndMatchedExactly() {
        let rig = make()
        #expect(rig.controller.allow(site: "HTTPS://HA.Example.com/dashboard"))
        #expect(rig.settings.externalAllowedOrigins == ["https://ha.example.com"])
        #expect(rig.controller.originAllowed("https://ha.example.com"))
        #expect(!rig.controller.originAllowed("https://ha.example.com:8123"))
        #expect(!rig.controller.originAllowed("https://evil.example.com"))
        #expect(!rig.controller.originAllowed("null"))
        #expect(!rig.controller.allow(site: "ftp://x"))
    }

    @Test func anAllowedPageGetsCORSHeadersAndOthersAreBlocked() async {
        let rig = make()
        let token = await pair(rig).json["token"] as? String
        _ = rig.controller.allow(site: "https://ha.example.com")
        let ok = rig.router.handle(request("PUT", "/v1/slots/left", body: #"{"text":"a"}"#, token: token,
                                           headers: ["origin": "https://ha.example.com"]))
        #expect(ok.status == 200)
        #expect(ok.extraHeaders["Access-Control-Allow-Origin"] == "https://ha.example.com")
        let blocked = rig.router.handle(request("PUT", "/v1/slots/left", body: #"{"text":"a"}"#, token: token,
                                                headers: ["origin": "https://evil.example.com"]))
        #expect(blocked.status == 403)
        #expect(blocked.extraHeaders["Access-Control-Allow-Origin"] == nil)
    }

    @Test func preflightAnswersForAllowedSitesOnly() {
        let rig = make()
        _ = rig.controller.allow(site: "https://ha.example.com")
        let headers = ["origin": "https://ha.example.com", "access-control-request-private-network": "true"]
        let preflight = rig.router.handle(request("OPTIONS", "/v1/slots/left", headers: headers))
        #expect(preflight.status == 204)
        #expect(preflight.extraHeaders["Access-Control-Allow-Private-Network"] == "true")
        #expect(preflight.extraHeaders["Access-Control-Allow-Headers"]?.contains("Authorization") == true)
        #expect(rig.router.handle(request("OPTIONS", "/v1/slots/left", headers: ["origin": "https://evil.example.com"])).status == 403)
    }
}
