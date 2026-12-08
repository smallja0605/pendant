import Foundation

/// Where an external app is on the islands, as the app is told (`GET /v1/apps/self/island`, the `island` event).
struct ExternalIslandState: Equatable, Sendable {
    enum Island: String, Sendable {
        /// The main island.
        case main
        /// A secondary island, left or right of the notch.
        case secondary
        /// Something to show, but no place: the islands are taken (or the room / the allowed sides ran out).
        case waiting
        /// Nothing on either half, so it is not an activity.
        case none
        /// The user turned the app off in 設定 › 小工具.
        case off
    }

    enum Side: String, Sendable { case left, right }

    var island: Island
    var side: Side?

    var json: [String: Any] {
        var result: [String: Any] = ["island": island.rawValue]
        if let side { result["side"] = side.rawValue }
        return result
    }

    /// Of two screens, the better place counts (a main island beats a secondary one beats none).
    fileprivate var rank: Int {
        switch island {
        case .main: 2
        case .secondary: 1
        default: 0
        }
    }
}

extension ExternalContentStore {
    /// Where the app is now.
    func islandState(of appID: String) -> ExternalIslandState {
        guard let app = app(appID) else { return ExternalIslandState(island: .none) }
        if settingsRole(app.activityID) == .hidden { return ExternalIslandState(island: .off) }
        if !isLive(appID) { return ExternalIslandState(island: .none) }
        let placed = islandReports.values.compactMap { $0[appID] }.max { $0.rank < $1.rank }
        return placed ?? ExternalIslandState(island: .waiting)
    }

    /// A screen's capsule tells where it put the external apps (activity ids → main / secondary); apps whose state changed
    /// hear about it. An empty report (the screen went away) withdraws that screen.
    func reportIslands(from reporter: ObjectIdentifier, placed: [String: ExternalIslandState]) {
        var byApp: [String: ExternalIslandState] = [:]
        for (activityID, state) in placed {
            if let appID = ExternalActivity.appID(of: activityID) { byApp[appID] = state }
        }
        if byApp.isEmpty { islandReports[reporter] = nil } else { islandReports[reporter] = byApp }
        announceIslands()
    }

    /// Tells every app whose state is not what it last heard.
    func announceIslands() {
        for app in apps {
            let state = islandState(of: app.id)
            guard toldIslands[app.id] != state else { continue }
            let first = toldIslands[app.id] == nil
            toldIslands[app.id] = state
            // The very first state is not news (the app can ask for it); only changes are events.
            if !first { emitIsland(app.id, state) }
        }
    }
}
