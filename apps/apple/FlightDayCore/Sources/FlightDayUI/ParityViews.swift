import SwiftUI
import FlightDayCore
#if os(iOS)
import UIKit
#endif

public struct ClockNextTile: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var theme
    var television: Bool
    public init(television: Bool = false) { self.television = television }
    private var showsClock: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom != .phone
        #else
        true
        #endif
    }
    public var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let now = DisplayClock.now
            Tile("", fill: false) {
                VStack(alignment: .leading, spacing: 12) {
                    if showsClock {
                        GeometryReader { geometry in
                            let size = min(80.0, geometry.size.width / 5.8)
                            FixedScreenClock(ClockPreferences.parts(now), size: size)
                                .frame(width: geometry.size.width, height: 112, alignment: .topLeading)
                        }.frame(height: 112).foregroundStyle(theme.fg2)
                    }
                    Text(now.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())).ofont(.secondary).foregroundStyle(theme.fg)
                    if television, model.homeTiles.contains("weather"), let weather = model.weather ?? model.home.weather {
                        Label("\(Int(weather.temperature.rounded()))° · \(weather.condition)" + (weather.high.map { " · H \(Int($0))°" } ?? "") + (weather.low.map { " L \(Int($0))°" } ?? ""), systemImage: weather.symbol)
                            .ofont(.body).foregroundStyle(theme.fg2)
                    }
                    if ParityRules.wakeHours(now) {
                        Text(model.home.alarm.enabled ? "liftoff in \(Countdown.words(to: model.home.alarm.nextFire(after: now), now: now))" : "No alarm tomorrow").ofont(.body).foregroundStyle(theme.fg)
                    } else if let event = ParityRules.agenda(model.visibleAgendaEvents, now: now).first {
                        TimeText("\(event.title) · \(Fmt.time(event.start))").ofont(.body).foregroundStyle(theme.fg2).lineLimit(2)
                    } else { Text("Nothing coming up").ofont(.body).foregroundStyle(theme.mut) }
                    if let launch = model.space.selection(at: now).headline {
                        if ParityRules.launchLeads(launch, trackedID: model.space.prefs.trackedLaunchID, now: now) {
                            Hairline()
                            Text("\(launch.rocket) · \(launch.mission)").ofont(.title).foregroundStyle(theme.fg2).lineLimit(2)
                            Text(Countdown.compact(to: launch.net, now: now)).ofont(.count).foregroundStyle(theme.countdownColor(launch.net, now: now))
                            TimeText("\(launch.pad) · \(Fmt.when(launch.net))").ofont(.secondary).foregroundStyle(theme.fg)
                            HStack {
                                Button("Watch ›") { router.sheet = .launch(launch) }.buttonStyle(OButtonStyle(prominent: true))
                                TrackButton(launch)
                            }
                        } else {
                            Text("🚀 \(launch.rocket) · \(Countdown.compact(to: launch.net, now: now))").ofont(.secondary).foregroundStyle(theme.fg)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

public struct HomeTodayTile: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var theme
    public init() {}
    public var body: some View {
        let now = DisplayClock.now
        let tomorrow = ParityRules.tomorrowLeads(model.visibleAgendaEvents, now: now)
        Tile(tomorrow ? "Tomorrow" : "Today", fill: false) {
            VStack(alignment: .leading, spacing: 10) {
                if model.homeTiles.contains("today") {
                    let events = Array(ParityRules.agenda(model.visibleAgendaEvents, now: now).prefix(4))
                    if events.isEmpty { Text("Nothing scheduled").ofont(.body).foregroundStyle(theme.mut) }
                    ForEach(events) { event in
                        Button { router.sheet = .briefing } label: { AgendaRow(event) }.buttonStyle(RowButtonStyle())
                    }
                }
                if model.homeTiles.contains("due") {
                    let due = model.visibleDueItems.filter { Calendar.current.isDateInToday($0.start) || Calendar.current.isDateInTomorrow($0.start) }
                    if !due.isEmpty {
                        Text("Due today & tomorrow").ofont(.eyebrow).foregroundStyle(theme.mut)
                        ForEach(Array(due.prefix(2))) { item in
                            TimeText("\(item.plainTitle) · \(item.dueLabel())").ofont(.body).foregroundStyle(theme.fg).lineLimit(2)
                        }
                    }
                }
            }
        }
    }
}

#if os(tvOS)
public struct TelevisionHomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @FocusState private var focus: Target?
    private enum Target { case goodnight, watch, today }
    public init() {}
    public var body: some View {
        let tiles = model.homeTiles
        ScrollView {
            GoNoGoLine().padding(.bottom, 20)
            HomeHealthGlance().padding(.bottom, 20)
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 20) {
                    WakeControlEntry()
                    LaunchControlTile(clockSize: 76).fixedSize(horizontal: false, vertical: true)
                    if tiles.contains("weather") { WeatherTile() }
                }.frame(maxWidth: .infinity).focusSection()
                VStack(spacing: 20) {
                    if tiles.contains("sleep") { SleepWakeTile() }
                    if tiles.contains("playing"), model.home.nowPlaying?.isPlaying == true { NowPlayingTile() }
                    else if tiles.contains("house") { ScenesLightsTile() }
                    if tiles.contains("alerts") { AlertsTile() }
                }.frame(maxWidth: .infinity).focusSection()
                VStack(spacing: 20) {
                    if tiles.contains("today") { AgendaTile(limit: 4).frame(minHeight: 280) }
                    if tiles.contains("due") { DueNextTile(limit: 3) }
                    if tiles.contains("limits") { LimitsTile() }
                }.frame(maxWidth: .infinity).focusSection()
            }
        }
        .scrollIndicators(.hidden)
    }
}

#endif

public struct ScenesLightsTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    public init() {}
    public var body: some View {
        Tile("Scenes & lights", fill: false) {
            VStack(alignment: .leading, spacing: 8) {
                ThermostatGlance()
                ForEach(Array(model.home.lights.filter(\.isOn).prefix(3))) { light in LightRow(light) }
                ForEach(Array(model.home.scenes.prefix(3))) { scene in
                    Button(scene.name) { Task { await model.home.activate(scene) } }.buttonStyle(OButtonStyle())
                }
                if !model.home.status.isConnected { Text("The house isn't connected").ofont(.body).foregroundStyle(theme.mut) }
                else if model.home.scenes.isEmpty && model.home.lightsOn == 0 { Text("All quiet").ofont(.body).foregroundStyle(theme.mut) }
            }
        }
    }
}

public struct AlertsTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    public init() {}
    public var body: some View {
        Tile("Alerts", fill: false) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.alerts) { alert in Text(alert.headline).ofont(.body).foregroundStyle(theme.red).lineLimit(2) }
                if !model.home.status.isConnected { Text("The house isn't connected").ofont(.body).foregroundStyle(theme.yel) }
                if let look = model.lookUp { Text(look.headline).ofont(.body).foregroundStyle(theme.grn) }
            }
        }
    }
}
