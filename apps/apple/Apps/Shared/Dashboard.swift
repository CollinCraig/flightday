import SwiftUI
import FlightDayCore
import FlightDayUI

/// The dashboard shell for iPhone, iPad and Mac. Five areas — Home · Space · House · Night · Status — as a tab strip on
/// iPad, a bottom tab bar on iPhone and a sidebar on the Mac. Ambient is the idle state, not an area.
struct DashboardRoot: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var router = Router()
    @State private var night: NightState = .awake
    @State private var nightPreview = false
    @State private var lastInput = Date.now

    var body: some View {
        let houseQuiet = router.workspace == .house && model.houseBoardQuiet
        let theme = houseQuiet ? Theme.houseQuiet : Theme.named(model.themeID)
        GeometryReader { geo in
            let wide = geo.size.width >= 880 && geo.size.width > geo.size.height
            let medium = !wide && geo.size.width >= 680
            let scale = (wide ? min(1.45, max(0.86, geo.size.width / 1280)) : medium ? min(1.3, geo.size.width / 800) : 1.0) * typeSize.omarchyFactor
            ZStack {
                if houseQuiet { Color.black.ignoresSafeArea() } else { BackdropView(model.backgrounds.current, fullBleed: router.ambient) }
                if router.ambient {
                    AmbientView()
                        .contentShape(Rectangle())
                        .onTapGesture { router.ambient = false; lastInput = .now }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("Returns to the dashboard")
                        .transition(.opacity)
                } else {
                    shell(wide: wide, medium: medium, scale: scale)
                        .overlay(alignment: .topTrailing) { if night.isAwake { ComfortNotice() } }
                }
                if night.isAwake { ScreenDimmer() }
                // Wall iPads follow the house to sleep; phones and Macs stay as they are.
                if (nightPreview || wallMounted(wide) || (isWallDevice && night.inAlarm) || model.screen.wakeRoom == "bedroom"), !night.isAwake {
                    switch night {
                    case .alarm(let at):
                        LaunchAlarmView(at: at) { night = .awake }
                    case .snoozed(let until):
                        SnoozedView(until: until)
                    default:
                        NightModeView(state: night, playsSound: model.home.contract == 3, preview: nightPreview) { night = .awake; nightPreview = false }
                    }
                }
            }
            .safeAreaInset(edge: .top) { HStack { Spacer(); DemoHouseChip(night: !night.isAwake || router.workspace == .night || houseQuiet) }.padding(.horizontal, 8) }
            .omarchy(theme, scale: scale)
            .simultaneousGesture(TapGesture().onEnded { lastInput = .now })
            .task(id: wide) {
                // Idle → ambient on wall-sized iPads (never on a Mac window or a phone in the hand).
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    if wallMounted(wide), router.sheet == nil, !router.ambient, Date.now.timeIntervalSince(lastInput) > 10 * 60 { router.ambient = true }
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: router.workspace)
        .onChange(of: night) { _, value in model.comfortScreenNight = !value.isAwake }
        .animation(.easeOut(duration: 0.25), value: router.ambient)
        .onOpenURL { router.handle(url: $0, model: model) }
        .task { await router.applyLaunchEnvironment(model: model) }
        .onChange(of: router.previewNight) { _, requested in
            if requested { nightPreview = true; night = .night(sound: "Off", soundURL: nil, volume: nil); router.previewNight = false }
        }
        .onChange(of: phase) { _, p in if p == .active && !AgentProductionCapture.enabled { Task { await model.space.refreshLaunches(); await model.agenda.refresh(); await model.refreshHub(); await model.refreshSleep() } } }
        .onChange(of: model.home.wallEvent?.id) { _, _ in
            guard let e = model.home.wallEvent else { return }
            var next = night.applying(e, screenID: model.screen.wakeScreenID, sleepSound: model.home.sleepSound)
            if model.screen.staysOnAtNight && !e.returnsToNight {
                switch next { case .night, .blackout: next = night.inAlarm ? .awake : night; default: break }
            }
            if next != night { night = next }
            // On a phone or Mac the alarm arrives as the launch sequence itself; Snooze and Scrub follow it there.
            if !isWallDevice && model.screen.wakeRoom != "bedroom" { router.apply(e, screenID: model.screen.wakeScreenID) }
        }
        #if os(iOS)
        .fullScreenCover(item: Binding(get: { router.sheet == .goodnight ? nil : router.sheet }, set: { router.sheet = $0 })) { sheet in SheetContent(sheet: sheet).environment(router).omarchy(theme, scale: typeSize.omarchyFactor) }
        .sheet(isPresented: Binding(get: { router.sheet == .goodnight }, set: { if !$0 { router.sheet = nil } })) {
            SheetContent(sheet: .goodnight).environment(router).omarchy(theme, scale: typeSize.omarchyFactor)
        }
        .statusBarHidden(router.ambient || !night.isAwake)
        .persistentSystemOverlays(router.ambient ? .hidden : .automatic)
        #else
        .sheet(item: $router.sheet) { sheet in
            SheetContent(sheet: sheet).environment(router).omarchy(theme).frame(minWidth: 760, idealWidth: 980, minHeight: 600, idealHeight: 700)
        }
        #endif
        .alert("Apply new connection settings?", isPresented: Binding(get: { model.pendingConfig != nil }, set: { if !$0 { model.pendingConfig = nil } })) {
            Button("Apply") { if let c = model.pendingConfig { model.update(config: c) }; model.pendingConfig = nil }
            Button("Cancel", role: .cancel) { model.pendingConfig = nil }
        } message: {
            Text("A link wants to change the Home Assistant address or token saved on this device.")
        }
        .agentProduction(
            night: !night.isAwake || router.workspace == .night || router.sheet == .goodnight || router.sheet == .sequence || router.ambient,
            bedroom: model.screen.wakeRoom == "bedroom" || RolesStore.current.isBedroomScreen(model.screen.wakeScreenID),
            quiet: model.home.sleepMode || model.comfortQuiet)
        .environment(router)
    }

    private var isWallDevice: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }
    private func wallMounted(_ wide: Bool) -> Bool { isWallDevice && wide }
    /// Reduce Motion (or `OW_REDUCE_MOTION=1` for captures): areas cross-fade instead of sliding in.
    private var calm: Bool { systemReduceMotion || ProcessInfo.processInfo.environment["OW_REDUCE_MOTION"] == "1" }

    @ViewBuilder private func shell(wide: Bool, medium: Bool, scale: CGFloat) -> some View {
        let content = VStack(spacing: 10 * scale) {
            Group {
                if let live = model.space.selection.live { LiveBanner(live).padding(.horizontal, 16 * scale) }
                else if router.workspace != .house { Color.clear.frame(height: 62 * scale) }
            }
            AreaContent(wide: wide, medium: medium)
                .padding(.horizontal, 16 * scale)
                .padding(.bottom, wide ? 14 * scale : 0)
                .id(router.workspace)
                .transition(calm ? .opacity : .opacity.combined(with: .offset(y: 6)))
        }
        #if os(macOS)
        HStack(spacing: 0) {
            Sidebar()
            content.padding(.top, 14 * scale)
        }
        #else
        if wide || medium {
            VStack(spacing: 10 * scale) { TabStrip(); content }
        } else {
            VStack(spacing: 0) { content.padding(.top, 8 * scale); BottomTabs() }
        }
        #endif
    }
}

struct SheetContent: View {
    let sheet: Router.Sheet
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t

    var body: some View {
        Group {
            switch sheet {
            case .goodnight: GoodnightFlow { router.sheet = nil }
            case .sequence: AlarmSheet()
            case .settings: SettingsView { router.sheet = nil }
            case .schedule: SleepScheduleView()
            case .briefing: BriefingView { router.sheet = nil }
            case .priorities:
                VStack(spacing: 0) {
                    PrioritiesView()
                    Button { router.sheet = .settings } label: { Text("Done").ofont(.secondary, .semibold).obuttonLabel(1) }.buttonStyle(OButtonStyle()).padding(.bottom, 20)
                }
            case .launch(let l): FlightDirectorView(l) { router.sheet = nil }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(t.bg4.ignoresSafeArea())
        .safeAreaInset(edge: .top) { if sheet != .goodnight { DemoHouseChip(night: model.home.sleepMode) } }
    }
}

// MARK: - Navigation chrome

/// iPad: a tab strip with a hairline, not a floating pill.
struct TabStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2 * u) {
                ForEach(model.areas) { w in
                    Button { router.workspace = w } label: {
                        Text(w.label).ofont(.body, router.workspace == w ? .semibold : .medium)
                            .foregroundStyle(router.workspace == w ? t.fg2 : t.fg)
                            .padding(.horizontal, 12 * u).padding(.vertical, 10 * u)
                            .overlay(alignment: .bottom) { if router.workspace == w { Capsule().fill(t.acc).frame(height: 2 * u).padding(.horizontal, 12 * u) } }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(router.workspace == w ? .isSelected : [])
                }
                Spacer(minLength: 6 * u)
                TimelineView(.periodic(from: .now, by: 15)) { ctx in
                    TimeText("\(Fmt.dayLine(DisplayClock.now))  \(Fmt.time(DisplayClock.now))").ofont(.secondary, .medium, mono: true).foregroundStyle(t.fg)
                }
                if let w = model.weather ?? model.home.weather {
                    Label("\(Int(w.temperature.rounded()))\(w.unit)", systemImage: w.symbol).ofont(.secondary, .medium).foregroundStyle(t.fg).labelStyle(.titleAndIcon).padding(.leading, 10 * u)
                }
                ChromeButtons()
            }
            .padding(.horizontal, 10 * u)
            Hairline()
        }
        .background(t.bg4.opacity(0.6))
    }
}

/// iPhone: the five areas along the bottom, where thumbs are.
struct BottomTabs: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u

    var body: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 0) {
                ForEach(model.areas) { w in
                    Button { router.workspace = w } label: {
                        VStack(spacing: 3 * u) {
                            Image(systemName: w.symbol).font(.system(size: 18 * u, weight: router.workspace == w ? .semibold : .regular))
                            Text(w.label).ofont(.eyebrow, router.workspace == w ? .semibold : .medium)
                        }
                        .foregroundStyle(router.workspace == w ? t.acc : t.fg)
                        .frame(maxWidth: .infinity).padding(.top, 8 * u).padding(.bottom, 4 * u)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(router.workspace == w ? .isSelected : [])
                }
            }
        }
        .background(t.bg4.opacity(0.92).ignoresSafeArea(edges: .bottom))
    }
}

/// Mac: sidebar.
struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2 * u) {
                TimelineView(.periodic(from: .now, by: 15)) { ctx in
                    VStack(alignment: .leading, spacing: 2 * u) {
                        ClockLabel(ClockPreferences.parts(ctx.date)).ofont(.title, .bold, mono: true).foregroundStyle(t.fg2)
                        Text(Fmt.dayLine(DisplayClock.now)).ofont(.chip, .medium).foregroundStyle(t.fg)
                    }
                }
                .padding(.horizontal, 10 * u).padding(.top, 34 * u).padding(.bottom, 14 * u)
                ForEach(Array(model.areas.enumerated()), id: \.element) { i, w in
                    Button { router.workspace = w } label: {
                        Label(w.label, systemImage: w.symbol).ofont(.secondary, router.workspace == w ? .semibold : .medium).labelStyle(.titleAndIcon)
                            .foregroundStyle(router.workspace == w ? t.fg2 : t.fg)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10 * u).padding(.vertical, 7 * u)
                            .background(router.workspace == w ? t.sel : .clear, in: RoundedRectangle(cornerRadius: 7 * u, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                    .accessibilityAddTraits(router.workspace == w ? .isSelected : [])
                }
                Spacer()
                HStack(spacing: 0) { ChromeButtons(); Spacer() }
            }
            .padding(8 * u)
            .frame(width: 178 * u)
            .background(t.bg4.opacity(0.7))
            Rectangle().fill(t.line).frame(width: 1)
        }
    }
}

struct ChromeButtons: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var body: some View {
        Button { model.themeID = Theme.named(model.themeID).next.id } label: { Image(systemName: "circle.lefthalf.filled").font(.system(size: 14 * u)).foregroundStyle(t.fg).padding(8 * u).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel("Switch theme. Current: \(Theme.named(model.themeID).name)")
        Button { router.sheet = .settings } label: { Image(systemName: "gearshape").font(.system(size: 14 * u)).foregroundStyle(t.fg).padding(8 * u).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel("Settings").accessibilityIdentifier("open-settings")
    }
}

// MARK: - Areas

struct AreaContent: View {
    let wide: Bool
    var medium = false
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.uiScale) private var u

    private var house: Bool { model.home.status.isConnected }

    var body: some View {
        switch router.workspace {
        case .home: home
        case .space: if wide { MissionControlView(wide: true) } else { stack { MissionControlView(wide: false) } }
        case .house: HouseArea(wide: wide).frame(maxHeight: .infinity, alignment: .top)
        case .night: NightArea(wide: wide || medium).frame(maxHeight: .infinity, alignment: .top)
        case .status: if wide { StatusArea(wide: true).frame(maxHeight: .infinity, alignment: .top) } else { stack { StatusArea(wide: false) } }
        }
    }

    private var home: some View { HomeArea(columns: wide ? 3 : medium ? 2 : 1) }

    private func stack<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        ScrollView { VStack(spacing: 12 * u) { content() }.padding(.bottom, 20 * u) }.scrollIndicators(.hidden)
    }
}
