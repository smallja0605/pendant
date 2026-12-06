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
        return copy
    }

    var isEmpty: Bool { text == nil && symbol == nil && image == nil && progress == nil && badge == nil }

    struct RGB: Equatable, Sendable { var red: Double, green: Double, blue: Double }

    /// `#RRGGBB` (the `#` is optional) as 0…1 components.
    static func rgb(_ hex: String) -> RGB? {
        var digits = hex
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return RGB(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

/// An app that was let in. `id` is stable (it is part of the activity id and of the saved order).
struct ExternalApp: Equatable, Codable, Identifiable, Sendable {
    var id: String
    var name: String
    /// What the app may touch: `slot.left`, `slot.right`, `page`. nil (apps saved before pairing existed): both halves.
    var scopes: [String]?

    static let allScopes = ["slot.left", "slot.right", "page"]
    static let defaultScopes = ["slot.left", "slot.right"]

    init(id: String, name: String, scopes: [String]? = nil) {
        self.id = id
        self.name = name
        self.scopes = scopes
    }

    func allows(_ scope: String) -> Bool { (scopes ?? Self.defaultScopes).contains(scope) }

    var activityID: String { ExternalActivity.prefix + id }
}

enum ExternalActivity {
    static let prefix = "ext."
    static func appID(of activityID: String) -> String? {
        activityID.hasPrefix(prefix) ? String(activityID.dropFirst(prefix.count)) : nil
    }
}
