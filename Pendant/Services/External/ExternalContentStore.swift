import Foundation
import Observation

/// What the external apps have put on the capsule. The HTTP interface (later) and the debug panel write here; the activity center
/// turns every app that has live content into an activity, the capsule views read the content. Nothing here is saved except the list
/// of apps (the content belongs to a running app and goes away with it).
@MainActor
@Observable
final class ExternalContentStore {
    static let shared = ExternalContentStore()

    private static let appsKey = "externalApps"
    /// A little room for images: they are small, but an app must not be able to fill the memory.
    static let maxAssetsPerApp = 32

    private(set) var apps: [ExternalApp]
    private var contents: [String: [ExternalSlot: ExternalSlotContent]] = [:]
    private var expiry: [String: [ExternalSlot: Date]] = [:]
    private var images: [String: [String: ExternalImage]] = [:]
    private var pages: [String: [String: ExternalPage]] = [:]
    private var pageOrder: [String: [String]] = [:]
    private var previews: [String: [String: ExternalPreview]] = [:]
    /// Previews popped up right now (`POST /v1/previews/{id}/show`), per app; the capsule views read them.
    var popups: [String: ExternalPopup] = [:]
    @ObservationIgnored var lastPopup: [String: Date] = [:]
    @ObservationIgnored var popupTasks: [String: Task<Void, Never>] = [:]
    /// Whether the capsule is busy (open, a HUD or a card is out): a popup waits until it is not. Set by the app delegate.
    @ObservationIgnored var capsuleBusy: () -> Bool = { false }
    static let maxPreviewsPerApp = 8
    @ObservationIgnored private var eventLog = ExternalEventLog()
    /// Where each screen's capsule put the apps (main / secondary), and the state each app was last told about.
    @ObservationIgnored var islandReports: [ObjectIdentifier: [String: ExternalIslandState]] = [:]
    @ObservationIgnored var toldIslands: [String: ExternalIslandState] = [:]
    /// Told about every new event (the server pushes it to the apps that follow their events) and about every removed app.
    @ObservationIgnored var eventSink: ((ExternalEvent) -> Void)?
    @ObservationIgnored var removedSink: ((String) -> Void)?
    static let maxPagesPerApp = 8
    /// Changes with every update, so observers (the activity center) re-run.
    private(set) var revision = 0
    @ObservationIgnored private var sweepTask: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let settings: () -> AppSettings

    init(defaults: UserDefaults = .standard, settings: @escaping () -> AppSettings = { .shared }) {
        self.defaults = defaults
        self.settings = settings
        if let data = defaults.data(forKey: Self.appsKey), let saved = try? JSONDecoder().decode([ExternalApp].self, from: data) {
            apps = saved
        } else {
            apps = []
        }
    }

    // MARK: Apps

    func app(_ id: String) -> ExternalApp? { apps.first { $0.id == id } }

    /// The user's island setting for an activity (main and secondary, only one, or off).
    func settingsRole(_ activityID: String) -> ActivityRole { settings().activityRole(activityID) }

    /// Lets an app in (or renames it); it joins the activity order after the existing ones.
    @discardableResult
    func register(id: String, name: String, scopes: [String]? = nil) -> ExternalApp {
        var app = self.app(id) ?? ExternalApp(id: id, name: name)
        app.name = name
        app.scopes = scopes
        if let index = apps.firstIndex(where: { $0.id == id }) {
            apps[index] = app
        } else {
            apps.append(app)
        }
        let settings = settings()
        if !settings.activityPriority.contains(app.activityID) { settings.activityPriority.append(app.activityID) }
        saveApps()
        bump()
        return app
    }

    /// Removes an app with everything of it: content, images, its place in the order and its island role.
    func unregister(id: String) {
        guard let app = app(id) else { return }
        apps.removeAll { $0.id == id }
        contents[id] = nil
        expiry[id] = nil
        images[id] = nil
        pages[id] = nil
        pageOrder[id] = nil
        previews[id] = nil
        popups[id] = nil
        popupTasks.removeValue(forKey: id)?.cancel()
        eventLog.remove(appID: id)
        toldIslands[id] = nil
        removedSink?(id)
        let settings = settings()
        settings.activityPriority.removeAll { $0 == app.activityID }
        settings.disabledActivities.removeAll { $0 == app.activityID }
        settings.mainOnlyActivities.removeAll { $0 == app.activityID }
        settings.secondaryOnlyActivities.removeAll { $0 == app.activityID }
        saveApps()
        scheduleSweep()
        bump()
    }

    /// Changes what an app may touch (the settings). What it showed with a permission it lost goes away.
    func setScopes(_ appID: String, _ scopes: [String]) {
        guard let index = apps.firstIndex(where: { $0.id == appID }) else { return }
        let scopes = ExternalApp.allScopes.filter(scopes.contains)
        apps[index].scopes = scopes
        for slot in ExternalSlot.allCases where !scopes.contains("slot." + slot.rawValue) { clear(appID, slot) }
        if !scopes.contains("page") {
            pages[appID] = nil
            pageOrder[appID] = nil
        }
        saveApps()
        bump()
    }

    /// The user's preview settings for an app (設定 › 小工具).
    func setPreviewSettings(_ appID: String, maxWidth: Double? = nil, scrolls: Bool? = nil) {
        guard let index = apps.firstIndex(where: { $0.id == appID }) else { return }
        if let maxWidth { apps[index].previewMaxWidth = maxWidth }
        if let scrolls { apps[index].previewScrolls = scrolls }
        saveApps()
        bump()
    }

    /// Sets (or with nil removes) an app's icon.
    func setIcon(_ appID: String, _ icon: ExternalAppIcon?) {
        guard let index = apps.firstIndex(where: { $0.id == appID }) else { return }
        apps[index].icon = icon
        saveApps()
        bump()
    }

    private func saveApps() {
        if let data = try? JSONEncoder().encode(apps) { defaults.set(data, forKey: Self.appsKey) }
    }

    // MARK: Content

    func content(_ appID: String, _ slot: ExternalSlot) -> ExternalSlotContent? { contents[appID]?[slot] }

    /// An app with something on either half is live (it is an activity); one with nothing is not.
    func isLive(_ appID: String) -> Bool { !(contents[appID] ?? [:]).isEmpty }

    /// Replaces one half's content. Returns false for an unknown app. Empty content clears the half.
    @discardableResult
    func setContent(_ appID: String, _ slot: ExternalSlot, _ content: ExternalSlotContent, now: Date = Date()) -> Bool {
        guard app(appID) != nil else { return false }
        let clean = content.sanitized
        if clean.isEmpty {
            clear(appID, slot)
            return true
        }
        contents[appID, default: [:]][slot] = clean
        expiry[appID, default: [:]][slot] = clean.ttl.map { now.addingTimeInterval($0) }
        scheduleSweep()
        bump()
        widenAtTheHour(clean.timer)
        return true
    }

    /// A running timer gets two more digits (`h:mm:ss`) at the hour: the islands are measured again then.
    private func widenAtTheHour(_ timer: ExternalTimer?) {
        guard let timer, timer.isRunning, timer.elapsed < 3600 else { return }
        let wait = 3600 - timer.elapsed + 0.1
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            self?.bump()
        }
    }

    func clear(_ appID: String, _ slot: ExternalSlot) {
        contents[appID]?[slot] = nil
        expiry[appID]?[slot] = nil
        if contents[appID]?.isEmpty == true { contents[appID] = nil }
        scheduleSweep()
        bump()
    }

    func clearAll(_ appID: String) {
        for slot in ExternalSlot.allCases { clear(appID, slot) }
    }

    // MARK: Images

    func image(_ appID: String, _ name: String) -> ExternalImage? { images[appID]?[name] }

    /// Stores an uploaded image under `name` (replacing one with the same name).
    func setImage(_ appID: String, name: String, data: Data) -> Result<Void, ExternalImage.Failure> {
        guard app(appID) != nil else { return .failure(.notAnImage) }
        if images[appID]?[name] == nil, (images[appID]?.count ?? 0) >= Self.maxAssetsPerApp { return .failure(.tooManyFrames) }
        switch ExternalImage.decode(data) {
        case let .success(image):
            images[appID, default: [:]][name] = image
            bump()
            return .success(())
        case let .failure(failure):
            return .failure(failure)
        }
    }

    func removeImage(_ appID: String, name: String) {
        images[appID]?[name] = nil
        bump()
    }

    // MARK: Pages

    func page(_ appID: String, _ id: String) -> ExternalPage? { pages[appID]?[id] }

    /// The page ids of an app in the order they were first sent.
    func pageIDs(of appID: String) -> [String] { pageOrder[appID] ?? [] }

    enum PageFailure: Error { case unknownApp, tooMany }

    /// Creates or replaces a page. The tab of the open capsule follows (the registry reads the pages from here).
    func setPage(_ appID: String, id: String, _ page: ExternalPage) -> Result<Void, PageFailure> {
        guard app(appID) != nil else { return .failure(.unknownApp) }
        if pages[appID]?[id] == nil {
            guard (pageOrder[appID]?.count ?? 0) < Self.maxPagesPerApp else { return .failure(.tooMany) }
            pageOrder[appID, default: []].append(id)
        }
        pages[appID, default: [:]][id] = page
        bump()
        return .success(())
    }

    func removePage(_ appID: String, id: String) {
        pages[appID]?[id] = nil
        pageOrder[appID]?.removeAll { $0 == id }
        if pages[appID]?.isEmpty == true { pages[appID] = nil }
        bump()
    }

    // MARK: Previews

    func preview(_ appID: String, _ id: String) -> ExternalPreview? { previews[appID]?[id] }

    /// Stores a preview (replacing one with the same id). False when the app has as many as it may.
    @discardableResult
    func setPreview(_ appID: String, id: String, _ preview: ExternalPreview) -> Bool {
        guard app(appID) != nil else { return false }
        if previews[appID]?[id] == nil, (previews[appID]?.count ?? 0) >= Self.maxPreviewsPerApp { return false }
        previews[appID, default: [:]][id] = preview
        bump()
        return true
    }

    func removePreview(_ appID: String, id: String) {
        previews[appID]?[id] = nil
        bump()
    }

    /// The preview to show while the pointer is over one half (its `hover`), if that preview exists.
    func hoverPreview(_ appID: String, _ slot: ExternalSlot) -> ExternalPreview? {
        content(appID, slot)?.hover.flatMap { preview(appID, $0) }
    }

    // MARK: Events

    /// A button was pressed on one of the app's pages.
    func emitButton(_ appID: String, page: String, id: String) {
        let event = eventLog.append(appID: appID, type: "button", page: page, button: id)
        eventSink?(event)
    }

    /// The app's place on the islands changed.
    func emitIsland(_ appID: String, _ state: ExternalIslandState) {
        let event = eventLog.append(appID: appID, type: "island", island: state.island.rawValue, side: state.side?.rawValue)
        eventSink?(event)
    }

    /// One of the app's capsule halves was tapped.
    func emitTap(_ appID: String, slot: ExternalSlot) {
        let event = eventLog.append(appID: appID, type: "tap", slot: slot.rawValue)
        eventSink?(event)
    }

    func events(of appID: String, after number: Int) -> [ExternalEvent] { eventLog.events(of: appID, after: number) }
    var latestEvent: Int { eventLog.latest }

    // MARK: Expiry

    /// Removes the content whose time ran out. Returns whether anything went.
    @discardableResult
    func sweep(now: Date = Date()) -> Bool {
        var changed = false
        for (appID, slots) in expiry {
            for (slot, end) in slots where end <= now {
                contents[appID]?[slot] = nil
                expiry[appID]?[slot] = nil
                changed = true
            }
            if contents[appID]?.isEmpty == true { contents[appID] = nil }
        }
        if changed { bump() }
        return changed
    }

    /// One sleep until the next expiry instead of polling.
    private func scheduleSweep() {
        sweepTask?.cancel()
        sweepTask = nil
        guard let next = expiry.values.flatMap(\.values).min() else { return }
        let delay = max(next.timeIntervalSinceNow, 0) + 0.02
        sweepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            sweep()
            scheduleSweep()
        }
    }

    func bump() { revision &+= 1 }
}
