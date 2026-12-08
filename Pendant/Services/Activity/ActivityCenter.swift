import Foundation
import Observation

/// Collects the live activities (media playing, timer running …) and orders them by level (3.5.2). Pure data: the
/// window controllers turn the ordered list into islands. Modules do not poll; this observes their state.
@MainActor
@Observable
final class ActivityCenter {
    /// How long a finished timer keeps pulsing as an island (3.5.4).
    static let timerAlertDuration: TimeInterval = 10

    private(set) var ordered: [LiveActivity] = []
    private(set) var timerAlertUntil: Date?

    @ObservationIgnored private let media: MediaController
    /// When each paused activity went idle; it stays on the island for `mediaPauseRetention` seconds after that.
    @ObservationIgnored private var idleSince: [String: Date] = [:]
    @ObservationIgnored private var wakeTask: Task<Void, Never>?
    private var settings: AppSettings { .shared }

    init(media: MediaController) {
        self.media = media
        observe()
    }

    /// The timer reached zero: keep it on the island row until it is clicked or the alert runs out.
    func timerDidFinish() {
        timerAlertUntil = Date().addingTimeInterval(Self.timerAlertDuration)
        recompute()
    }

    func acknowledgeTimerAlert() {
        guard timerAlertUntil != nil else { return }
        timerAlertUntil = nil
        recompute()
    }

    /// Island widths follow their content (icon, gap, value) plus equal side padding: 9 pt per side.
    static let sidePadding: CGFloat = 18

    static func mediaIslandWidth(_ settings: AppSettings) -> CGFloat {
        let first: CGFloat = settings.showCoverInCompact ? 20 : 14
        return sidePadding + first + (settings.showWaveformInCompact ? 9 + 13 : 0)
    }

    static func timerIslandWidth(_ mode: TimerEngine.Mode = .countdown) -> CGFloat {
        let digits = TimerCompactMetrics.textWidth(TimerCompactMetrics.sampleText(mode))
        let icon: CGFloat = AppSettings.shared.timerRing && mode == .countdown ? 18 : 14
        return sidePadding + icon + 8 + digits
    }

    private func observe() {
        withObservationTracking {
            _ = media.nowPlaying
            _ = TimerController.shared.isRunning
            _ = TimerController.shared.isStopwatchRunning
            _ = TimerController.shared.isTimerPaused
            _ = TimerController.shared.isStopwatchPaused
            _ = settings.secondaryOnlyActivities
            _ = settings.shelfShowsCount
            _ = ShelfStore.shared.items.count
            _ = settings.activityPriority
            _ = settings.disabledActivities
            _ = settings.mainOnlyActivities
            _ = settings.mediaPauseRetention
            _ = ExternalContentStore.shared.revision
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.recompute()
                self?.observe()
            }
        }
        recompute()
    }

    private func recompute() {
        let now = Date()
        let alerting = (timerAlertUntil ?? .distantPast) > now
        if !alerting { timerAlertUntil = nil }

        var live: [String: LiveActivity] = [:]
        if mediaIsLive(now: now) {
            live["media"] = LiveActivity(id: "media", moduleID: "media", symbolName: "music.note",
                                       secondaryWidth: Self.mediaIslandWidth(settings))
        }
        if TimerController.shared.isRunning || alerting || idleKeeps("timer", paused: TimerController.shared.isTimerPaused, now: now) {
            live["timer"] = LiveActivity(id: "timer", moduleID: "timer", symbolName: "timer",
                                       secondaryWidth: Self.timerIslandWidth(), isAlerting: alerting)
        }
        if TimerController.shared.isStopwatchRunning || idleKeeps("stopwatch", paused: TimerController.shared.isStopwatchPaused, now: now) {
            live["stopwatch"] = LiveActivity(id: "stopwatch", moduleID: "timer", symbolName: "stopwatch",
                                             secondaryWidth: Self.timerIslandWidth(.stopwatch))
        }
        let shelfCount = ShelfStore.shared.items.count
        if shelfCount > 0 {
            let countWidth: CGFloat = settings.shelfShowsCount ? 6 + CGFloat(String(shelfCount).count) * 9 : 0
            live["shelf"] = LiveActivity(id: "shelf", moduleID: "shelf", symbolName: "tray.and.arrow.down",
                                         secondaryWidth: Self.sidePadding + 18 + countWidth + 4)
        }
        let external = ExternalContentStore.shared
        for app in external.apps where external.isLive(app.id) {
            live[app.activityID] = LiveActivity(id: app.activityID, moduleID: "external",
                                                symbolName: ExternalSlotLook.islandSymbol(app: app, store: external),
                                                secondaryWidth: ExternalSlotLook.islandWidth(app: app, store: external),
                                                popupWidth: external.popupLine(app.id) == nil ? 0 : external.popupTextWidth(app.id) + 8)
        }
        #if DEBUG
        // PENDANT_DEBUG_NO_ACTIVITIES=1: nothing counts as live (to look at the idle capsule).
        if ProcessInfo.processInfo.environment["PENDANT_DEBUG_NO_ACTIVITIES"] != nil { live = [:] }
        #endif
        var result = ActivityOrdering.arrange(live, settings: settings)
        // A finished timer takes over the whole island row until it is acknowledged: the other content gives way
        // (it is hidden, not moved to a secondary island) and returns afterwards.
        if alerting, let timer = result.first(where: { $0.id == "timer" }) { result = [timer] }
        if result != ordered { ordered = result }
        scheduleWake(alertEnd: alerting ? timerAlertUntil : nil)
    }

    /// Playing, or paused for less than the retention time (0 = a paused player is not an activity).
    private func mediaIsLive(now: Date) -> Bool {
        guard let playing = media.nowPlaying else {
            idleSince["media"] = nil
            return false
        }
        return idleKeeps("media", paused: !playing.isPlaying, now: now) || playing.isPlaying
    }

    /// A paused activity stays visible for the idle-hide delay; `paused == false` clears the clock.
    private func idleKeeps(_ id: String, paused: Bool, now: Date) -> Bool {
        guard paused else {
            idleSince[id] = nil
            return false
        }
        let since = idleSince[id] ?? now
        idleSince[id] = since
        return now.timeIntervalSince(since) < settings.mediaPauseRetention
    }

    /// One sleep until the next time-based change (retention running out, alert ending) instead of polling.
    private func scheduleWake(alertEnd: Date?) {
        wakeTask?.cancel()
        var deadlines: [Date] = []
        if let alertEnd { deadlines.append(alertEnd) }
        let now = Date()
        for since in idleSince.values {
            let end = since.addingTimeInterval(settings.mediaPauseRetention)
            if end > now { deadlines.append(end) }
        }
        guard let next = deadlines.min() else { return }
        let delay = max(next.timeIntervalSinceNow, 0) + 0.05
        wakeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.recompute()
        }
    }
}

/// Orders the live activities by the user's priority and roles: hidden ones drop out, the first activity that may be the main
/// island takes that place ("secondary only" activities keep their order behind it). Shared with the settings demo.
@MainActor
enum ActivityOrdering {
    static func arrange(_ live: [String: LiveActivity], settings: AppSettings) -> [LiveActivity] {
        var result: [LiveActivity] = []
        for id in settings.activityPriority {
            guard var activity = live[id], settings.activityRole(id) != .hidden else { continue }
            let role = settings.activityRole(id)
            activity.canBeSecondary = role == .anyIsland || role == .secondaryOnly
            activity.canBeMain = role != .secondaryOnly
            result.append(activity)
        }
        if let mainIndex = result.firstIndex(where: \.canBeMain), mainIndex != 0 {
            result.insert(result.remove(at: mainIndex), at: 0)
        }
        return result
    }
}
