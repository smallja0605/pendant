import Foundation

/// One element of a page: a declarative tree that Pendant draws itself (no code or web content from the app is run).
/// Every field except `type` is optional; which ones matter depends on the type.
struct PageNode: Equatable, Codable, Sendable {
    static let types: Set<String> = ["vstack", "hstack", "text", "symbol", "progress", "button", "list", "spacer", "divider"]
    static let textStyles: Set<String> = ["title", "headline", "body", "caption"]

    var type: String
    var children: [PageNode]?
    /// text: the words; button: its label is `label`.
    var text: String?
    /// text: title, headline, body, caption.
    var style: String?
    /// symbol, button: an SF Symbol name.
    var symbol: String?
    /// `#RRGGBB`.
    var tint: String?
    /// progress: 0…1.
    var value: Double?
    /// button: what the event carries back to the app.
    var id: String?
    var label: String?
    var items: [PageListItem]?
    var spacing: Double?
}

struct PageListItem: Equatable, Codable, Sendable {
    var text: String
    var detail: String?
    var symbol: String?
}

/// A page of an app: a title, an icon for its tab, a width in cells and the tree.
struct ExternalPage: Equatable, Codable, Sendable {
    static let maxDepth = 6
    static let maxNodes = 120
    static let maxChildren = 30
    static let maxItems = 50
    static let maxText = 200
    static let widthRange = 3...10
    static let defaultWidth = 5

    var title: String
    var symbol: String?
    var width: Int?
    var body: PageNode

    var cells: Int { min(max(width ?? Self.defaultWidth, Self.widthRange.lowerBound), Self.widthRange.upperBound) }

    /// Why a page is refused (nil: it is fine).
    func problem() -> String? {
        if title.trimmingCharacters(in: .whitespaces).isEmpty { return "The page needs a title." }
        var count = 0
        return Self.check(body, depth: 1, count: &count)
    }

    // swiftlint:disable:next cyclomatic_complexity
    private static func check(_ node: PageNode, depth: Int, count: inout Int) -> String? {
        count += 1
        if depth > maxDepth { return "Pages nest at most \(maxDepth) levels." }
        if count > maxNodes { return "A page has at most \(maxNodes) elements." }
        guard PageNode.types.contains(node.type) else { return "Unknown element type “\(node.type.prefix(20))”." }
        if (node.text?.count ?? 0) > maxText || (node.label?.count ?? 0) > maxText { return "Text is limited to \(maxText) characters." }
        if let style = node.style, !PageNode.textStyles.contains(style) { return "Text style is title, headline, body or caption." }
        if let tint = node.tint, ExternalSlotContent.rgb(tint) == nil { return "Colours are #RRGGBB." }
        if node.type == "button", node.id?.isEmpty != false { return "A button needs an id." }
        if let items = node.items {
            if items.count > maxItems { return "A list has at most \(maxItems) rows." }
            if items.contains(where: { $0.text.count > maxText || ($0.detail?.count ?? 0) > maxText }) {
                return "Text is limited to \(maxText) characters."
            }
        }
        guard let children = node.children else { return nil }
        if children.count > maxChildren { return "A stack has at most \(maxChildren) children." }
        for child in children {
            if let problem = check(child, depth: depth + 1, count: &count) { return problem }
        }
        return nil
    }
}

/// What happened that the app should hear about: a button was pressed on one of its pages, or one of its capsule halves was tapped.
struct ExternalEvent: Equatable, Sendable {
    var number: Int
    var appID: String
    /// `button`, `tap` or `island`.
    var type: String
    /// button: the page and the button's id.
    var page: String?
    var button: String?
    /// tap: `left` or `right`.
    var slot: String?
    /// island: where the app is now (`main`, `secondary`, `waiting`, `none`, `off`) and, for a secondary island, its side.
    var island: String?
    var side: String?
    var time: Date

    var json: [String: Any] {
        var result: [String: Any] = ["id": number, "type": type, "time": ISO8601DateFormatter().string(from: time)]
        if let page { result["page"] = page }
        if let button { result["button"] = button }
        if let slot { result["slot"] = slot }
        if let island { result["island"] = island }
        if let side { result["side"] = side }
        return result
    }

    /// The event as a Server-Sent Events message.
    var sse: Data {
        let data = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data("{}".utf8)
        let body = String(data: data, encoding: .utf8) ?? "{}"
        return Data("id: \(number)\nevent: \(type)\ndata: \(body)\n\n".utf8)
    }
}

/// The last events per app. An app reads them with `GET /v1/events?after=<number>` or follows them live (Server-Sent Events).
struct ExternalEventLog {
    static let capacity = 100
    private var events: [String: [ExternalEvent]] = [:]
    private var counter = 0

    @discardableResult
    mutating func append(appID: String, type: String, page: String? = nil, button: String? = nil, slot: String? = nil,
                         island: String? = nil, side: String? = nil, now: Date = Date()) -> ExternalEvent {
        counter += 1
        let event = ExternalEvent(number: counter, appID: appID, type: type, page: page, button: button, slot: slot,
                                  island: island, side: side, time: now)
        var list = events[appID, default: []]
        list.append(event)
        if list.count > Self.capacity { list.removeFirst(list.count - Self.capacity) }
        events[appID] = list
        return event
    }

    func events(of appID: String, after number: Int) -> [ExternalEvent] {
        (events[appID] ?? []).filter { $0.number > number }
    }

    var latest: Int { counter }

    mutating func remove(appID: String) { events[appID] = nil }
}
