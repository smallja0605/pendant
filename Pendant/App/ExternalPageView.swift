import SwiftUI

/// The module behind one page of an external app: a thin wrapper, the content is read from the store while it is drawn, so an app
/// that updates its page changes what is on screen at once. Pages live in the app's own tab of the open capsule and can be opened
/// alone in a wider capsule like the detailed pages of the built-in widgets.
@MainActor
final class ExternalPageModule: PendantModule {
    nonisolated static let prefix = "extpage."
    /// Tabs of the open capsule that belong to an external app.
    nonisolated static let tabPrefix = "ext-"

    nonisolated static func moduleID(appID: String, pageID: String) -> String { prefix + appID + "." + pageID }

    /// `extpage.<app>.<page>` → (app, page). App ids have no dot, page ids may.
    nonisolated static func parts(of id: String) -> (appID: String, pageID: String)? {
        guard id.hasPrefix(prefix) else { return nil }
        let rest = id.dropFirst(prefix.count)
        guard let dot = rest.firstIndex(of: ".") else { return nil }
        return (String(rest[..<dot]), String(rest[rest.index(after: dot)...]))
    }

    let id: String
    let appID: String
    let pageID: String
    private let store: ExternalContentStore
    var isEnabled = true

    init(appID: String, pageID: String, store: ExternalContentStore = .shared) {
        id = Self.moduleID(appID: appID, pageID: pageID)
        self.appID = appID
        self.pageID = pageID
        self.store = store
    }

    private var page: ExternalPage? { store.page(appID, pageID) }
    var displayName: String { page?.title ?? "" }
    var symbolName: String { page?.symbol ?? "square.grid.2x2" }
    var cells: CellRange { CellRange(default: page?.cells ?? ExternalPage.defaultWidth, range: ExternalPage.widthRange) }
    var focusTitle: String { page?.title ?? "" }

    func makeView(size: CGSize) -> AnyView {
        AnyView(ExternalPageView(store: store, appID: appID, pageID: pageID).frame(width: size.width, height: size.height))
    }

    func activate() {}
    func deactivate() {}
}

struct ExternalPageView: View {
    let store: ExternalContentStore
    let appID: String
    let pageID: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let page = store.page(appID, pageID) {
                // Alone in the wider capsule the header above already names the page.
                if ModuleRegistry.shared.focusedModuleID != ExternalPageModule.moduleID(appID: appID, pageID: pageID) {
                    HStack(spacing: 4) {
                        Text(page.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                        FocusEnterButton()
                        Spacer(minLength: 0)
                    }
                }
                ScrollView(.vertical) {
                    PageNodeView(node: page.body, press: { store.emitButton(appID, page: pageID, id: $0) })
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(.vertical, 6)
    }
}

/// Draws one element of a page and, recursively, its children.
struct PageNodeView: View {
    let node: PageNode
    let press: (String) -> Void

    var body: some View {
        switch node.type {
        case "vstack": VStack(alignment: .leading, spacing: spacing) { children }
        case "hstack": HStack(spacing: spacing) { children }
        case "text": text
        case "symbol": Image(systemName: node.symbol ?? "questionmark").font(.system(size: 18, weight: .semibold)).foregroundStyle(tint)
        case "progress": bar
        case "button": button
        case "list": list
        case "spacer": Spacer(minLength: 0)
        case "divider": Rectangle().fill(.white.opacity(0.18)).frame(height: 1)
        default: EmptyView()
        }
    }

    private var spacing: CGFloat { CGFloat(min(max(node.spacing ?? 6, 0), 24)) }
    private var tint: Color { ExternalSlotLook.color(node.tint) }

    private var children: some View {
        ForEach(Array((node.children ?? []).enumerated()), id: \.offset) { _, child in PageNodeView(node: child, press: press) }
    }

    private var text: some View {
        let style = Self.font(node.style)
        return Text(node.text ?? "")
            .font(style.font)
            .foregroundStyle(node.tint == nil ? Color.white.opacity(style.opacity) : tint)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func font(_ style: String?) -> (font: Font, opacity: Double) {
        switch style {
        case "title": (.system(size: 26, weight: .bold, design: .rounded), 1)
        case "headline": (.system(size: 15, weight: .semibold), 0.95)
        case "caption": (.system(size: 11), 0.5)
        default: (.system(size: 13), 0.85)
        }
    }

    private var bar: some View {
        let value = min(max(node.value ?? 0, 0), 1)
        return Capsule().fill(.white.opacity(0.15)).frame(height: 6)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in Capsule().fill(tint).frame(width: proxy.size.width * value) }
            }
    }

    private var button: some View {
        Button {
            HapticService.shared.play(.dragStep)
            press(node.id ?? "")
        } label: {
            HStack(spacing: 5) {
                if let symbol = node.symbol { Image(systemName: symbol) }
                Text(node.label ?? node.text ?? "")
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(node.tint == nil ? Color.white.opacity(0.16) : tint.opacity(0.55)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array((node.items ?? []).enumerated()), id: \.offset) { _, item in
                HStack(spacing: 8) {
                    if let symbol = item.symbol { Image(systemName: symbol).foregroundStyle(.white.opacity(0.7)).frame(width: 18) }
                    Text(item.text).font(.system(size: 13)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                    Spacer(minLength: 4)
                    if let detail = item.detail { Text(detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1) }
                }
            }
        }
    }
}
