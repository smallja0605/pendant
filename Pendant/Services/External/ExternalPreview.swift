import Foundation

/// One line an app shows under its swollen small capsule, like the song and artist under music: 1–3 items in a row.
struct ExternalPreview: Equatable, Codable, Sendable {
    static let maxItems = 3
    static let maxText = 40
    static let maxSeparator = 3
    static let aligns: Set<String> = ["center", "leading", "trailing", "spread"]

    struct Item: Equatable, Codable, Sendable {
        var text: String
        var symbol: String?
        /// An uploaded image (wins over `symbol`).
        var image: String?
        /// The symbol's colour, `#RRGGBB` (the text stays grey like the song line).
        var tint: String?
    }

    var items: [Item]
    /// `center` (default), `leading`, `trailing`, or `spread` (to both ends, like song and artist).
    var align: String?
    /// Between the items (not with `spread`); a space when unset.
    var separator: String?

    var alignment: String { align ?? "center" }
    var separatorText: String { alignment == "spread" ? "" : (separator ?? " ") }

    /// Why a preview is refused (nil: it is fine).
    func problem() -> String? {
        if items.isEmpty || items.count > Self.maxItems { return "A preview has 1 to \(Self.maxItems) items." }
        if items.contains(where: { $0.text.isEmpty || $0.text.count > Self.maxText }) {
            return "Each item needs a text of at most \(Self.maxText) characters."
        }
        if items.contains(where: { $0.tint.map { ExternalSlotContent.rgb($0) == nil } ?? false }) { return "Colours are #RRGGBB." }
        if let align, !Self.aligns.contains(align) { return "align is center, leading, trailing or spread." }
        if let separator, separator.count > Self.maxSeparator { return "The separator is at most \(Self.maxSeparator) characters." }
        return nil
    }
}
