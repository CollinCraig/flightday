import SwiftUI
import FlightDayCore
#if !os(watchOS)
import AVFoundation
#endif

public struct SoloFlightLabel: View {
    public init() {}
    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ThemeCopy.text("connection.mode.standalone"))
                .accessibilityLabel(ThemeCopy.text("connection.mode.standalone.a11y"))
            Text(ThemeCopy.text("connection.mode.standalone.subtitle")).font(.caption)
        }
    }
}

public struct MissionLogView: View {
    public init() {}
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(ThemeCopy.text("about.whats_new.page_title")).font(.title.bold())
                    .accessibilityLabel(ThemeCopy.text("about.whats_new.page_title.a11y"))
                Text(ThemeCopy.text("about.whats_new.page_title.subtitle"))
                Text("In development · not yet released").font(.caption)
                Text("Systems check, Caution and Warning explain what needs attention. Flight Log shows your last 7 mornings.")
                Text("Space has sourced anniversaries. Notice sound is optional and stays off at night and on bedroom screens.")
            }.padding()
        }.accessibilityIdentifier("mission-log")
    }
}

public struct NoticeSoundSettings: View {
    @AppStorage("flightday.noticeSound") private var enabled = false
    public init() {}
    private var unavailable: Bool {
        #if os(watchOS)
        true
        #else
        false
        #endif
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(ThemeCopy.text("settings.sounds.notice"), selection: $enabled) {
                Text("Off").tag(false)
                Text("Quindar tone").tag(true)
            }
            .accessibilityIdentifier("notice-sound")
            .disabled(unavailable)
            #if os(watchOS)
            Text("Notice sound playback is unavailable on Apple Watch").font(.caption)
            #endif
            Text(ThemeCopy.text("settings.sounds.notice.subtitle")).font(.caption)
        }
    }
}

public struct SpaceAnniversaryLine: View {
    @Environment(AppModel.self) private var model
    public init() {}
    public var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if RolesStore.current.modules.space, !model.home.sleepMode, !model.comfortScreenNight,
               let entry = FlightDayThemeAssets.anniversary(on: model.isDemo ? DemoHouse.now : context.date) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(ThemeCopy.format("briefing.on_this_day", ["year": String(entry.year), "event": entry.event]))
                    Link("Source: " + entry.source, destination: entry.sourceURL).font(.caption)
                }.accessibilityIdentifier("space-on-this-day")
            }
        }
    }
}

public struct CommsView: View {
    @Environment(AppModel.self) private var model
    public init() {}
    private var notices: [FlightDayModel.Line] {
        let now = model.isDemo ? DemoHouse.now : Date.now
        let publicIDs = Set(model.home.lines.map(\.id))
        let rows = model.home.integrationLines(on: "home", now: now) + model.home.integrationLines(on: "briefing", now: now)
        return Dictionary(rows.filter { publicIDs.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            .values.sorted { $0.id < $1.id }
    }
    public var body: some View {
        if !model.home.sleepMode, !model.comfortScreenNight {
            Tile(ThemeCopy.text("notices.title"), fill: false, accessibilityTitle: ThemeCopy.text("notices.title.a11y")) {
                Text(ThemeCopy.text("notices.title.subtitle")).ofont(.secondary)
                if notices.isEmpty { Text("No notices reported").ofont(.secondary) }
                ForEach(notices) { line in TimeText(line.text).ofont(.body) }
            }
            .accessibilityLabel(ThemeCopy.text("notices.title.a11y"))
            .accessibilityIdentifier("comms")
            .modifier(NoticeCue())
        }
    }
}

/// A single player across Home/briefing/Status prevents duplicate cues for the same model update.
@MainActor private final class NoticeTonePlayer {
    static let shared = NoticeTonePlayer()
    #if !os(watchOS)
    private var player: AVAudioPlayer?
    #endif
    func reset() { initialised = false; fingerprints.removeAll(); stop() }
    func stop() {
        #if !os(watchOS)
        player?.stop(); player = nil
        #endif
    }
    func observe(_ lines: [FlightDayModel.Line], allowed: Bool, now: Date) {
        // Use a bounded fingerprint instead of retaining private text in persistent storage.
        let current = Set(lines.map { $0.id + "|" + $0.text + "|" + String($0.postedAt?.timeIntervalSince1970 ?? 0) })
        let fresh = lines.contains { line in
            !fingerprints.contains(line.id + "|" + line.text + "|" + String(line.postedAt?.timeIntervalSince1970 ?? 0)) &&
            line.person == nil && !line.highPriority && line.until > now &&
            line.show.contains(where: { ["home", "briefing"].contains($0) }) &&
            line.postedAt.map { (0...60).contains(now.timeIntervalSince($0)) } == true
        }
        let initial = !initialised
        initialised = true; fingerprints = current
        guard allowed else { stop(); return }
        guard !initial, fresh else { return }
        #if !os(watchOS)
        guard let url = FlightDayThemeAssets.noticeToneURL else { return }
        player = try? AVAudioPlayer(contentsOf: url)
        player?.volume = 1 // Asset peak is already −18 dBFS; do not alter device volume/session.
        player?.play()
        #endif
    }
    private var fingerprints: Set<String> = []
    private var initialised = false
}

struct NoticeCue: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router: Router?
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("flightday.noticeSound") private var enabled = false
    private var allowed: Bool {
        FlightDayThemeAssets.mayPlayNotice(optedIn: enabled, sleepMode: model.home.sleepMode,
            bedroom: RolesStore.current.isBedroomScreen(model.screen.wakeScreenID),
            quietScreen: model.comfortScreenNight || router?.workspace == .night || router?.previewNight == true,
            alarm: model.home.launchInProgress || router?.alarmAt != nil || router?.snoozedUntil != nil || router?.sheet == .sequence,
            foreground: scenePhase == .active, connected: model.home.status.isConnected && model.home.entities["input_boolean.sleep_mode"]?.state == "off",
            hour: Calendar.current.component(.hour, from: .now))
    }
    func body(content: Content) -> some View {
        content
            .onChange(of: model.home.lines, initial: true) { _, lines in
                let now = Date.now
                let ids = Set((model.home.integrationLines(on: "home", now: now) + model.home.integrationLines(on: "briefing", now: now)).map(\.id))
                NoticeTonePlayer.shared.observe(lines.filter { ids.contains($0.id) }, allowed: allowed, now: now)
            }
            .onChange(of: model.home.status.isConnected) { _, connected in if !connected { NoticeTonePlayer.shared.reset() } }
            .onChange(of: allowed) { _, value in if !value { NoticeTonePlayer.shared.stop() } }
            .onDisappear { NoticeTonePlayer.shared.stop() }
    }
}
