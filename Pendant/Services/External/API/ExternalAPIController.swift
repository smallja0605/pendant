import AppKit
import Foundation
import Observation

/// Connects the settings (switch, port, allowed sites) to the running server, and asks the user when an app wants to pair.
@MainActor
@Observable
final class ExternalAPIController {
    static let shared = ExternalAPIController()

    enum Status: Equatable { case off, running(UInt16), failed }

    private(set) var status = Status.off
    @ObservationIgnored private let settings: () -> AppSettings
    @ObservationIgnored private let service: ExternalAPIService
    @ObservationIgnored private let authority: () -> ExternalAuthority
    @ObservationIgnored private let confirm: (String, [String]) async -> Bool
    @ObservationIgnored private var asking = false
    @ObservationIgnored private var lastDenied: Date?
    /// After a "no" the same caller must wait: a loop of requests must not turn into a loop of dialogs.
    static let cooldown: TimeInterval = 10

    init(settings: @escaping () -> AppSettings = { .shared }, service: ExternalAPIService = .shared,
         authority: @escaping () -> ExternalAuthority = { .shared },
         confirm: @escaping (String, [String]) async -> Bool = { await PairingPrompt.ask(name: $0, scopes: $1) }) {
        self.settings = settings
        self.service = service
        self.authority = authority
        self.confirm = confirm
    }

    /// Opens the capsule (set by the app delegate; the controller does not know about windows).
    @ObservationIgnored var expandCapsule: () -> Void = {}

    /// An app asks to have its page shown. Only when the user allowed it; returns whether the page was opened.
    func openPage(appID: String, pageID: String) -> Bool {
        guard settings().externalAppsMayOpenPages else { return false }
        ModuleRegistry.shared.showExternalPage(appID: appID, pageID: pageID)
        expandCapsule()
        return true
    }

    /// Starts or stops the server to match the settings. Call at launch and whenever the switch or the port changes.
    func apply() {
        let settings = settings()
        guard settings.externalAPIEnabled else {
            // Only a server this controller started is stopped (a debug launch starts its own).
            if status != .off {
                service.stop()
                status = .off
            }
            return
        }
        let port = UInt16(clamping: Int(settings.externalAPIPort.rounded()))
        let authority = authority()
        let bound = service.start(
            port: port,
            authenticate: { authority.appID(forToken: $0) },
            originAllowed: { [weak self] in self?.originAllowed($0) ?? false },
            pair: { [weak self] name, scopes in await self?.pair(name: name, scopes: scopes) ?? .denied },
            openPage: { [weak self] app, page in self?.openPage(appID: app, pageID: page) ?? false })
        status = bound.map(Status.running) ?? .failed
    }

    // MARK: Allowed sites

    /// `https://Example.com/path` → `https://example.com`; nil for anything that is not a web address.
    static func normalizedOrigin(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed.contains("://") ? trimmed : "https://" + trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        return scheme + "://" + host + (components.port.map { ":\($0)" } ?? "")
    }

    func originAllowed(_ origin: String) -> Bool {
        guard let normal = Self.normalizedOrigin(origin), normal == origin.lowercased() else { return false }
        return settings().externalAllowedOrigins.contains(normal)
    }

    @discardableResult
    func allow(site text: String) -> Bool {
        guard let origin = Self.normalizedOrigin(text) else { return false }
        let settings = settings()
        if !settings.externalAllowedOrigins.contains(origin) { settings.externalAllowedOrigins.append(origin) }
        return true
    }

    func disallow(site origin: String) {
        settings().externalAllowedOrigins.removeAll { $0 == origin }
    }

    // MARK: Pairing

    private func pair(name: String, scopes: [String]) async -> ExternalAPIRouter.PairingOutcome {
        if asking { return .busy }
        if let lastDenied, Date().timeIntervalSince(lastDenied) < Self.cooldown { return .denied }
        asking = true
        defer { asking = false }
        guard await confirm(name, scopes) else {
            lastDenied = Date()
            return .denied
        }
        let paired = authority().pair(name: name, scopes: scopes)
        return .approved(app: paired.app, token: paired.token)
    }

    /// Test hook for the pairing decision without a socket.
    func pairForTesting(name: String, scopes: [String]) async -> ExternalAPIRouter.PairingOutcome {
        await pair(name: name, scopes: scopes)
    }
}

/// The dialog an app's pairing request opens. It names the app as the app calls itself (that is only a label: anyone can pick a name),
/// so it also says what the app gets. It closes by itself after a minute.
@MainActor
enum PairingPrompt {
    static func ask(name: String, scopes: [String]) async -> Bool {
        let alert = NSAlert()
        alert.messageText = tr("允許「\(name)」連接 Pendant？")
        alert.informativeText = tr("這個 App 將可以控制：") + summary(scopes)
        alert.alertStyle = .informational
        alert.addButton(withTitle: tr("允許"))
        alert.addButton(withTitle: tr("拒絕"))
        NSApp.activate(ignoringOtherApps: true)
        let timeout = Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { NSApp.stopModal(withCode: .cancel) }
        }
        let response = alert.runModal()
        timeout.cancel()
        return response == .alertFirstButtonReturn
    }

    /// Both halves together are just the small capsule.
    static func summary(_ scopes: [String]) -> String {
        var names: [String] = []
        let left = scopes.contains("slot.left"), right = scopes.contains("slot.right")
        if left && right {
            names.append(tr("小膠囊"))
        } else if left || right {
            names.append(label(left ? "slot.left" : "slot.right"))
        }
        if scopes.contains("page") { names.append(label("page")) }
        return names.joined(separator: "、")
    }

    static func label(_ scope: String) -> String {
        switch scope {
        case "slot.left": tr("小膠囊左半")
        case "slot.right": tr("小膠囊右半")
        case "page": tr("分頁")
        default: scope
        }
    }
}
