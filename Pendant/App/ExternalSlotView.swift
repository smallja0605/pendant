import AppKit
import SwiftUI

/// Sizes and looks shared by the external content's places (the capsule's halves, the island pill).
enum ExternalSlotLook {
    static let fallbackSymbol = "square.grid.2x2"
    static let iconSide: CGFloat = 16
    static let textPoint: CGFloat = 13

    @MainActor
    static func islandSymbol(app: ExternalApp, store: ExternalContentStore) -> String {
        ExternalSlot.allCases.lazy.compactMap { store.content(app.id, $0)?.symbol }.first ?? fallbackSymbol
    }

    /// Width of the pill: both halves side by side, with the usual side padding.
    @MainActor
    static func islandWidth(app: ExternalApp, store: ExternalContentStore) -> CGFloat {
        let items = ExternalSlot.allCases.compactMap { store.content(app.id, $0) }.map { itemWidth($0, appID: app.id) }
        let inner = items.reduce(0, +) + CGFloat(max(items.count - 1, 0)) * 6
        return min(max(ActivityCenter.sidePadding + inner, 44), 120)
    }

    /// How much wider than the standard wing the small capsule has to be on each side for the widest half of this app (the timer
    /// widens it the same way for its digits). Zero while the content fits.
    @MainActor
    static func extraWing(appID: String, standardWing: CGFloat) -> CGFloat {
        let need = ExternalSlot.allCases.compactMap { ExternalContentStore.shared.content(appID, $0) }
            .map { itemWidth($0, appID: appID, icon: wingIcon) + 2 * Tuning.shared.iconMargin }.max() ?? 0
        return min(max(need - standardWing, 0), maxExtraWing)
    }

    static let wingIcon: CGFloat = 18
    static let maxExtraWing: CGFloat = 60

    /// The widest a picture gets, in icon heights.
    static let maxImageAspect: CGFloat = 2

    /// Point size of a half's text and timer in a row of height `side`.
    static func textSize(side: CGFloat) -> CGFloat { min(side * 0.72, 14) }

    /// A picture is as high as the text next to it and keeps its shape (up to twice as wide as high). Nil for a symbol, and for
    /// a picture inside a progress ring (that stays a square icon).
    @MainActor
    static func pictureSize(_ content: ExternalSlotContent, appID: String, side: CGFloat) -> CGSize? {
        guard content.progress == nil, let name = content.image,
              let image = ExternalContentStore.shared.image(appID, name) else { return nil }
        let height = textSize(side: side)
        return CGSize(width: height * min(image.aspect, maxImageAspect), height: height)
    }

    /// Width of a half's icon in a row of height `side`: a symbol is square, a picture as `pictureSize` says.
    @MainActor
    static func iconWidth(_ content: ExternalSlotContent, appID: String, side: CGFloat) -> CGFloat {
        pictureSize(content, appID: appID, side: side)?.width ?? side
    }

    @MainActor
    private static func itemWidth(_ content: ExternalSlotContent, appID: String, icon side: CGFloat = iconSide) -> CGFloat {
        let icon: CGFloat = content.image != nil || content.symbol != nil ? iconWidth(content, appID: appID, side: side) : 0
        let shown = content.timer.map { ExternalSlotLook.timerTemplate($0) } ?? content.text
        let text = shown.map { CGFloat($0.count) * (textPoint * 0.62) } ?? 0
        return icon + (icon > 0 && text > 0 ? 4 : 0) + text
    }

    /// The widest the timer gets before its next width change (the hour): `00:00` or `00:00:00`.
    static func timerTemplate(_ timer: ExternalTimer, now: Date = Date()) -> String {
        timer.seconds(at: now) >= 3600 ? "00:00:00" : "00:00"
    }

    static func color(_ hex: String?) -> Color {
        guard let hex, let rgb = ExternalSlotContent.rgb(hex) else { return .white }
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}

/// One half of the small capsule (or one half of an island pill) with what the app put there: a picture or symbol (with a progress
/// ring and a badge) and / or a short text.
struct ExternalSlotView: View {
    let appID: String
    let slot: ExternalSlot
    /// Height of the icon; the text is sized from it.
    let side: CGFloat
    private let store = ExternalContentStore.shared

    var body: some View {
        if let content = store.content(appID, slot) {
            HStack(spacing: 4) {
                if content.image != nil || content.symbol != nil {
                    icon(content)
                }
                if let timer = content.timer {
                    ExternalTimerText(timer: timer, size: ExternalSlotLook.textSize(side: side), tint: ExternalSlotLook.color(content.tint))
                } else if let text = content.text {
                    Text(text)
                        .font(.system(size: ExternalSlotLook.textSize(side: side), weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(ExternalSlotLook.color(content.tint))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .fixedSize()
                }
            }
            .frame(height: side)
            .accessibilityHidden(true)
        }
    }

    private func icon(_ content: ExternalSlotContent) -> some View {
        let tint = ExternalSlotLook.color(content.tint)
        return ZStack {
            if let progress = content.progress {
                Circle().stroke(tint.opacity(0.25), lineWidth: 2)
                Circle().trim(from: 0, to: progress).stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            if let picture = ExternalSlotLook.pictureSize(content, appID: appID, side: side) {
                glyph(content, tint: tint).frame(width: picture.width, height: picture.height)
            } else {
                glyph(content, tint: tint)
                    .padding(content.progress == nil ? 0 : side * 0.18)
            }
        }
        .frame(width: ExternalSlotLook.iconWidth(content, appID: appID, side: side), height: side)
        .overlay(alignment: .topTrailing) {
            if let badge = content.badge {
                Text(badge)
                    .font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 3).frame(minWidth: 11, minHeight: 11)
                    .background(Capsule().fill(Color.red))
                    .offset(x: 4, y: -3)
            }
        }
    }

    @ViewBuilder private func glyph(_ content: ExternalSlotContent, tint: Color) -> some View {
        if let name = content.image, let image = store.image(appID, name) {
            ExternalImageView(image: image)
        } else if let symbol = content.symbol {
            Image(systemName: symbol).font(.system(size: side * 0.6, weight: .semibold)).foregroundStyle(tint)
        }
    }
}

/// An uploaded picture, animated when it is: the frame is picked from the clock (no timer of its own while it is a still picture),
/// drawn without smoothing so pixel art stays sharp.
struct ExternalImageView: View {
    let image: ExternalImage

    var body: some View {
        if image.isAnimated {
            TimelineView(.animation) { context in
                frame(image.frame(at: context.date.timeIntervalSinceReferenceDate))
            }
        } else {
            frame(image.frames[0])
        }
    }

    private func frame(_ cgImage: CGImage) -> some View {
        Image(decorative: cgImage, scale: 1)
            .interpolation(.none)
            .resizable()
            .scaledToFit()
    }
}

/// The content of a secondary island for an external app: its halves side by side.
struct ExternalIslandContent: View {
    let appID: String

    var body: some View {
        let line = ExternalContentStore.shared.popupLine(appID)
        HStack(spacing: 6) {
            if let line, line.position == .left { popup(line.text) }
            ExternalSlotView(appID: appID, slot: .left, side: ExternalSlotLook.iconSide)
            if let line, line.position == .middle { popup(line.text) }
            ExternalSlotView(appID: appID, slot: .right, side: ExternalSlotLook.iconSide)
            if let line, line.position == .right { popup(line.text) }
        }
    }

    private func popup(_ text: String) -> some View {
        ExternalPopupText(appID: appID, text: text)
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }
}

/// A half of the main island that turns into the app's `hoverSymbol` while the pointer is over it (a plain crossfade, like
/// music's waveform and play / pause). Without a `hoverSymbol` the half stays as it is.
struct ExternalHoverSwap<Content: View>: View {
    let appID: String
    let slot: ExternalSlot
    let hovering: Bool
    @ViewBuilder let content: Content

    /// The pointer is over the icon itself. The half's region (`hovering`) is wider than the icon (it runs to the notch),
    /// so on its own it would keep the symbol up while the pointer rests beside the icon.
    @State private var overIcon = false

    var body: some View {
        let symbol = ExternalContentStore.shared.content(appID, slot)?.hoverSymbol
        let swapped = hovering && overIcon && symbol != nil
        ZStack {
            content.opacity(swapped ? 0 : 1)
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(ExternalSlotLook.color(ExternalContentStore.shared.content(appID, slot)?.hoverTint))
                    .opacity(swapped ? 1 : 0)
            }
        }
        .padding(3)
        .contentShape(Rectangle())
        .onActiveHover { location in
            let inside = location != nil
            guard inside != overIcon else { return }
            let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(reduce ? AnimationTokens.reduced : .easeOut(duration: 0.15)) { overIcon = inside }
        }
        .padding(-3)
    }
}

/// An app's count-up timer: Pendant counts every second by itself, each change rolling like its own timer's digits;
/// held still (paused or stopped) it dims.
struct ExternalTimerText: View {
    let timer: ExternalTimer
    let size: CGFloat
    let tint: Color

    var body: some View {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        TimelineView(.periodic(from: timer.received ?? Date(), by: 1)) { context in
            let seconds = timer.seconds(at: context.date)
            Text(ExternalTimer.text(seconds))
                .font(.system(size: size, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(reduce ? nil : .snappy(duration: 0.3), value: seconds)
                .geometryGroup() // the swell moves it as a whole; the tick animates only the digits
                .foregroundStyle(tint)
                .opacity(timer.isRunning ? 1 : 0.5)
                .lineLimit(1)
                .fixedSize()
        }
    }
}
