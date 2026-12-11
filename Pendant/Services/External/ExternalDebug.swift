#if DEBUG
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Test content for the external interface until the real one exists: a made-up app that fills the capsule's halves.
@MainActor
enum ExternalDebug {
    static let appID = "debug"

    /// `remove` deletes the made-up app again (it is saved with the real settings); `text`: a number on the right and a symbol on
    /// the left; `gif`: an animated picture on the left, a progress ring on the right.
    static func fill(_ mode: String) {
        let store = ExternalContentStore.shared
        // remove:<id> revokes one paired app (a test pairing made with a debug build lands in the real settings).
        if mode.hasPrefix("remove:") {
            ExternalAuthority.shared.revoke(String(mode.dropFirst("remove:".count)))
            return
        }
        if mode == "remove" {
            store.unregister(id: appID)
            store.unregister(id: "debug-api")
            return
        }
        store.register(id: appID, name: "測試 App")
        // PENDANT_DEBUG_EXTERNAL_FIRST=1 puts it before everything else, so it is the main island.
        if ProcessInfo.processInfo.environment["PENDANT_DEBUG_EXTERNAL_FIRST"] != nil {
            let settings = AppSettings.shared
            settings.activityPriority.removeAll { $0 == "ext.\(appID)" }
            settings.activityPriority.insert("ext.\(appID)", at: 0)
        }
        switch mode {
        case "gif":
            if case .failure = store.setImage(appID, name: "pet", data: petGIF()) { return }
            store.setContent(appID, .left, ExternalSlotContent(image: "pet"))
            store.setContent(appID, .right, ExternalSlotContent(symbol: "bolt.fill", tint: "#FF9F0A", progress: 0.6))
        case "preview", "preview-spread":
            // Hover previews: PENDANT_DEBUG_HOVER=artwork shows `ex1` (left), =controls `ex2` (right).
            let spread = mode == "preview-spread"
            store.setPreview(appID, id: "ex1", ExternalPreview(items: [
                .init(text: "CPU 72%", symbol: "cpu"), .init(text: "溫度 64°C", symbol: "thermometer.medium", tint: "#FF9F0A"),
            ], align: spread ? "spread" : nil, separator: spread ? nil : "·"))
            store.setPreview(appID, id: "ex2", ExternalPreview(items: [
                .init(text: "記憶體 11.2 GB", symbol: "memorychip"), .init(text: "網路 3.4 MB/s", symbol: "arrow.up.arrow.down"),
            ]))
            store.setContent(appID, .left, ExternalSlotContent(symbol: "cpu", tint: "#30D158", hover: "ex1"))
            store.setContent(appID, .right, ExternalSlotContent(text: "72%", action: "event", hover: "ex2", hoverSymbol: "pause.fill"))
            popUp(appID)
        case "timer", "timer-paused", "timer-hour":
            // A count-up timer on the right half (12:34 running, paused, or past the hour).
            let elapsed: Double = mode == "timer-hour" ? 3715 : 754
            store.setContent(appID, .left, ExternalSlotContent(symbol: "stopwatch", tint: "#FF9F0A"))
            store.setContent(appID, .right, ExternalSlotContent(
                timer: ExternalTimer(elapsed: elapsed, running: mode != "timer-paused", received: Date())))
        case "badge":
            store.setContent(appID, .left, ExternalSlotContent(symbol: "bell.fill", badge: "3"))
            store.setContent(appID, .right, ExternalSlotContent(text: "12:30"))
        default:
            store.setContent(appID, .left, ExternalSlotContent(symbol: "figure.walk", tint: "#30D158"))
            store.setContent(appID, .right, ExternalSlotContent(text: "8,420"))
        }
    }

    /// PENDANT_DEBUG_POPUP=left|middle|right[,long]: two seconds after launch pops up `ex1` (or, with `long`, a preview too wide
    /// for the island) for ten seconds.
    private static func popUp(_ appID: String) {
        guard let value = ProcessInfo.processInfo.environment["PENDANT_DEBUG_POPUP"] else { return }
        let parts = value.split(separator: ",").map(String.init)
        let position = ExternalPopup.Position(rawValue: parts[0]) ?? .middle
        let store = ExternalContentStore.shared
        if parts.contains("long") {
            store.setPreview(appID, id: "ex3", ExternalPreview(items: [
                .init(text: "下載中 歌曲名稱 – 歌手名稱"), .init(text: "剩餘 3 分 12 秒"),
            ], separator: "·"))
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            _ = store.showPreview(appID, id: parts.contains("long") ? "ex3" : "ex1", seconds: 10, position: position)
        }
    }

    /// PENDANT_DEBUG_API=<port>: starts the local server for a made-up app that answers to the token in PENDANT_DEBUG_API_TOKEN
    /// (give it on the command line; it is not stored anywhere). Without a token nothing starts.
    static func startAPI(port: UInt16) {
        guard let token = ProcessInfo.processInfo.environment["PENDANT_DEBUG_API_TOKEN"], !token.isEmpty else {
            NSLog("PENDANT_DEBUG_API needs PENDANT_DEBUG_API_TOKEN")
            return
        }
        // PENDANT_DEBUG_API_NAME: another name (a long tab title in the open capsule).
        let name = ProcessInfo.processInfo.environment["PENDANT_DEBUG_API_NAME"] ?? "測試 API"
        ExternalContentStore.shared.register(id: "debug-api", name: name, scopes: ExternalApp.allScopes)
        let bound = ExternalAPIService.shared.start(
            port: port, authenticate: { presented in presented == token ? "debug-api" : nil },
            pair: { name, scopes in await ExternalAPIController.shared.pairForTesting(name: name, scopes: scopes) },
            openPage: { ExternalAPIController.shared.openPage(appID: $0, pageID: $1) })
        NSLog("External API %@", bound.map { "listening on 127.0.0.1:\($0)" } ?? "could not start")
        // PENDANT_DEBUG_API_EMIT=1: three made-up events, two seconds apart, to watch an event stream without clicking.
        if ProcessInfo.processInfo.environment["PENDANT_DEBUG_API_EMIT"] != nil {
            Task { @MainActor in
                for index in 1...3 {
                    try? await Task.sleep(for: .seconds(2))
                    ExternalContentStore.shared.emitButton("debug-api", page: "demo", id: "test\(index)")
                }
            }
        }
    }

    static func clear() {
        ExternalContentStore.shared.clearAll(appID)
    }

    /// A 16 × 16 pixel creature with two poses, as an animated GIF.
    static func petGIF() -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 2, nil) else { return Data() }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        for legsOut in [false, true] {
            if let frame = petFrame(legsOut: legsOut) {
                CGImageDestinationAddImage(destination, frame, [
                    kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.4],
                ] as CFDictionary)
            }
        }
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    private static func petFrame(legsOut: Bool) -> CGImage? {
        let side = 16
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let body = CGColor(red: 0.85, green: 0.46, blue: 0.34, alpha: 1)
        context.setFillColor(body)
        context.fill(CGRect(x: 3, y: 5, width: 10, height: 7))
        context.fill(CGRect(x: 1, y: 7, width: 14, height: 2))
        context.fill(CGRect(x: legsOut ? 3 : 4, y: 2, width: 1, height: 3))
        context.fill(CGRect(x: legsOut ? 12 : 11, y: 2, width: 1, height: 3))
        context.fill(CGRect(x: 6, y: 2, width: 1, height: 3))
        context.fill(CGRect(x: 9, y: 2, width: 1, height: 3))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 5, y: 9, width: 1, height: 2))
        context.fill(CGRect(x: 10, y: 9, width: 1, height: 2))
        return context.makeImage()
    }
}
#endif
