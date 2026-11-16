import ActivityKit
import Foundation
import FlightDayCore
import FlightDayUI

/// Keeps one Live Activity that follows the tracked mission (SPEC v1.6): starts when a launch is pinned,
/// updates as its NET or status changes, and ends when the pin ends.
@MainActor
final class LaunchActivityManager {
    static let shared = LaunchActivityManager()
    private var briefingEndTask: Task<Void, Never>?
    func endBriefing() async {
        briefingEndTask?.cancel()
        for activity in Activity<BriefingActivityAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    func sync(model: AppModel) async {
        let tracked = model.space.launches.first { $0.id == model.space.prefs.trackedLaunchID && !$0.hasEnded() }
        let look = tracked.flatMap { model.visibility(of: $0) }.map { "look \($0.compass)" }
        await Self.apply(tracked: tracked, look: look)
        // While the house sleeps with the alarm armed, show the countdown to launch time. Once the launch sequence runs, or
        // after Snooze, it shows that liftoff with Snooze / Scrub buttons until shortly after it.
        if let p = alarmPhase, p.at.timeIntervalSinceNow < -120 { alarmPhase = nil }
        let alarm = model.home.alarm
        var wake: Date? = model.home.sleepMode && alarm.enabled ? alarm.nextFire() : nil
        if let p = alarmPhase { wake = p.at }
        await Self.applyWake(wake, sound: model.home.sleepSound ?? "Off", phase: alarmPhase?.name)
    }

    /// What the launch alarm is doing right now, as far as this phone has heard.
    private var alarmPhase: (name: String, at: Date)?

    /// Every Sleep & Wake event (from the house or this phone): keeps the Live Activity and the alarm notification in step.
    func handle(_ e: WallEvent, model: AppModel) {
        Task { await ScreenAlarmNotifications.handle(e, screenID: model.screen.wakeScreenID) }
        switch e.action {
        case .launchSequence(let at):
            guard e.targets(model.screen.wakeScreenID) else { return }
            alarmPhase = ("countdown", at)
        case .snooze(let until):
            guard alarmPhase != nil else { return }
            let at = until.addingTimeInterval(WallEvent.snoozeCountdown)
            alarmPhase = ("snoozed", at)
            if e.contract != 3 { Task { await Notifier.shared.scheduleSnoozed(launchAt: at) } }
        case .scrub, .up, .wakeDelayed, .wakeCancelled:
            alarmPhase = nil
            Task { await Notifier.shared.clearAlarm(cancelSnoozed: true) }
        case .wake:
            // v2 "wake" at liftoff: the countdown is over; nothing left to snooze from the Lock Screen.
            alarmPhase = nil
        default: return
        }
        Task { await sync(model: model) }
    }

    /// Shows the briefing until Done or the house's shared briefing deadline.
    func startBriefing(model: AppModel, end: Date) async {
        let w = model.weather ?? model.home.weather
        let first = model.agenda.events.first { !$0.allDay && $0.start > .now && Calendar.current.isDateInToday($0.start) }
        let l = model.space.selection.headline
        let state = BriefingActivityAttributes.ContentState(
            temperature: w.map { Int($0.temperature.rounded()) }, condition: w?.condition ?? "", symbol: w?.symbol ?? "sun.horizon",
            high: w?.high.map { Int($0.rounded()) }, low: w?.low.map { Int($0.rounded()) }, rainChance: w?.hours.filter(\.hasRainChance).map(\.rainChance).max(),
            firstTitle: first?.title, firstAt: first?.start, dueTitle: model.dueNext.first?.plainTitle, dueCount: model.dueNext.count,
            launch: l.map { "\($0.rocket) · \($0.mission)" }, launchAt: l?.precise == true ? l?.net : nil)
        await applyBriefing(state, end: end)
    }

    private func applyBriefing(_ state: BriefingActivityAttributes.ContentState, end: Date) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        briefingEndTask?.cancel()
        let content = ActivityContent(state: state, staleDate: end)
        let activity: Activity<BriefingActivityAttributes>?
        if let existing = Activity<BriefingActivityAttributes>.activities.first {
            await existing.update(content)
            activity = existing
        } else {
            activity = try? Activity.request(attributes: BriefingActivityAttributes(), content: content, pushType: nil)
        }
        if let activity {
            let id = activity.id
            briefingEndTask = Task.detached {
                try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                for ending in Activity<BriefingActivityAttributes>.activities where ending.id == id { await ending.end(nil, dismissalPolicy: .immediate) }
            }
        }
    }

    nonisolated private static func applyWake(_ wake: Date?, sound: String, phase: String?) async {
        let existing = Activity<WakeActivityAttributes>.activities
        guard let wake, ActivityAuthorizationInfo().areActivitiesEnabled else {
            for a in existing { await a.end(nil, dismissalPolicy: .immediate) }
            return
        }
        let state = WakeActivityAttributes.ContentState(wake: wake, sound: sound, phase: phase)
        let content = ActivityContent(state: state, staleDate: wake.addingTimeInterval(1800))
        if let a = existing.first {
            if a.content.state != state { await a.update(content) }
        } else {
            _ = try? Activity.request(attributes: WakeActivityAttributes(), content: content, pushType: nil)
        }
    }

    nonisolated private static func apply(tracked: Launch?, look: String?) async {
        // End activities for anything that is no longer the tracked launch.
        for activity in Activity<LaunchActivityAttributes>.activities where activity.attributes.launchID != tracked?.id {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        guard let l = tracked, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = LaunchActivityAttributes.ContentState(net: l.net, status: l.status, statusName: l.statusName, live: l.isLive(), precise: l.precise, look: look)
        // Stale once the flight would be long over, so an unreachable phone never shows a frozen countdown as current.
        let content = ActivityContent(state: state, staleDate: l.net.addingTimeInterval(3 * 3600))
        if let existing = Activity<LaunchActivityAttributes>.activities.first(where: { $0.attributes.launchID == l.id }) {
            if existing.content.state != state { await existing.update(content) }
        } else {
            let attrs = LaunchActivityAttributes(launchID: l.id, rocket: l.rocket, mission: l.mission, provider: l.shortProvider, pad: l.pad)
            _ = try? Activity.request(attributes: attrs, content: content, pushType: nil)
        }
    }
}
