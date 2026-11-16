#if os(iOS)
import ActivityKit
import SwiftUI
import WidgetKit
import FlightDayCore
import FlightDayUI

private let primary = Color(hex: "e6ecff"), secondary = Color(hex: "9aa5ce"), tertiary = Color(hex: "7d88b0")
private let amber = Color(hex: "ff9e64"), green = Color(hex: "9ece6a"), red = Color(hex: "f7768e")

private struct Clock: View {
    let state: LaunchActivityAttributes.ContentState
    var body: some View {
        if !state.precise { Text(state.net, format: .dateTime.month(.abbreviated).day()) }
        else if state.net > .now { Text(timerInterval: Date.now...state.net, countsDown: true) }
        else { Text(state.net, style: .timer) }
    }
}

private func sign(_ s: LaunchActivityAttributes.ContentState) -> String { !s.precise ? "NET " : s.net > .now ? "T-" : "T+" }

struct LaunchLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LaunchActivityAttributes.self) { ctx in
            // Lock Screen / banner
            HStack(alignment: .center, spacing: 14) {
                VehicleSilhouette(.generic).fill(primary.opacity(0.85)).frame(width: 26, height: 60)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(ctx.state.live ? "LIVE" : ctx.isStale ? "LAST KNOWN" : ctx.state.status)
                            .font(.system(size: 10, weight: .semibold)).tracking(0.9).foregroundStyle(ctx.state.live ? red : ctx.state.status == "Go" ? green : tertiary)
                        Text(ctx.attributes.provider).font(.system(size: 10, weight: .medium)).foregroundStyle(tertiary)
                    }
                    Text(ctx.attributes.rocket).font(.system(size: 16, weight: .semibold)).foregroundStyle(primary).lineLimit(1)
                    Text(ctx.attributes.mission).font(.system(size: 12)).foregroundStyle(secondary).lineLimit(1)
                    if let look = ctx.state.look { Text("Visible from home · \(look)").font(.system(size: 11, weight: .medium)).foregroundStyle(green) }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 1) { Text(sign(ctx.state)); Clock(state: ctx.state) }
                        .font(Theme.tokyoNight.font(24, .bold, mono: true)).foregroundStyle(amber).multilineTextAlignment(.trailing).lineLimit(1).minimumScaleFactor(0.6)
                    Text(ctx.attributes.pad).font(.system(size: 10.5)).foregroundStyle(tertiary).lineLimit(1)
                }
                .frame(maxWidth: 150, alignment: .trailing)
            }
            .padding(14)
            .activityBackgroundTint(Color(hex: "0b0d14"))
            .activitySystemActionForegroundColor(primary)
            .widgetURL(URL(string: "omarchywall://watch/\(ctx.attributes.launchID)"))
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ctx.state.live ? "LIVE" : ctx.state.status).font(.system(size: 10, weight: .semibold)).foregroundStyle(ctx.state.live ? red : green)
                        Text(ctx.attributes.rocket).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    }.padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(alignment: .firstTextBaseline, spacing: 1) { Text(sign(ctx.state)); Clock(state: ctx.state) }
                        .font(Theme.tokyoNight.font(19, .bold, mono: true)).foregroundStyle(amber).multilineTextAlignment(.trailing).lineLimit(1).minimumScaleFactor(0.6)
                        .frame(maxWidth: 130, alignment: .trailing).padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(ctx.attributes.mission).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        if let look = ctx.state.look { Text(look).font(.system(size: 12, weight: .medium)).foregroundStyle(green) }
                        else { Text(ctx.attributes.pad).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
                    }.padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: ctx.state.live ? "dot.radiowaves.left.and.right" : "flame.fill").foregroundStyle(ctx.state.live ? red : amber)
            } compactTrailing: {
                Clock(state: ctx.state).font(.system(size: 13, weight: .semibold, design: .monospaced)).monospacedDigit().foregroundStyle(amber)
                    .multilineTextAlignment(.trailing).frame(maxWidth: 62)
            } minimal: {
                Image(systemName: "flame.fill").foregroundStyle(ctx.state.live ? red : amber)
            }
            .widgetURL(URL(string: "omarchywall://watch/\(ctx.attributes.launchID)"))
            .keylineTint(amber)
        }
    }
}

struct WakeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WakeActivityAttributes.self) { ctx in
            VStack(spacing: 10) {
                HStack(spacing: 14) {
                    Image(systemName: ctx.state.phase == "snoozed" ? "zzz" : ctx.state.phase == nil ? "moon.fill" : "flame.fill").font(.system(size: 22)).foregroundStyle(ctx.state.phase == nil ? secondary : amber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(wakeHeading(ctx.state.phase)).font(.system(size: 10, weight: .semibold)).tracking(0.9).foregroundStyle(tertiary)
                        if ctx.state.phase == "snoozed" {
                            TimeText("Snoozed · liftoff \(ClockPreferences.time(ctx.state.wake))").font(.system(size: 16, weight: .semibold)).foregroundStyle(primary)
                        } else {
                            ClockLabel(ClockPreferences.parts(ctx.state.wake)).font(.system(size: 17, weight: .semibold)).foregroundStyle(primary)
                        }
                        if ctx.state.phase == nil, ctx.state.sound != "Off" { Text(ctx.state.sound).font(.system(size: 12)).foregroundStyle(secondary) }
                    }
                    Spacer()
                    Text(timerInterval: Date.now...max(ctx.state.wake, Date.now.addingTimeInterval(1)), countsDown: true)
                        .font(Theme.tokyoNight.font(24, .bold, mono: true)).foregroundStyle(amber).multilineTextAlignment(.trailing).frame(maxWidth: 140, alignment: .trailing)
                }
                if ctx.state.phase != nil { AlarmButtons(snoozed: ctx.state.phase == "snoozed") }
            }
            .padding(14)
            .activityBackgroundTint(Color(hex: "0b0d14"))
            .widgetURL(URL(string: "omarchywall://night"))
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Label("Wake", systemImage: "moon.fill").font(.system(size: 14, weight: .semibold)).padding(.leading, 4) }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(timerInterval: Date.now...max(ctx.state.wake, Date.now.addingTimeInterval(1)), countsDown: true)
                        .font(Theme.tokyoNight.font(18, .bold, mono: true)).foregroundStyle(amber).multilineTextAlignment(.trailing).frame(maxWidth: 120, alignment: .trailing).padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if ctx.state.phase != nil {
                        AlarmButtons(snoozed: ctx.state.phase == "snoozed")
                    } else {
                        ClockLabel(ClockPreferences.parts(ctx.state.wake)).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: "moon.fill").foregroundStyle(amber)
            } compactTrailing: {
                Text(timerInterval: Date.now...max(ctx.state.wake, Date.now.addingTimeInterval(1)), countsDown: true)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced)).monospacedDigit().foregroundStyle(amber).multilineTextAlignment(.trailing).frame(maxWidth: 62)
            } minimal: {
                Image(systemName: "moon.fill").foregroundStyle(amber)
            }
            .widgetURL(URL(string: "omarchywall://night"))
        }
    }
}

private func wakeHeading(_ phase: String?) -> String {
    switch phase { case "countdown": "LAUNCH SEQUENCE"; case "snoozed": "LAUNCH ALARM · SNOOZED"; default: "LAUNCH ALARM" }
}

/// Snooze 10 min, I'm up and Scrub, run inside the app (LiveActivityIntent). While snoozed, Snooze is not offered.
private struct AlarmButtons: View {
    let snoozed: Bool
    var body: some View {
        HStack(spacing: 10) {
            if !snoozed {
                Button(intent: SnoozeLaunchAlarmIntent()) { Label("Snooze", systemImage: "zzz").font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity) }
                    .tint(Color(hex: "7aa2f7"))
            }
            Button(intent: ImUpLaunchAlarmIntent()) { Label("I'm up", systemImage: "sun.max").font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity) }
                .tint(Color(hex: "9ece6a"))
            Button(intent: ScrubLaunchAlarmIntent()) { Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)) }
                .tint(Color(hex: "f7768e"))
                .accessibilityLabel("Scrub, back to night")
        }
        .buttonStyle(.borderedProminent)
    }
}

struct BriefingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BriefingActivityAttributes.self) { ctx in
            let s = ctx.state
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: s.symbol).font(.system(size: 22)).symbolRenderingMode(.hierarchical).foregroundStyle(primary)
                    if let t = s.temperature { Text("\(t)°").font(Theme.tokyoNight.font(26, .bold, mono: true)).foregroundStyle(primary) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.condition.isEmpty ? "Good morning" : s.condition).font(.system(size: 14, weight: .semibold)).foregroundStyle(primary)
                        if let h = s.high, let l = s.low {
                            Text("H \(h)°  L \(l)°" + ((s.rainChance ?? 0) >= 20 ? "  rain \(s.rainChance!)%" : "")).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(secondary)
                        }
                    }
                    Spacer()
                }
                if let title = s.firstTitle, let at = s.firstAt {
                    HStack { ClockLabel(ClockPreferences.parts(at)).font(.system(size: 12, design: .monospaced)).foregroundStyle(amber); Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(primary).lineLimit(1) }
                }
                if let due = s.dueTitle {
                    HStack { Text("DUE").font(.system(size: 10, weight: .semibold)).foregroundStyle(tertiary); Text(due + (s.dueCount > 1 ? "  +\(s.dueCount - 1)" : "")).font(.system(size: 13)).foregroundStyle(secondary).lineLimit(1) }
                }
                if let launch = s.launch {
                    HStack {
                        Text(launch).font(.system(size: 12)).foregroundStyle(secondary).lineLimit(1)
                        Spacer()
                        if let at = s.launchAt, at > .now { Text(timerInterval: Date.now...at, countsDown: true).font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(amber).multilineTextAlignment(.trailing).frame(maxWidth: 90, alignment: .trailing) }
                    }
                }
            }
            .padding(14)
            .activityBackgroundTint(Color(hex: "0b0d14"))
            .widgetURL(URL(string: "omarchywall://briefing"))
        } dynamicIsland: { ctx in
            let s = ctx.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label { Text(s.temperature.map { "\($0)°" } ?? "") } icon: { Image(systemName: s.symbol) }.font(.system(size: 16, weight: .semibold)).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let h = s.high, let l = s.low { Text("H \(h)° L \(l)°").font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).padding(.trailing, 4) }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let title = s.firstTitle, let at = s.firstAt { TimeText("\(ClockPreferences.time(at))  \(title)").font(.system(size: 13, weight: .medium)).lineLimit(1) }
                        if let due = s.dueTitle { Text("Due: \(due)").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: s.symbol).foregroundStyle(amber)
            } compactTrailing: {
                Text(s.temperature.map { "\($0)°" } ?? "").font(.system(size: 13, weight: .semibold, design: .monospaced))
            } minimal: {
                Image(systemName: s.symbol).foregroundStyle(amber)
            }
            .widgetURL(URL(string: "omarchywall://briefing"))
        }
    }
}
#endif
