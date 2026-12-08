import AppKit
import SwiftUI

/// A popped-up preview inserted into an external app's secondary island: one line of text, as wide as
/// `ExternalContentStore.popupTextWidth` allows; longer text scrolls (if the app's setting says so) or is cut off.
struct ExternalPopupText: View {
    let appID: String
    let text: String

    var body: some View {
        let store = ExternalContentStore.shared
        let width = store.popupTextWidth(appID)
        let scrolls = store.app(appID)?.previewScrollsOn ?? true
        let natural = ceil((text as NSString).size(withAttributes: [.font: Self.font]).width)
        Group {
            if scrolls && natural > width + 0.5 {
                MarqueeText(text: text, textWidth: natural, width: width)
            } else {
                label.lineLimit(1).truncationMode(.tail).frame(width: width)
            }
        }
        .frame(width: width, height: 16)
        .clipped()
    }

    private var label: some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
    }

    static let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
}

/// Text that scrolls left in a loop: a pause at the start, then a steady crawl to a second copy, then again.
private struct MarqueeText: View {
    let text: String
    let textWidth: CGFloat
    let width: CGFloat

    private static let gap: CGFloat = 28
    private static let speed: CGFloat = 30   // pt per second
    private static let pause: Double = 1.2

    var body: some View {
        let distance = textWidth + Self.gap
        let cycle = Self.pause + Double(distance / Self.speed)
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        TimelineView(.animation(paused: reduce)) { context in
            let time = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
            let offset = reduce ? 0 : -CGFloat(max(0, time - Self.pause)) * Self.speed
            HStack(spacing: Self.gap) {
                copy
                copy
            }
            .fixedSize()
            .offset(x: offset)
            .frame(width: width, alignment: .leading)
        }
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                   .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
    }

    private var copy: some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.85)).fixedSize()
    }
}
