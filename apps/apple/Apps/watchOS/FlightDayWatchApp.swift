import SwiftUI
import AppIntents
import WidgetKit
import FlightDayCore
import FlightDayUI

@main
struct FlightDayWatchApp: App {
    @State private var model = AppModel.shared

    init() {
        OmarchyFonts.register()
        if AgentCaptureGate.enabled { return }
        OmarchyShortcuts.updateAppShortcutParameters()
        let model = AppModel.shared
        ClockPreferences.shared.installChangeHandler { WidgetCenter.shared.reloadAllTimelines(); OmarchyShortcuts.updateAppShortcutParameters() }
        model.space.onPrefsChanged = { _ in WidgetCenter.shared.reloadAllTimelines() }
        model.home.onAlarmChanged = { _ in WidgetCenter.shared.reloadAllTimelines() }
        if !PlatformSetupPolicy.watchNeedsPhone(hasConnection: model.config.ha != nil || !Keychain.allowsFirstRun, demo: model.isDemo) { model.start() }
        WatchSync.shared.start(model: model)
    }

    var body: some Scene {
        WindowGroup {
            AgentCaptureHost(device: .watch) {
            Group {
                if PlatformSetupPolicy.watchNeedsPhone(hasConnection: model.config.ha != nil || !Keychain.allowsFirstRun, demo: model.isDemo) {
                    VStack(spacing: 12) {
                        Image(systemName: "iphone").font(.title)
                        Text(OnboardingCopy.text("watch.setup")).multilineTextAlignment(.center)
                    }.padding().accessibilityIdentifier("watch-setup-phone")
                } else { WatchRoot() }
            }
            }.environment(model).omarchy(Theme.named(model.themeID), scale: 0.86)
                .onChange(of: model.config.ha != nil) { _, connected in if connected && !AgentCaptureGate.enabled { model.start() } }
        }
    }
}

/// Five pages, top to bottom with the Digital Crown: Home · Space · House · Night · Status.
struct WatchRoot: View {
    @Environment(AppModel.self) private var model
    @State private var router = Router()
    @State private var page = Int(ProcessInfo.processInfo.environment["OW_PAGE"] ?? "") ?? 0

    private var goodnightTint: Color {
        GoodnightPolicy.night(sleeping: model.home.sleepMode, personal: true, bedroom: false, now: DisplayClock.now) ? Color(hex: "c2502e") : Theme.named(model.themeID).acc
    }
    private var inlineAlarm: Bool {
        router.sheet == .sequence && (router.alarmAt != nil || router.snoozedUntil != nil)
    }
    private var presentedSheet: Binding<Router.Sheet?> {
        Binding(get: { inlineAlarm ? nil : router.sheet }, set: { if !inlineAlarm { router.sheet = $0 } })
    }
    var body: some View {
        NavigationStack {
            if inlineAlarm {
                // Active alarms are root content: no system sheet X over the alarm header.
                AlarmSheet(previewCountdown: 5).omarchy(Theme.named(model.themeID), scale: 0.8)
            } else {
            TabView(selection: $page) {
                HomePage().tag(0)
                SpacePage().tag(1)
                HousePage().background(model.houseBoardQuiet ? Color.black : Color.clear).foregroundStyle(model.houseBoardQuiet ? Theme.houseQuiet.fg2 : Theme.named(model.themeID).fg2).tint(model.houseBoardQuiet ? Theme.houseQuiet.acc : Theme.named(model.themeID).acc).environment(\.theme, model.houseBoardQuiet ? .houseQuiet : Theme.named(model.themeID)).tag(2)
                NightPage().tag(3)
                StatusPage().tag(4)
            }
            .tabViewStyle(.verticalPage)
            .background(page == 2 && model.houseBoardQuiet ? Color.black : Color(hex: "0b0d14"))
            }
        }
        .safeAreaInset(edge: .top) {
            if (!inlineAlarm || router.snoozedUntil != nil) && (page != 2 || inlineAlarm) {
                DemoHouseChip(night: page == 3 || (page == 2 && model.houseBoardQuiet), compact: inlineAlarm)
            }
        }
        .environment(router)
        .task { await router.applyLaunchEnvironment(model: model) }
        .onOpenURL { url in
            router.handle(url: url, model: model)
            page = Workspace.allCases.firstIndex(of: router.workspace) ?? 0
        }
        .onChange(of: model.home.wallEvent?.id) { _, _ in
            if let e = model.home.wallEvent {
                router.apply(e, screenID: model.screen.wakeScreenID)
                Task { await ScreenAlarmNotifications.handle(e, screenID: model.screen.wakeScreenID) }
            }
        }
        .sheet(item: presentedSheet) { sheet in
            Group {
                switch sheet {
                case .goodnight: NavigationStack { GoodnightFlow { router.sheet = nil } }
                    .tint(goodnightTint).accessibilityElement(children: .contain).accessibilityIdentifier("goodnight-modal")
                case .sequence: AlarmSheet(previewCountdown: 5)
                case .briefing: BriefingView { router.sheet = nil }
                case .schedule: SleepScheduleView()
                case .settings: IntegrationSettings()
                default: EmptyView()
                }
            }
            .environment(router)
            .omarchy(Theme.named(model.themeID), scale: 0.8)
            .safeAreaInset(edge: .top) { if sheet != .goodnight { DemoHouseChip(night: page == 3 || (page == 2 && model.houseBoardQuiet)) } }
        }
    }
}

private struct Page<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @Environment(\.theme) private var t
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(title.uppercased()).ofont(.eyebrow, .semibold).tracking(1).foregroundStyle(t.mut)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
        }
    }
}

/// Home: the time that matters next — your next event and tonight's wake time.
struct HomePage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    var body: some View {
        Page(title: "Home") {
            GoNoGoLine(compact: true)
            if !model.houseCheckQuiet, let line = model.home.houseCheck.countLine {
                Text(line).ofont(.body).accessibilityIdentifier("house-check-count")
            }
            if let event = ParityRules.agenda(model.visibleAgendaEvents, now: DisplayClock.now).first {
                Text(event.title).ofont(.title, .semibold).foregroundStyle(t.fg2).lineLimit(3)
                TimeText(Fmt.when(event.start)).ofont(.body, .semibold, mono: true).foregroundStyle(t.countdownColor(event.start))
                if !event.location.isEmpty { Text(event.location).ofont(.chip).foregroundStyle(t.fg).lineLimit(2) }
            } else { Text("Nothing coming up").ofont(.body).foregroundStyle(t.fg) }
            Hairline().padding(.vertical, 3)
            if let weather = model.weather ?? model.home.weather {
                HStack {
                    Label(weather.condition, systemImage: weather.symbol).ofont(.secondary).foregroundStyle(t.fg).lineLimit(1)
                    Spacer()
                    Text("\(Int(weather.temperature))°" + (weather.high.map { " H \(Int($0))°" } ?? "")).ofont(.secondary, .semibold, mono: true).foregroundStyle(t.fg2)
                }
                if let feels = weather.feelsLike { Text("\(weather.feelsLikeLabel) \(Int(feels.rounded()))°").ofont(.chip).foregroundStyle(t.fg) }
                Text(weather.source).ofont(.eyebrow).foregroundStyle(t.mut).lineLimit(2)
                if let rain = model.rainHint { TimeText(ClockPreferences.inline(rain)).ofont(.chip).foregroundStyle(t.org) }
                RainAttribution()
            }
            if let due = model.visibleDueItems.first {
                HStack {
                    Text(due.plainTitle).ofont(.secondary).foregroundStyle(t.fg).lineLimit(1)
                    Spacer()
                    TimeText("due \(due.dueLabel())").ofont(.chip, mono: true).foregroundStyle(t.org)
                }
            }
            if let message = model.rainHint {
                Text(message).ofont(.secondary).foregroundStyle(t.fg)
            }
            ThermostatGlance()
            HStack {
                Text("Wake").ofont(.secondary).foregroundStyle(t.fg)
                Spacer()
                TimeText(model.home.alarm.enabled ? model.home.alarm.label : "Off").ofont(.secondary, .semibold, mono: true).foregroundStyle(t.fg2)
            }
            if let launch = model.space.selection.headline {
                HStack {
                    Text(launch.rocket).ofont(.secondary).foregroundStyle(t.fg).lineLimit(1)
                    Spacer()
                    Text(Countdown.compact(to: launch.net)).ofont(.secondary, .semibold, mono: true).foregroundStyle(t.countdownColor(launch.net))
                }
            }
        }
    }
}

struct SpacePage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let sel = model.space.selection(at: ctx.date)
            Page(title: sel.headline.map { $0.isLive(now: ctx.date) ? "Live" : sel.isPinned ? "Tracking" : "Next launch" } ?? "Space") {
                DemoSpaceCredit()
                SpaceAnniversaryLine()
                if let l = sel.headline {
                    Text(l.rocket).ofont(.title, .semibold).foregroundStyle(t.fg2).lineLimit(1).minimumScaleFactor(0.7)
                    Text(l.mission).ofont(.secondary).foregroundStyle(t.fg).lineLimit(2)
                    if l.precise {
                        CountdownText(to: l.net).ofont(.title, .bold, mono: true).foregroundStyle(t.countdownColor(l.net, now: ctx.date)).lineLimit(1).minimumScaleFactor(0.6)
                    }
                    HStack(spacing: 5) {
                        Chip(l.status, color: l.isGo ? t.grn : nil)
                        TimeText(Fmt.when(l.net, precise: l.precise)).ofont(.chip, .regular, mono: true).foregroundStyle(t.fg)
                    }
                    if let v = model.visibility(of: l) { Text("Visible from home · look \(v.compass)").ofont(.chip, .medium).foregroundStyle(t.grn) }
                    TrackButton(l).padding(.top, 2)
                    let rest = model.space.upcoming.filter { $0.id != l.id }.prefix(4)
                    if !rest.isEmpty {
                        Hairline().padding(.vertical, 4)
                        ForEach(Array(rest)) { n in
                            Button { model.space.track(n) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(n.rocket).ofont(.secondary, .semibold).foregroundStyle(t.fg2).lineLimit(1)
                                        Text(n.mission).ofont(.eyebrow).foregroundStyle(t.fg).lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Text(Countdown.compact(to: n.net, now: ctx.date)).ofont(.chip, .semibold, mono: true).foregroundStyle(t.countdownColor(n.net, now: ctx.date))
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Tracks this launch")
                        }
                    }
                } else {
                    Text("No launch data yet").ofont(.body, .medium).foregroundStyle(t.fg)
                }
            }
        }
    }
}

struct HousePage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    var body: some View {
        Page(title: "House") {
            DemoHouseChip(night: model.houseBoardQuiet).frame(maxWidth: .infinity, alignment: .leading)
            HouseWatchVitals()
            if !model.home.status.isConnected {
                Text("The house isn't connected yet").ofont(.body, .medium).foregroundStyle(t.fg)
            } else {
                HStack {
                    Text("\(model.home.lightsOn) of \(model.home.lights.count) on").ofont(.secondary).foregroundStyle(t.fg)
                    Spacer()
                    Button { Task { await model.home.setAllLights(on: false) } } label: { Text("All off").ofont(.chip, .semibold).padding(.horizontal, 9).padding(.vertical, 5) }.buttonStyle(OButtonStyle())
                }
                ForEach(model.home.lights.prefix(8)) { light in
                    if model.houseBoardQuiet {
                        if model.home.canControl(light.entityID) {
                            Button(light.name + " · " + (light.isOn ? "On" : "Off")) { Task { await model.home.toggle(light) } }
                                .ofont(.secondary).buttonStyle(OButtonStyle(padded: true))
                        } else { Text(light.name + " · " + (light.isOn ? "On" : "Off")).ofont(.secondary).foregroundStyle(t.fg2) }
                    } else { LightRow(light) }
                }
                if !model.comfortQuiet && !model.houseBoardQuiet {
                    ComfortPanel(details: false)
                    TimeText(ClockPreferences.inline(model.home.smartComfort.planLine)).ofont(.chip)
                }
                if !model.houseBoardQuiet && !model.home.scenes.isEmpty {
                    let thermostat = model.home.entities[role: RolesStore.current.roles.thermostat]
                    Hairline().padding(.vertical, 3)
                    ForEach(model.home.scenes.prefix(6)) { s in
                        Button { Task { await model.home.activate(s) } } label: { Text(s.name).ofont(.secondary, .semibold).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 8) }
                            .buttonStyle(OButtonStyle()).disabled(thermostat?.state == "off")
                    }
                }
            }
        }
    }
}

struct NightPage: View {
    var body: some View { GoodnightFlow(embedded: true, onDone: {}) }
}

struct StatusPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(Router.self) private var router
    var body: some View {
        Page(title: "Status") {
            ForEach(model.limits) { l in
                HStack(alignment: .firstTextBaseline) {
                    Text(l.label).ofont(.body, .semibold).foregroundStyle(t.fg2)
                    Spacer()
                    Text("\(Int(l.leftPercent.rounded()))% left").ofont(.secondary, .semibold, mono: true).foregroundStyle(l.usedPercent >= 90 ? t.red : t.fg2)
                }
                Meter(l.usedPercent / 100, color: l.usedPercent >= 90 ? t.red : l.usedPercent >= 75 ? t.org : t.acc)
                if let r = l.resetsAt, r > .now { Text("\(l.windowLabel) · resets in \(Countdown.compact(to: r))").ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut) }
            }
            if let a = model.activity {
                Hairline().padding(.vertical, 3)
                Text("\(a.running) agent\(a.running == 1 ? "" : "s") running · \(a.finishedToday) finished today").ofont(.chip).foregroundStyle(t.fg)
            }
            Hairline().padding(.vertical, 3)
            HStack { Text("House").ofont(.chip).foregroundStyle(t.fg); Spacer(); Text(model.home.status.label).ofont(.chip).foregroundStyle(model.home.status.isConnected ? t.grn : t.mut) }
            HStack { Text("wallhub").ofont(.chip).foregroundStyle(t.fg); Spacer(); Text(model.wallhub == .connected ? "synced" : "not connected").ofont(.chip).foregroundStyle(model.wallhub == .connected ? t.grn : t.mut) }
            Button("Integrations") { router.sheet = .settings }
            IntegrationChecksCard()
            WakeHistoryView()
        }
    }
}
