import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Pendant

@MainActor
struct ExternalContentTests {
    private func makeStore() -> (ExternalContentStore, AppSettings) {
        let suite = "pendant.test.external.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = AppSettings(defaults: defaults)
        return (ExternalContentStore(defaults: defaults, settings: { settings }), settings)
    }

    // MARK: Content

    @Test func contentIsCutAndClamped() {
        let content = ExternalSlotContent(text: "0123456789ABCDEF", tint: "nonsense", progress: 3, badge: "12345", ttl: -1).sanitized
        #expect(content.text == "0123456789AB")
        #expect(content.badge == "123")
        #expect(content.progress == 1)
        #expect(content.tint == nil)
        #expect(content.ttl == nil)
    }

    @Test func hexColours() {
        #expect(ExternalSlotContent.rgb("#FF8000")?.green == 128.0 / 255)
        #expect(ExternalSlotContent.rgb("00FF00")?.green == 1)
        #expect(ExternalSlotContent.rgb("#FFF") == nil)
        #expect(ExternalSlotContent.rgb("#GGGGGG") == nil)
    }

    @Test func emptyContentClearsTheHalf() {
        let (store, _) = makeStore()
        store.register(id: "a", name: "A")
        store.setContent("a", .left, ExternalSlotContent(text: "1"))
        #expect(store.isLive("a"))
        store.setContent("a", .left, ExternalSlotContent())
        #expect(!store.isLive("a"))
    }

    // MARK: Apps and order

    @Test func registeringAddsToTheActivityOrderAndUnregisteringRemovesEverything() {
        let (store, settings) = makeStore()
        store.register(id: "a", name: "A")
        #expect(settings.activityPriority.last == "ext.a")
        settings.setActivityRole("ext.a", .secondaryOnly)
        store.setContent("a", .right, ExternalSlotContent(text: "1"))
        store.unregister(id: "a")
        #expect(!settings.activityPriority.contains("ext.a"))
        #expect(settings.activityRole("ext.a") == .anyIsland)
        #expect(!store.isLive("a"))
        #expect(store.apps.isEmpty)
    }

    @Test func contentOfAnUnknownAppIsRefused() {
        let (store, _) = makeStore()
        #expect(!store.setContent("nobody", .left, ExternalSlotContent(text: "1")))
    }

    @Test func appsSurviveARestartButContentDoesNot() {
        let suite = "pendant.test.external.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let settings = AppSettings(defaults: defaults)
        let first = ExternalContentStore(defaults: defaults, settings: { settings })
        first.register(id: "a", name: "A")
        first.setContent("a", .left, ExternalSlotContent(text: "1"))
        let second = ExternalContentStore(defaults: defaults, settings: { settings })
        #expect(second.apps.map(\.id) == ["a"])
        #expect(!second.isLive("a"))
    }

    @Test func externalAppsTakePartInTheIslandOrder() {
        let (store, settings) = makeStore()
        store.register(id: "a", name: "A")
        settings.activityPriority = ["ext.a", "media", "timer", "stopwatch", "reminders", "shelf"]
        let live = [
            "media": LiveActivity(id: "media", moduleID: "media", symbolName: "music.note"),
            "ext.a": LiveActivity(id: "ext.a", moduleID: "external", symbolName: "square.grid.2x2"),
        ]
        let ordered = ActivityOrdering.arrange(live, settings: settings)
        #expect(ordered.map(\.id) == ["ext.a", "media"])
        #expect(ordered.first?.kind == .external)
        #expect(ExternalActivity.appID(of: "ext.a") == "a")
        #expect(ExternalActivity.appID(of: "media") == nil)
    }

    // MARK: Expiry

    @Test func contentExpiresAfterItsTTL() {
        let (store, _) = makeStore()
        store.register(id: "a", name: "A")
        let start = Date()
        store.setContent("a", .left, ExternalSlotContent(text: "x", ttl: 10), now: start)
        store.setContent("a", .right, ExternalSlotContent(text: "y"), now: start)
        #expect(!store.sweep(now: start.addingTimeInterval(5)))
        #expect(store.sweep(now: start.addingTimeInterval(11)))
        #expect(store.content("a", .left) == nil)
        #expect(store.content("a", .right) != nil)
    }

    // MARK: Images

    private func failure<Value>(_ result: Result<Value, ExternalImage.Failure>) -> ExternalImage.Failure? {
        if case let .failure(failure) = result { failure } else { nil }
    }

    private func gif(frames: Int, side: Int) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil)!
        for index in 0..<frames {
            let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(CGColor(red: index % 2 == 0 ? 1 : 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            CGImageDestinationAddImage(destination, context.makeImage()!, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.5],
            ] as CFDictionary)
        }
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    @Test func animatedGifKeepsItsFramesAndTiming() throws {
        let image = try ExternalImage.decode(gif(frames: 2, side: 8)).get()
        #expect(image.frames.count == 2)
        #expect(image.isAnimated)
        #expect(abs(image.totalDuration - 1) < 0.001)
        #expect(image.frame(at: 0.6).width == 8)
    }

    @Test func imagesAboveTheLimitsAreRefused() {
        #expect(failure(ExternalImage.decode(gif(frames: 1, side: 65))) == .tooBig(side: 65))
        #expect(failure(ExternalImage.decode(Data(repeating: 0, count: ExternalImage.maxBytes + 1))) == .tooLarge)
        #expect(failure(ExternalImage.decode(Data("not an image".utf8))) == .notAnImage)
    }

    @Test func uploadedImagesBelongToTheirApp() {
        let (store, _) = makeStore()
        store.register(id: "a", name: "A")
        #expect(failure(store.setImage("a", name: "pet", data: gif(frames: 1, side: 16))) == nil)
        #expect(store.image("a", "pet") != nil)
        #expect(failure(store.setImage("nobody", name: "pet", data: gif(frames: 1, side: 16))) != nil)
        store.unregister(id: "a")
        #expect(store.image("a", "pet") == nil)
    }
}
