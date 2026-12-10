import Foundation

/// Where an external app can put something on the small capsule: its left and its right half (the cover / waveform places).
enum ExternalSlot: String, CaseIterable, Codable, Sendable { case left, right }

/// What one half shows. Every field is optional; an empty value shows nothing.
struct ExternalSlotContent: Equatable, Codable, Sendable {
    static let maxText = 12
    static let maxBadge = 3

    var text: String?
    /// SF Symbol name.
    var symbol: String?
    /// Name of an uploaded image (wins over `symbol`).
    var image: String?
    /// `#RRGGBB`.
    var tint: String?
    /// 0…1: a ring around the icon.
    var progress: Double?
    var badge: String?
    /// Seconds after which the content is removed again (nil: stays).
    var ttl: Double?
    /// What a click on this half does: `open-page` (the app's page), `event` (tell the app), `none`. Unset: opens the capsule.
    var action: String?
    /// The preview (`PUT /v1/previews/{id}`) shown under the swollen capsule while the pointer is over this half.
    var hover: String?
    /// While the pointer is over this half its content fades into this SF Symbol (like music's play / pause); a click still does
    /// what `action` says.
    var hoverSymbol: String?
    /// The colour of `hoverSymbol`, `#RRGGBB` (white when unset).
    var hoverTint: String?
    /// A count-up timer Pendant keeps running by itself (takes the place of `text`).
    var timer: ExternalTimer?
    static let actions: Set<String> = ["open-page", "event", "none"]

    /// The same content with the limits applied (texts cut, progress clamped, junk colours dropped).
    var sanitized: ExternalSlotContent {
        var copy = self
        copy.text = text.map { String($0.prefix(Self.maxText)) }.flatMap { $0.isEmpty ? nil : $0 }
        copy.badge = badge.map { String($0.prefix(Self.maxBadge)) }.flatMap { $0.isEmpty ? nil : $0 }
        copy.progress = progress.map { min(max($0, 0), 1) }
        if let tint, Self.rgb(tint) == nil { copy.tint = nil }
        if let ttl, ttl <= 0 { copy.ttl = nil }
        if let action, !Self.actions.contains(action) { copy.action = nil }
        if let hover, hover.isEmpty || hover.count > 64 { copy.hover = nil }
        if let hoverSymbol, hoverSymbol.isEmpty || hoverSymbol.count > 100 { copy.hoverSymbol = nil }
        if let hoverTint, Self.rgb(hoverTint) == nil { copy.hoverTint = nil }
        if let timer {
            copy.timer = timer.sanitized
            copy.text = nil
        }
        return copy
    }

    var isEmpty: Bool { text == nil && symbol == nil && image == nil && progress == nil && badge == nil && timer == nil }

    struct RGB: Equatable, Sendable { var red: Double, green: Double, blue: Double }

    /// `#RRGGBB` (the `#` is optional) as 0…1 components.
    static func rgb(_ hex: String) -> RGB? {
        var digits = hex
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return RGB(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

/// A count-up timer: the app says where it stands when it starts, pauses, goes on or stops, and Pendant counts in between.
struct ExternalTimer: Equatable, Codable, Sendable {
    static let maxElapsed = 359_999.0   // 99:59:59

    /// Seconds already counted when the app sent it.
    var elapsed: Double
    /// Counting (default) or held still.
    var running: Bool?
    /// When Pendant got it (set on arrival, not sent by the app): a running timer counts from here.
    var received: Date?

    private enum CodingKeys: String, CodingKey { case elapsed, running }

    var isRunning: Bool { running ?? true }

    var sanitized: ExternalTimer {
        var copy = self
        copy.elapsed = elapsed.isFinite ? min(max(elapsed, 0), Self.maxElapsed) : 0
        return copy
    }

    /// Whole seconds to show at `now`.
    func seconds(at now: Date) -> Int {
        let counted = isRunning ? elapsed + max(now.timeIntervalSince(received ?? now), 0) : elapsed
        return Int(min(counted, Self.maxElapsed))
    }

    /// `m:ss` under an hour, `h:mm:ss` from an hour on.
    static func text(_ seconds: Int) -> String {
        let hours = seconds / 3600, minutes = seconds % 3600 / 60, rest = seconds % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}

/// An app that was let in. `id` is stable (it is part of the activity id and of the saved order).
struct ExternalApp: Equatable, Codable, Identifiable, Sendable {
    var id: String
    var name: String
    /// What the app may touch: `slot.left`, `slot.right`, `page`, `preview` (pop its preview up by itself).
    /// nil (apps saved before pairing existed): both halves.
    var scopes: [String]?
    /// What the settings show next to the name (nil: a generic symbol on blue).
    var icon: ExternalAppIcon?
    /// 設定 › 小工具: the widest a popped-up preview's text gets on a secondary island, and whether longer text scrolls.
    var previewMaxWidth: Double?
    var previewScrolls: Bool?

    static let defaultPreviewWidth = 160.0
    static let previewWidthRange = 60.0...300.0
    var previewWidth: Double { previewMaxWidth ?? Self.defaultPreviewWidth }
    var previewScrollsOn: Bool { previewScrolls ?? true }

    static let allScopes = ["slot.left", "slot.right", "page", "preview"]
    static let defaultScopes = ["slot.left", "slot.right"]

    init(id: String, name: String, scopes: [String]? = nil, icon: ExternalAppIcon? = nil) {
        self.id = id
        self.name = name
        self.scopes = scopes
        self.icon = icon
    }

    func allows(_ scope: String) -> Bool { (scopes ?? Self.defaultScopes).contains(scope) }

    var activityID: String { ExternalActivity.prefix + id }
}

/// An app's icon: an SF Symbol on a colour, or a small PNG (which wins). Saved with the app, so it stays after a restart.
struct ExternalAppIcon: Equatable, Codable, Sendable {
    static let defaultSymbol = "square.grid.2x2"
    /// A PNG icon is kept in the settings, so it stays small.
    static let maxPNGBytes = 64 * 1024

    var symbol: String?
    /// The tile's colour, `#RRGGBB` (nil: blue).
    var tint: String?
    var png: Data?

    /// The same icon with junk dropped (an unreadable colour, an empty symbol).
    var sanitized: ExternalAppIcon {
        var copy = self
        if let tint, ExternalSlotContent.rgb(tint) == nil { copy.tint = nil }
        if let symbol, symbol.trimmingCharacters(in: .whitespaces).isEmpty || symbol.count > 100 { copy.symbol = nil }
        return copy
    }
}

enum ExternalActivity {
    static let prefix = "ext."
    static func appID(of activityID: String) -> String? {
        activityID.hasPrefix(prefix) ? String(activityID.dropFirst(prefix.count)) : nil
    }
}
