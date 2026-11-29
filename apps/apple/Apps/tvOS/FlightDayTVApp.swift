import SwiftUI
import FlightDayCore
import FlightDayUI

@main
struct FlightDayTVApp: App {
    @UIApplicationDelegateAdaptor(WallpaperVideoAppDelegate.self) private var videoDelegate
    @State private var model: AppModel
    @State private var ready: Bool
    @State private var recovery: ScreenRecovery?
    @State private var rotation = TelevisionCredentialRotation()
    private let handoff: Bool

    init() {
        FlightDayFonts.register()
        // Read the old-install marker before AppModel creates an identity for a fresh TV.
        let identity = Keychain.hasDeviceItem("screen.id") || SharedContainer.defaults.string(forKey: "screen.id") != nil
        let synced = Keychain.get("connection.v1").flatMap { try? JSONDecoder().decode(ConnectionConfig.self, from: $0) }
        let recovery = TelevisionConnectionStore.recovery
        _recovery = State(initialValue: recovery)
        let route: PlatformSetupPolicy.TVRoute = PlatformSetupPolicy.recorded ? .welcome : PlatformSetupPolicy.television(
            localConnection: TelevisionConnectionStore.hasConnection || KeychainTelevisionRotationVault.hasRecord, syncedConnection: !Keychain.allowsFirstRun,
            readableSyncedConnection: synced?.ha != nil, localIdentity: identity,
            started: UserDefaults.standard.bool(forKey: PlatformSetupPolicy.tvStartedKey),
            completed: UserDefaults.standard.bool(forKey: PlatformSetupPolicy.tvCompletedKey),
            standalone: UserDefaults.standard.bool(forKey: LocalProvider.enabledKey), recovery: recovery)
        handoff = route == .handoff
        if route != .dashboard && !PlatformSetupPolicy.recorded { UserDefaults.standard.set(true, forKey: PlatformSetupPolicy.tvStartedKey) }
        let model = AppModel.shared
        _model = State(initialValue: model)
        _ready = State(initialValue: route == .dashboard || model.isDemo && !PlatformSetupPolicy.recorded)
        if model.isDemo && !PlatformSetupPolicy.recorded {
            model.start() // Demo starts without a saved screen credential; no real client is constructed.
        } else if route == .dashboard && !PlatformSetupPolicy.recorded {
            if KeychainTelevisionRotationVault.hasRecord { model.home.waitForScreenCredential() }
            else { model.start() }
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if ready { TVRoot() }
                else { TelevisionOnboardingView(handoff: handoff && recovery == nil, recovery: recovery, fake: PlatformSetupPolicy.recorded) { ready = true } }
            }.environment(model)
                .task(id: ready) {
                    guard ready, !model.isDemo, !PlatformSetupPolicy.recorded,
                          ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1" else { return }
                    let installed = TelevisionCredentialRotation.installedBuild(
                        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                        build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0")
                    while !Task.isCancelled {
                        let pending = try? KeychainTelevisionRotationVault().load()
                        if !HouseClientMigration.isPending, let id = pending?.screenID ?? (model.home.clientInfo?.principal == .screen ? model.home.clientInfo?.screenID : nil) {
                            await rotation.attempt(config: model.config, screenID: id, installedBuild: installed,
                                current: { model.config }, suspend: { model.home.waitForScreenCredential() },
                                activate: { replacement in model.adoptPersistedScreenCredential(replacement); model.start() },
                                recovery: { reason in
                                    TelevisionConnectionStore.beginRecovery(reason, baseURL: model.config.haURL)
                                    recovery = reason; ready = false; model.suspendPairedScreen()
                                })
                        }
                        // Includes always-on TVs; a failed attempt waits for the next app launch.
                        do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    }
                }
                .onChange(of: model.home.screenRecovery) { _, reason in
                    guard let reason, !model.isDemo else { return }
                    TelevisionConnectionStore.beginRecovery(reason, baseURL: model.config.haURL)
                    recovery = reason; ready = false
                    model.suspendPairedScreen()
                }
        }
    }
}

/// 10-foot dashboard for the Siri Remote. Five areas across the top; few, large, focusable targets; the system's overscan-safe
/// margins. While the app is frontmost the Apple TV stays awake (no screensaver, no sleep) so it can be the always-on screen.
///
/// Remote: swipe / arrows move focus · Select activates · Play/Pause toggles Ambient · Menu/Back closes a sheet.
/// Idle for five minutes → Ambient. `omarchy_wall` events from Home Assistant drive Night mode and the Launch Alarm.
struct TVRoot: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var router = Router()
    @State private var night: NightState = .awake
    @State private var nightPreview = false
    @State private var lastInput = Date.now
    @FocusState private var ambientFocused: Bool
    private let u: CGFloat = 1.72
    private let idle: TimeInterval = 5 * 60

    var body: some View {
        let houseQuiet = router.workspace == .house && model.houseBoardQuiet
        let theme = houseQuiet ? Theme.houseQuiet : Theme.named(model.themeID)
        ZStack {
            if houseQuiet { Color.black.ignoresSafeArea() } else { BackdropView(model.backgrounds.current, fullBleed: router.ambient) }
            Group {
            if router.ambient {
                AmbientView(onWake: wake)
            } else {
                VStack(spacing: 14 * u) {
                    TVTopBar()
                    Group {
                        if let live = model.space.selection.live { LiveBanner(live) }
                        else if router.workspace != .house { Color.clear.frame(height: 62 * u) }
                    }
                    TVArea(onGoodnight: { router.sheet = .goodnight }).id(router.workspace).transition(.opacity)
                }
                .padding(.horizontal, 20).padding(.vertical, 6)   // on top of the system's overscan-safe area
            }
            }
            .overlay(alignment: .topTrailing) { if night.isAwake { ComfortNotice() } }
            // While night mode, the alarm or a snooze covers the screen, focus must stay on what is visible.
            .disabled(!night.isAwake)
            if night.isAwake { ScreenDimmer() }
            switch night {
            case .awake: EmptyView()
            case .alarm(let at):
                LaunchAlarmView(at: at) { night = .awake; lastInput = .now }
            case .snoozed(let until):
                SnoozedView(until: until)
            default:
                NightModeView(state: night, playsSound: !nightPreview, preview: nightPreview) { night = .awake; nightPreview = false; lastInput = .now }
            }
        }
        .onChange(of: night) { _, value in model.comfortScreenNight = !value.isAwake }
        .flightDayTypography(theme, scale: u)
        .safeAreaInset(edge: .bottom) { DemoHouseChip(night: !night.isAwake || router.workspace == .night || houseQuiet) }
        .environment(router)
        .animation(.easeOut(duration: 0.2), value: router.workspace)
        .animation(.easeInOut(duration: 0.6), value: night)
        .onMoveCommand { _ in lastInput = .now; model.home.screenInput() }
        .onPlayPauseCommand { model.home.screenInput(); if night.isAwake { router.ambient.toggle(); lastInput = .now } }
        .onOpenURL { router.handle(url: $0, model: model); lastInput = .now }
        .onChange(of: router.workspace) { _, _ in lastInput = .now }
        .onChange(of: router.sheet) { _, _ in lastInput = .now }
        .onChange(of: router.previewNight) { _, requested in
            if requested { nightPreview = true; night = .night(sound: "Off", soundURL: nil, volume: nil); router.previewNight = false }
        }
        .onChange(of: model.home.wallEvent?.id) { _, _ in
            guard let e = model.home.wallEvent else { return }
            nightPreview = false
            var next = night.applying(e, screenID: model.screen.wakeScreenID, sleepSound: model.home.sleepSound)
            // "Stay on" screens never go dark at night (goodnight, blackout, Scrub back to night); the alarm still applies.
            if model.screen.staysOnAtNight && !e.returnsToNight {
                switch next { case .night, .blackout: next = night.inAlarm ? .awake : night; default: break }
            }
            // Only a change of state closes what is open (an event for another room must not end someone's webcast).
            guard next != night else { return }
            router.sheet = nil
            night = next
        }
        .onChange(of: model.home.sleepMode) { _, sleeping in
            // Sleep mode switched from anywhere (Apple Home, Siri, another screen): follow it even if the event was missed.
            // OW_NIGHT=off (captures only): stay on the dashboard while the house is asleep.
            if ProcessInfo.processInfo.environment["OW_NIGHT"] == "off" { return }
            if sleeping, model.home.sleepApplies(to: model.screen.wakeScreenID), night.isAwake, !model.screen.staysOnAtNight { night = .night(sound: model.home.sleepSound ?? "Off", soundURL: nil, volume: model.home.sleepVolume) }
            if !sleeping, case .night = night { night = .awake }
        }
        .simultaneousGesture(TapGesture().onEnded { model.home.screenInput() })
        .onChange(of: phase) { _, p in
            model.home.screenForeground(p == .active)
            if p == .active { KeepAwake.apply(true); Task { await model.space.refreshLaunches(); await model.refreshHub() } }
        }
        .onChange(of: night) { _, _ in reportHeartbeatState() }
        .onChange(of: router.ambient) { _, _ in reportHeartbeatState() }
        .onAppear { model.home.screenForeground(phase == .active); reportHeartbeatState() }
        .task {
            KeepAwake.apply(true)
            await router.applyLaunchEnvironment(model: model)
            // Test hooks for captures: OW_NIGHT=black|clock shows night mode, OW_ALARM=<seconds until liftoff> runs the alarm,
            // OW_SNOOZE=<seconds> shows the snoozed screen (local only; nothing is sent to the house).
            let env = ProcessInfo.processInfo.environment
            if let look = env["OW_NIGHT"], look != "off" {
                if let l = NightLook(rawValue: look) { NightLook.current = l }
                night = .night(sound: "Thunderstorm", soundURL: nil, volume: 20)
            }
            if let s = env["OW_ALARM"].flatMap(Double.init) {
                #if DEBUG
                if DemoHouse.enabled, env["FD_CAPTURE_PORTFOLIO"] == "1", let client = model.home.client {
                    _ = try? await client.action("test_alarm", data: ["seconds": .number(s)])
                } else { night = .alarm(at: Date.now.addingTimeInterval(s)) }
                #else
                night = .alarm(at: Date.now.addingTimeInterval(s))
                #endif
            }
            if let s = env["OW_SNOOZE"].flatMap(Double.init) { night = .snoozed(until: Date.now.addingTimeInterval(s)) }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if night.isAwake, router.sheet == nil, !router.ambient, Date.now.timeIntervalSince(lastInput) > idle { router.ambient = true }
            }
        }
        .fullScreenCover(item: $router.sheet) { sheet in
            TVSheet(sheet: sheet).safeAreaInset(edge: .top) { if sheet != .goodnight { DemoHouseChip(night: model.home.sleepMode) } }.environment(router).environment(model).flightDayTypography(theme, scale: u)
        }
    }

    private func reportHeartbeatState() {
        model.home.screenHeartbeatState(night.inAlarm ? "alarm" : !night.isAwake ? "night" : router.ambient ? "ambient" : "day")
    }
    private func wake() { lastInput = .now; router.ambient = false }
}

struct TVSheet: View {
    let sheet: Router.Sheet
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    var body: some View {
        Group {
            switch sheet {
            case .goodnight: GoodnightFlow { router.sheet = nil }
            case .sequence: LaunchSequenceView { router.sheet = nil }
            case .settings: SettingsView { router.sheet = nil }
            case .schedule: SleepScheduleView()
            case .briefing: BriefingView { router.sheet = nil }
            case .priorities:
                VStack { PrioritiesView(); Button { router.sheet = .settings } label: { Text("Done").ofont(.secondary, .semibold).obuttonLabel(1.72) }.buttonStyle(OButtonStyle()) }
            case .launch(let l): FlightDirectorView(l) { router.sheet = nil }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(t.bg4.ignoresSafeArea())
    }
}

struct TVTopBar: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u

    @FocusState private var tab: Workspace?
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                ForEach(model.areas) { area in
                    Button { router.workspace = area } label: { Text(area.label).ofont(.bar).padding(.horizontal, 14).padding(.vertical, 10) }
                        .buttonStyle(OButtonStyle(prominent: router.workspace == area))
                        .focused($tab, equals: area)
                }
                Spacer(minLength: 12)
                TimeText("\(Fmt.dayLine(DisplayClock.now)) · \(Fmt.time(DisplayClock.now))").ofont(.bar, mono: true).foregroundStyle(t.fg2)
                Spacer(minLength: 12)
                if let weather = model.weather ?? model.home.weather { Label("\(Int(weather.temperature))°", systemImage: weather.symbol).ofont(.bar).foregroundStyle(t.fg2) }
                if let player = model.home.nowPlaying, player.isPlaying { Label(ParityRules.roomName(player.room), systemImage: "play.fill").ofont(.secondary).foregroundStyle(t.fg).lineLimit(1) }
                else if let launch = model.space.selection.headline { Text(Countdown.compact(to: launch.net)).ofont(.secondary, mono: true).foregroundStyle(t.fg) }
                ForEach(["claude", "codex"], id: \.self) { provider in
                    if let limit = model.limits.first(where: { $0.label.localizedCaseInsensitiveContains(provider) }) {
                        VStack(spacing: 3) {
                            Text("\(provider.capitalized) \(Int(limit.leftPercent))%").ofont(.eyebrow).foregroundStyle(t.fg)
                            Meter(limit.usedPercent / 100, color: limit.usedPercent >= 90 ? t.red : provider == "codex" ? t.cyn : t.yel).frame(width: 80)
                        }
                    }
                }
                Button { router.sheet = .settings } label: { Image(systemName: "gearshape").padding(10) }.buttonStyle(OButtonStyle()).accessibilityLabel("Settings")
            }
            Hairline()
        }
        .focusSection()
        .onChange(of: tab) { _, area in if let area { router.workspace = area } }
        .onChange(of: router.workspace) { _, area in if tab != nil { tab = area } }
    }
}

struct TVArea: View {
    var onGoodnight: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.uiScale) private var u

    var body: some View {
        switch router.workspace {
        case .home: TelevisionHomeView()
        case .space: MissionControlView(wide: true)
        case .house: HouseArea(wide: true).environment(\.uiScale, 1.25).frame(maxHeight: .infinity, alignment: .top)
        case .night: NightArea(wide: true).frame(maxHeight: .infinity, alignment: .top)
        case .status: StatusArea(wide: true).frame(maxHeight: .infinity, alignment: .top)
        }
    }
}

struct LiveWatchButton: View {
    let stream: Hub.Stream
    @Environment(\.openURL) private var openURL
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var body: some View {
        Button {
            if let id = stream.videoID, let app = URL(string: "youtube://www.youtube.com/watch?v=\(id)") { openURL(app) { ok in if !ok { openURL(stream.url) } } }
            else { openURL(stream.url) }
        } label: {
            HStack(spacing: 8 * u) {
                Circle().fill(t.red).frame(width: 7 * u, height: 7 * u)
                Text(stream.live ? "LIVE · Watch" : "Watch").ofont(.secondary, .semibold)
            }
            .padding(.horizontal, 14 * u).padding(.vertical, 9 * u)
        }
        .buttonStyle(OButtonStyle())
        .accessibilityLabel("Watch the live stream: \(stream.title)")
    }
}
