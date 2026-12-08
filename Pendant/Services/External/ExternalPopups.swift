import AppKit
import SwiftUI

/// A preview an app popped up: which one, and where its text goes when the app is a secondary island.
struct ExternalPopup: Equatable, Sendable {
    enum Position: String, Sendable { case left, middle, right }
    var previewID: String
    var position: Position
}

extension ExternalContentStore {
    /// How long a popped-up preview stays, and the least time between two popups of one app.
    static let popupSeconds: ClosedRange<Double> = 1...10
    static let defaultPopupSeconds = 4.0
    static let popupInterval: TimeInterval = 3
    /// A popup that cannot show (the capsule is open) waits this long at most.
    static let popupQueueLimit: TimeInterval = 30

    enum PopupResult: Equatable {
        /// Up now on the main or a secondary island.
        case shown(ExternalIslandState)
        /// Waits until the capsule is free (closed again, no HUD or card).
        case queued(ExternalIslandState)
        /// The app is not on an island (off, nothing to show, or no room).
        case off(ExternalIslandState)
        case unknownPreview
        case tooSoon(TimeInterval)
    }

    /// Pops a preview up for a few seconds: the main island swells with it like the song line after a track change, a secondary
    /// island takes its text in (at `position`).
    func showPreview(_ appID: String, id: String, seconds: Double, position: ExternalPopup.Position, now: Date = Date()) -> PopupResult {
        guard preview(appID, id) != nil else { return .unknownPreview }
        let state = islandState(of: appID)
        guard state.island == .main || state.island == .secondary else { return .off(state) }
        if let last = lastPopup[appID], now.timeIntervalSince(last) < Self.popupInterval {
            return .tooSoon(Self.popupInterval - now.timeIntervalSince(last))
        }
        lastPopup[appID] = now
        let seconds = min(max(seconds, Self.popupSeconds.lowerBound), Self.popupSeconds.upperBound)
        let popup = ExternalPopup(previewID: id, position: position)
        popupTasks.removeValue(forKey: appID)?.cancel()
        let busy = capsuleBusy()
        popupTasks[appID] = Task { [weak self] in
            if busy {
                let deadline = Date().addingTimeInterval(Self.popupQueueLimit)
                while self?.capsuleBusy() == true, Date() < deadline {
                    try? await Task.sleep(for: .milliseconds(300))
                    if Task.isCancelled { return }
                }
                guard let self, !capsuleBusy() else { return }
            }
            self?.setPopup(appID, popup)
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.setPopup(appID, nil)
        }
        return busy ? .queued(state) : .shown(state)
    }

    private func setPopup(_ appID: String, _ popup: ExternalPopup?) {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let animation = reduce ? AnimationTokens.reduced : (popup == nil ? AnimationTokens.unswell : AnimationTokens.hoverSwell)
        withAnimation(animation) {
            popups[appID] = popup
            bump()
        }
    }

    /// The popped-up text on a secondary island: the items joined into one line (with the separator, a space for `spread`).
    func popupLine(_ appID: String) -> (text: String, position: ExternalPopup.Position)? {
        guard let (popup, preview) = popupPreview(appID) else { return nil }
        let separator = preview.alignment == "spread" ? " " : preview.separatorText
        let gap = separator.trimmingCharacters(in: .whitespaces).isEmpty ? separator : " \(separator) "
        return (preview.items.map(\.text).joined(separator: gap), popup.position)
    }

    /// Width of that text on the island: as wide as it is, up to the app's limit (設定 › 小工具).
    func popupTextWidth(_ appID: String) -> CGFloat {
        guard let line = popupLine(appID) else { return 0 }
        let natural = (line.text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width
        return min(ceil(natural), CGFloat(app(appID)?.previewWidth ?? ExternalApp.defaultPreviewWidth))
    }

    /// The popped-up preview of an app, if any (and if the preview still exists).
    func popupPreview(_ appID: String) -> (popup: ExternalPopup, preview: ExternalPreview)? {
        guard let popup = popups[appID], let preview = preview(appID, popup.previewID) else { return nil }
        return (popup, preview)
    }
}
