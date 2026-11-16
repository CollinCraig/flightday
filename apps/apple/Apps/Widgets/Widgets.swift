import SwiftUI
import WidgetKit
import AppIntents
import FlightDayCore
import FlightDayUI
#if canImport(EventKit)
import EventKit
#endif

// Shared by the iOS, macOS and watchOS widget extensions.

private let canvas = Color(hex: "0b0d14")
private let primary = Color(hex: "e6ecff"), secondary = Color(hex: "9aa5ce"), tertiary = Color(hex: "7d88b0")
private let amber = Color(hex: "ff9e64"), green = Color(hex: "9ece6a"), red = Color(hex: "f7768e"), blue = Color(hex: "7aa2f7")

private func mono(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font { Theme.tokyoNight.font(size, weight, mono: true) }

// MARK: - Next launch

struct LaunchEntry: TimelineEntry {
    let isDemo = DemoHouse.enabled
    let date: Date
    let launch: Launch?
    let pinned: Bool
    let look: String?
    let fetchedAt: Date?
}

struct LaunchProvider: TimelineProvider {
    func placeholder(in context: Context) -> LaunchEntry { LaunchEntry(date: .now, launch: nil, pinned: false, look: nil, fetchedAt: nil) }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (LaunchEntry) -> Void) {
        let network = !context.isPreview
        Task { completion(await Self.entry(at: .now, network: network)) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<LaunchEntry>) -> Void) {
        Task {
            let now = Date.now
            let first = await Self.entry(at: now, network: true)
            var entries = [first]
            // Re-evaluate the leader around T-0 and when the flight should be over, without another fetch.
            if let l = first.launch, l.precise {
                for offset: TimeInterval in [-600, 0, 1200, 3 * 3600] {
                    let at = l.net.addingTimeInterval(offset)
                    if at > now, at < now.addingTimeInterval(6 * 3600) { entries.append(await Self.entry(at: at, network: false)) }
                }
            }
            completion(Timeline(entries: entries.sorted { $0.date < $1.date }, policy: .after(now.addingTimeInterval(30 * 60))))
        }
    }

    static func entry(at date: Date, network: Bool) async -> LaunchEntry {
        async let clockRefresh: Void = network ? HouseClockRefresh.shared.refresh() : ()
        // wallhub's featured mission (fetched, or its cached copy for later timeline entries); the local rules only without it.
        let sel: MissionSelection
        if network { sel = await Hub.selectionForExtensions(now: date) }
        else if let f = Hub.cachedFeatured(maxAge: 6 * 3600) { sel = MissionSelection(featured: f, now: date) }
        else { sel = MissionSelection.select(launches: SpaceAPI.cachedLaunches()?.value ?? [], prefs: SpaceStore.storedPrefs(), hubExpected: Hub.base != nil, now: date) }
        let home = ConnectionConfig.load().home ?? SharedContainer.load(GeoPoint.self, key: "home.location.ha")
        let look = sel.headline.flatMap { HomeVisibility.assess($0, home: home) }.map { "Visible · look \($0.compass)" }
        await clockRefresh
        return LaunchEntry(date: date, launch: sel.headline, pinned: sel.isPinned, look: look, fetchedAt: nil)
    }
}

/// "T-3d 20h" while a launch is more than a day away, a ticking "T-10:32:05" inside the last day, "T+00:04:10" in flight,
/// and just the date when the time is not firm. One Text, so the sign sits tight against the digits.
struct LaunchCountdown: View {
    let launch: Launch
    let now: Date
    /// false leaves the "T-" / "T+" off (for places that draw their own).
    var signed = true
    var body: some View {
        if !launch.precise {
            Text(launch.net, format: .dateTime.month(.abbreviated).day())
        } else if launch.net.timeIntervalSince(now) > 86400 {
            Text(Countdown.compact(to: launch.net, now: now))
        } else if launch.net > now {
            Text(signed ? "T-" : "") + Text(timerInterval: now...launch.net, countsDown: true)
        } else {
            Text(signed ? "T+" : "") + Text(launch.net, style: .timer)
        }
    }
}

struct NextLaunchWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LaunchEntry

    var body: some View {
        Group {
            if let l = entry.launch {
                switch family {
                case .accessoryInline:
                    Label { Text("\(l.rocket) ") + Text(l.net, style: .relative) } icon: { Image(systemName: "flame") }
                case .accessoryCircular:
                    ZStack {
                        AccessoryWidgetBackground()
                        VStack(spacing: 0) {
                            Image(systemName: l.isLive(now: entry.date) ? "dot.radiowaves.left.and.right" : "flame").font(.system(size: 11, weight: .semibold))
                            Text(Countdown.compact(to: l.net, now: entry.date)).font(.system(size: 12, weight: .semibold, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1)
                        }.padding(4)
                    }
                case .accessoryRectangular:
                    VStack(alignment: .leading, spacing: 1) {
                        Text(l.rocket).font(.headline).lineLimit(1).widgetAccentable()
                        Text(l.mission).font(.caption).lineLimit(1)
                        LaunchCountdown(launch: l, now: entry.date).font(.system(.caption, design: .monospaced).weight(.semibold)).monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                #if os(watchOS)
                case .accessoryCorner:
                    Image(systemName: "flame").font(.system(size: 20, weight: .semibold))
                        .widgetLabel { Text("\(l.rocket) \(Countdown.compact(to: l.net, now: entry.date))") }
                #else
                case .systemMedium, .systemLarge:
                    HStack(alignment: .top, spacing: 14) {
                        VehicleSilhouette(Vehicle(l)).fill(primary.opacity(0.85)).frame(width: 40, height: 104)
                        details(l, big: true)
                    }
                #endif
                default:
                    details(l, big: false)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Image(systemName: "antenna.radiowaves.left.and.right").foregroundStyle(tertiary)
                    Text("No launch data yet").font(.system(size: 13, weight: .medium)).foregroundStyle(secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .overlay(alignment: .topTrailing) { if entry.isDemo { Text("Demo").font(.caption2).padding(3).background(.ultraThinMaterial, in: Capsule()) } }
        .containerBackground(canvas, for: .widget)
        .widgetURL(entry.launch.flatMap { URL(string: "omarchywall://watch/\($0.id)") })
    }

    private func details(_ l: Launch, big: Bool) -> some View {
        let live = l.isLive(now: entry.date)
        return VStack(alignment: .leading, spacing: big ? 5 : 3) {
            HStack(spacing: 5) {
                Text(live ? "LIVE" : entry.pinned ? "TRACKING" : "NEXT LAUNCH").font(.system(size: 10, weight: .semibold)).tracking(0.9).foregroundStyle(live ? red : tertiary)
                if entry.pinned && !live { Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(blue) }
            }
            Text(l.rocket).font(.system(size: big ? 18 : 15, weight: .semibold)).foregroundStyle(primary).lineLimit(1).minimumScaleFactor(0.8)
            Text(l.mission).font(.system(size: 12)).foregroundStyle(secondary).lineLimit(big ? 2 : 1)
            Spacer(minLength: 0)
            LaunchCountdown(launch: l, now: entry.date)
            .font(mono(big ? 26 : 20, .bold)).foregroundStyle(l.net.timeIntervalSince(entry.date) < 86400 ? amber : primary)
            .lineLimit(1).minimumScaleFactor(0.6)
            HStack(spacing: 6) {
                Text(l.status).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(l.isGo ? green : secondary)
                TimeText(Fmt.when(l.net, precise: l.precise, now: entry.date)).font(mono(10.5, .regular)).foregroundStyle(secondary)
                if big, let look = entry.look { Text(look).font(.system(size: 10.5, weight: .medium)).foregroundStyle(green).lineLimit(1) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}

struct NextLaunchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextLaunch", provider: LaunchProvider()) { NextLaunchWidgetView(entry: $0) }
            .configurationDisplayName("Next Launch")
            .description("Countdown to your tracked mission, or the next launch by your priorities.")
            #if os(watchOS)
            .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
            #elseif os(macOS)
            .supportedFamilies([.systemSmall, .systemMedium])
            #else
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
            #endif
    }
}

// MARK: - Next event (EventKit, read in the extension once the app has calendar access)

struct EventEntry: TimelineEntry {
    let isDemo = DemoHouse.enabled
    let date: Date
    let events: [AgendaEvent]
    let authorized: Bool
}

struct EventProvider: TimelineProvider {
    func placeholder(in context: Context) -> EventEntry { EventEntry(date: .now, events: [], authorized: true) }
    func getSnapshot(in context: Context, completion: @escaping @Sendable (EventEntry) -> Void) {
        let preview = context.isPreview
        Task { if !preview { await HouseClockRefresh.shared.refresh() }; completion(Self.entry(at: .now)) }
    }
    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<EventEntry>) -> Void) {
        Task {
        await HouseClockRefresh.shared.refresh()
        let now = Date.now
        let first = Self.entry(at: now)
        // One entry per upcoming event start so the widget rolls forward on its own.
        let entries = [first] + first.events.prefix(4).map { Self.entry(at: $0.start.addingTimeInterval(60)) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(30 * 60))))
        }
    }

    static func entry(at date: Date) -> EventEntry {
        if DemoHouse.enabled {
            let events = (try? DemoHouse.agenda(at: date)) ?? []
            return EventEntry(date: date, events: events.filter { $0.end > (DemoHouse.selection.now ?? date) }, authorized: true)
        }
        #if canImport(EventKit)
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return EventEntry(date: date, events: [], authorized: false) }
        let store = EKEventStore()
        let found = store.events(matching: store.predicateForEvents(withStart: date, end: date.addingTimeInterval(3 * 86400), calendars: nil))
        let events = found.filter { !$0.isAllDay && $0.startDate > date }.sorted { $0.startDate < $1.startDate }.prefix(4).map {
            AgendaEvent(id: ($0.eventIdentifier ?? "") + "\($0.startDate.timeIntervalSince1970)", title: $0.title ?? "Event", start: $0.startDate, end: $0.endDate,
                        location: $0.location ?? "", calendar: $0.calendar?.title ?? "", source: "Calendar")
        }
        return EventEntry(date: date, events: Array(events), authorized: true)
        #else
        return EventEntry(date: date, events: [], authorized: false)
        #endif
    }
}

struct NextEventWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: EventEntry
    private var isMedium: Bool {
        #if os(watchOS)
        false
        #else
        family == .systemMedium
        #endif
    }

    var body: some View {
        Group {
            if let e = entry.events.first {
                switch family {
                case .accessoryInline:
                    Label { TimeText("\(Fmt.time(e.start)) \(e.title)") } icon: { Image(systemName: "calendar") }
                case .accessoryRectangular:
                    VStack(alignment: .leading, spacing: 1) {
                        Text(e.title).font(.headline).lineLimit(1).widgetAccentable()
                        TimeText(Fmt.when(e.start, now: entry.date)).font(.system(.caption, design: .monospaced))
                        if !e.location.isEmpty { Text(e.location).font(.caption2).lineLimit(1) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                default:
                    VStack(alignment: .leading, spacing: 5) {
                        Text("NEXT").font(.system(size: 10, weight: .semibold)).tracking(0.9).foregroundStyle(tertiary)
                        Text(e.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(primary).lineLimit(2)
                        TimeText(Fmt.when(e.start, now: entry.date)).font(mono(13)).foregroundStyle(e.start.timeIntervalSince(entry.date) < 3600 ? amber : secondary)
                        if !e.location.isEmpty { Text(e.location).font(.system(size: 11)).foregroundStyle(tertiary).lineLimit(1) }
                        Spacer(minLength: 0)
                        if isMedium {
                            ForEach(entry.events.dropFirst().prefix(2)) { n in
                                HStack { TimeText(Fmt.time(n.start)).font(mono(11, .regular)).foregroundStyle(tertiary); TimeText(n.title).font(.system(size: 12)).foregroundStyle(secondary).lineLimit(1) }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Image(systemName: "calendar").foregroundStyle(tertiary)
                    Text(entry.authorized ? "Nothing coming up" : "Open Flight Day to show your calendar").font(.system(size: 13, weight: .medium)).foregroundStyle(secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .overlay(alignment: .topTrailing) { if entry.isDemo { Text("Demo").font(.caption2).padding(3).background(.ultraThinMaterial, in: Capsule()) } }
        .containerBackground(canvas, for: .widget)
    }
}

struct NextEventWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextEvent", provider: EventProvider()) { NextEventWidgetView(entry: $0) }
            .configurationDisplayName("Next Event")
            .description("Your next calendar event.")
            #if os(watchOS)
            .supportedFamilies([.accessoryRectangular, .accessoryInline])
            #elseif os(macOS)
            .supportedFamilies([.systemSmall, .systemMedium])
            #else
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
            #endif
    }
}

// MARK: - Lights (interactive)

#if !os(watchOS)
struct LightsEntry: TimelineEntry {
    let isDemo = DemoHouse.enabled
    let date: Date
    let lights: [HAEntity]
    /// nil = fine; otherwise a short reason shown instead of the list.
    let problem: String?
}

struct LightsProvider: TimelineProvider {
    func placeholder(in context: Context) -> LightsEntry { LightsEntry(date: .now, lights: [], problem: nil) }
    func getSnapshot(in context: Context, completion: @escaping @Sendable (LightsEntry) -> Void) { Task { completion(await Self.entry()) } }
    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<LightsEntry>) -> Void) {
        Task { completion(Timeline(entries: [await Self.entry()], policy: .after(.now.addingTimeInterval(10 * 60)))) }
    }
    static func entry() async -> LightsEntry {
        guard let client = try? HAClient.fromKeychain() else { return LightsEntry(date: .now, lights: [], problem: "Not connected") }
        do {
            let lights = try await client.states().filter { $0.domain == "light" && !$0.isUnavailable }.sorted { $0.name < $1.name }
            return LightsEntry(date: .now, lights: lights, problem: nil)
        } catch { return LightsEntry(date: .now, lights: [], problem: "Home is unreachable") }
    }
}

struct LightsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LightsEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("LIGHTS").font(.system(size: 10, weight: .semibold)).tracking(0.9).foregroundStyle(tertiary)
                Spacer()
                if entry.problem == nil { Text("\(entry.lights.filter(\.isOn).count) on").font(mono(10.5, .regular)).foregroundStyle(secondary) }
            }
            if let p = entry.problem {
                Text(p).font(.system(size: 13, weight: .medium)).foregroundStyle(secondary)
                Spacer(minLength: 0)
            } else {
                ForEach(entry.lights.prefix(family == .systemSmall ? 3 : 4)) { l in
                    Button(intent: ToggleLightIntent(entityID: l.entityID, demo: entry.isDemo)) {
                        HStack(spacing: 6) {
                            Image(systemName: l.isOn ? "lightbulb.fill" : "lightbulb").font(.system(size: 11)).foregroundStyle(l.isOn ? primary : tertiary)
                            Text(l.name).font(.system(size: 12, weight: .medium)).foregroundStyle(primary).lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.85)
                            Spacer(minLength: 0)
                            Capsule().fill(l.isOn ? green : Color.white.opacity(0.12)).frame(width: 20, height: 11)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(l.name), \(l.isOn ? "on" : "off")")
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .topTrailing) { if entry.isDemo { Text("Demo").font(.caption2).padding(3).background(.ultraThinMaterial, in: Capsule()) } }
        .containerBackground(canvas, for: .widget)
    }
}

struct LightsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Lights", provider: LightsProvider()) { LightsWidgetView(entry: $0) }
            .configurationDisplayName("Lights")
            .description("Toggle lights from the Home Screen.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}
#endif

// MARK: - Wake time (Watch complication / Lock Screen) with a Goodnight button

struct WakeEntry: TimelineEntry {
    let isDemo = DemoHouse.enabled
    let date: Date
    let alarm: AlarmState
}

struct WakeProvider: TimelineProvider {
    func placeholder(in context: Context) -> WakeEntry { WakeEntry(date: .now, alarm: AlarmState()) }
    func getSnapshot(in context: Context, completion: @escaping @Sendable (WakeEntry) -> Void) { Task { completion(await Self.entry()) } }
    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<WakeEntry>) -> Void) {
        Task { completion(Timeline(entries: [await Self.entry()], policy: .after(.now.addingTimeInterval(30 * 60)))) }
    }
    /// Home Assistant's weekly schedule when reachable, otherwise the wake time last set on this device.
    static func entry() async -> WakeEntry {
        var alarm = SharedContainer.load(AlarmState.self, key: "alarm.local.v1") ?? AlarmState()
        if let client = try? HAClient.fromKeychain(), let states = try? await client.states() {
            let map = Dictionary(states.map { ($0.entityID, $0) }, uniquingKeysWith: { $1 })
            alarm = WakeSchedule.next(entities: map, fallback: alarm)
        }
        return WakeEntry(date: .now, alarm: alarm)
    }
}

struct WakeWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WakeEntry
    var body: some View {
        let a = entry.alarm
        Group {
            switch family {
            case .accessoryInline:
                Label(a.enabled ? "Wake \(a.label)" : "Alarm off", systemImage: "alarm")
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        Image(systemName: a.enabled ? "alarm.fill" : "alarm").font(.system(size: 10, weight: .semibold))
                        TimeText(a.enabled ? a.timeText : "off").font(.system(size: 13, weight: .semibold, design: .rounded)).minimumScaleFactor(0.6)
                    }
                }
            case .accessoryRectangular:
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("WAKE").font(.system(size: 10, weight: .semibold))
                        TimeText(a.enabled ? a.label : "Alarm off").font(.system(.headline, design: .monospaced)).widgetAccentable()
                    }
                    Spacer(minLength: 2)
                    Button(intent: GoodnightIntent(demo: entry.isDemo)) { Image(systemName: "moon.fill") }.accessibilityLabel("Goodnight")
                }
            #if os(watchOS)
            case .accessoryCorner:
                Image(systemName: "alarm").font(.system(size: 20, weight: .semibold)).widgetLabel { TimeText(a.enabled ? a.timeText : "off") }
            #endif
            default:
                VStack(alignment: .leading, spacing: 5) {
                    Text("WAKE").font(.system(size: 10, weight: .semibold)).tracking(0.9).foregroundStyle(tertiary)
                    ClockLabel(ClockPreferences.parts(hour: a.hour, minute: a.minute)).font(mono(30, .bold)).foregroundStyle(a.enabled ? primary : tertiary)
                    Text(a.enabled ? (a.date.map { $0.formatted(.dateTime.weekday(.wide)) } ?? "Armed") : "Alarm off").font(.system(size: 12)).foregroundStyle(secondary)
                    Spacer(minLength: 0)
                    Button(intent: GoodnightIntent(demo: entry.isDemo)) { Label("Goodnight", systemImage: "moon").font(.system(size: 12, weight: .semibold)) }.tint(blue)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .overlay(alignment: .topTrailing) { if entry.isDemo { Text("Demo").font(.caption2).padding(3).background(.ultraThinMaterial, in: Capsule()) } }
        .containerBackground(canvas, for: .widget)
        .widgetURL(URL(string: "omarchywall://night"))
    }
}

struct WakeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Wake", provider: WakeProvider()) { WakeWidgetView(entry: $0) }
            .configurationDisplayName("Wake Time")
            .description("Tomorrow's launch alarm, with a Goodnight button.")
            #if os(watchOS)
            .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
            #elseif os(macOS)
            .supportedFamilies([.systemSmall])
            #else
            .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
            #endif
    }
}

// MARK: - Wake + launch (one complication: tomorrow's wake time and the countdown to the leading launch)

#if !os(macOS)
struct WakeLaunchEntry: TimelineEntry {
    let isDemo = DemoHouse.enabled
    let date: Date
    let alarm: AlarmState
    let launch: Launch?
}

struct WakeLaunchProvider: TimelineProvider {
    func placeholder(in context: Context) -> WakeLaunchEntry { WakeLaunchEntry(date: .now, alarm: AlarmState(), launch: nil) }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (WakeLaunchEntry) -> Void) {
        let network = !context.isPreview
        Task {
            // The house's alarm even for the gallery preview (one quick call on the home network), so it never shows a made-up time.
            completion(WakeLaunchEntry(date: .now, alarm: await WakeProvider.entry().alarm, launch: await LaunchProvider.entry(at: .now, network: network).launch))
        }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<WakeLaunchEntry>) -> Void) {
        Task {
            let now = Date.now
            let alarm = await WakeProvider.entry().alarm
            let first = await LaunchProvider.entry(at: now, network: true)
            var entries = [WakeLaunchEntry(date: now, alarm: alarm, launch: first.launch)]
            // Same turning points as the launch complication: around T-0 and once the flight should be over.
            if let l = first.launch, l.precise {
                for offset: TimeInterval in [-600, 0, 1200, 3 * 3600] {
                    let at = l.net.addingTimeInterval(offset)
                    if at > now, at < now.addingTimeInterval(6 * 3600) {
                        entries.append(WakeLaunchEntry(date: at, alarm: alarm, launch: await LaunchProvider.entry(at: at, network: false).launch))
                    }
                }
            }
            completion(Timeline(entries: entries.sorted { $0.date < $1.date }, policy: .after(now.addingTimeInterval(30 * 60))))
        }
    }
}

struct WakeLaunchWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WakeLaunchEntry

    private var wake: String { entry.alarm.enabled ? entry.alarm.label : "Alarm off" }

    var body: some View {
        let a = entry.alarm, l = entry.launch
        Group {
            switch family {
            case .accessoryInline:
                if let l {
                    Label { TimeText("\(a.enabled ? a.timeText : "off") · \(l.rocket) \(Countdown.compact(to: l.net, now: entry.date))") } icon: { Image(systemName: "alarm") }
                } else {
                    Label(a.enabled ? "Wake \(a.label)" : "Alarm off", systemImage: "alarm")
                }
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        TimeText(a.enabled ? a.timeText : "off").font(.system(size: 13, weight: .semibold, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1).widgetAccentable()
                        Image(systemName: "flame").font(.system(size: 8, weight: .semibold))
                        Text(l.map { Countdown.compact(to: $0.net, now: entry.date) } ?? "—").font(.system(size: 10.5, weight: .semibold, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1)
                    }
                    .padding(4)
                }
            #if os(watchOS)
            case .accessoryCorner:
                TimeText(a.enabled ? a.timeText : "off").font(.system(size: 15, weight: .semibold, design: .rounded)).widgetAccentable()
                    .widgetLabel { Text(l.map { "\($0.rocket) \(Countdown.compact(to: $0.net, now: entry.date))" } ?? "No launch data") }
            #endif
            default:   // accessoryRectangular
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Image(systemName: a.enabled ? "alarm.fill" : "alarm").font(.system(size: 11, weight: .semibold))
                        Text(wake).font(.system(.headline, design: .monospaced)).lineLimit(1).widgetAccentable()
                    }
                    if let l {
                        Text(l.rocket).font(.caption).lineLimit(1)
                        HStack(spacing: 3) {
                            Image(systemName: l.isLive(now: entry.date) ? "dot.radiowaves.left.and.right" : "flame").font(.system(size: 9, weight: .semibold))
                            LaunchCountdown(launch: l, now: entry.date).monospacedDigit()
                        }
                        .font(.system(.caption, design: .monospaced).weight(.semibold)).lineLimit(1)
                    } else {
                        Text("No launch data yet").font(.caption).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .overlay(alignment: .topTrailing) { if entry.isDemo { Text("Demo").font(.caption2).padding(3).background(.ultraThinMaterial, in: Capsule()) } }
        .containerBackground(canvas, for: .widget)
        .widgetURL(URL(string: "omarchywall://night"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((a.enabled ? "Wake \(a.label)" : "Alarm off") + (l.map { ". \($0.rocket) \($0.net > entry.date ? "launches in" : "launched") \(Countdown.compact(to: $0.net, now: entry.date))" } ?? ""))
    }
}

struct WakeLaunchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WakeLaunch", provider: WakeLaunchProvider()) { WakeLaunchWidgetView(entry: $0) }
            .configurationDisplayName("Wake & Launch")
            .description("Tomorrow's wake time and the countdown to the next launch.")
            #if os(watchOS)
            .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline, .accessoryCorner])
            #else
            .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
            #endif
    }
}
#endif

// MARK: - Briefing (weather + first event + due next + next launch)

#if !os(watchOS)
struct BriefingEntry: TimelineEntry {
    let isDemo = DemoHouse.enabled
    let date: Date
    let weather: Weather?
    let first: AgendaEvent?
    let due: [AgendaEvent]
    let launch: Launch?
}

struct BriefingProvider: TimelineProvider {
    func placeholder(in context: Context) -> BriefingEntry { BriefingEntry(date: .now, weather: nil, first: nil, due: [], launch: nil) }
    func getSnapshot(in context: Context, completion: @escaping @Sendable (BriefingEntry) -> Void) { Task { completion(await Self.entry()) } }
    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<BriefingEntry>) -> Void) {
        Task { completion(Timeline(entries: [await Self.entry()], policy: .after(.now.addingTimeInterval(30 * 60)))) }
    }
    static func entry() async -> BriefingEntry {
        async let clockRefresh: Void = HouseClockRefresh.shared.refresh()
        let home = ConnectionConfig.load().home ?? SharedContainer.load(GeoPoint.self, key: "home.location.ha")
        var weather: Weather?
        if DemoHouse.enabled, let client = try? HAClient.fromKeychain(), let states = try? await client.states() {
            weather = HouseWeather.select(entities: Dictionary(states.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new }), supplement: nil)
        } else if let home { weather = try? await SpaceAPI.weather(at: home) }
        var due: [AgendaEvent] = []
        if let client = try? HAClient.fromKeychain() {
            RolesStore.activate(origin: client.connection.baseURL); for source in RolesStore.current.roles.due where source.hasPrefix("calendar.") { due += ((try? await client.events(calendar: source, from: Calendar.current.startOfDay(for: .now), to: Date.now.addingTimeInterval(10 * 86400))) ?? []).filter { $0.end > .now } }
        }
        let first = EventProvider.entry(at: .now).events.first { Calendar.current.isDateInToday($0.start) }
        await clockRefresh
        return BriefingEntry(date: .now, weather: weather, first: first, due: due, launch: await IntentSupport.headline())
    }
}

struct BriefingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: BriefingEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let w = entry.weather {
                    Image(systemName: w.symbol).font(.system(size: 18)).symbolRenderingMode(.hierarchical).foregroundStyle(primary)
                    Text("\(Int(w.temperature.rounded()))°").font(mono(22, .bold)).foregroundStyle(primary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(w.condition).font(.system(size: 12, weight: .semibold)).foregroundStyle(primary)
                        if let h = w.high, let l = w.low { Text("H \(Int(h.rounded()))° L \(Int(l.rounded()))°").font(mono(10.5, .regular)).foregroundStyle(secondary) }
                    }
                } else {
                    Text("TODAY").font(.system(size: 10, weight: .semibold)).tracking(0.9).foregroundStyle(tertiary)
                }
                Spacer(minLength: 0)
            }
            if let w = entry.weather, family == .systemLarge { Text(w.summary).font(.system(size: 11.5)).foregroundStyle(secondary).lineLimit(2) }
            if let e = entry.first {
                HStack(spacing: 6) { TimeText(Fmt.time(e.start)).font(mono(11.5)).foregroundStyle(amber); TimeText(e.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(primary).lineLimit(1) }
            }
            ForEach(entry.due.prefix(family == .systemLarge ? 4 : 1)) { d in
                HStack(spacing: 6) {
                    Text("DUE").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(tertiary)
                    Text(d.plainTitle).font(.system(size: 12.5)).foregroundStyle(secondary).lineLimit(1)
                    Spacer(minLength: 2)
                    TimeText(d.dueLabel(now: entry.date)).font(mono(10.5, .regular)).foregroundStyle(secondary)
                }
            }
            Spacer(minLength: 0)
            if let l = entry.launch {
                HStack(spacing: 6) {
                    Text(l.rocket).font(.system(size: 12, weight: .medium)).foregroundStyle(primary).lineLimit(1)
                    Spacer(minLength: 2)
                    HStack(spacing: 1) { LaunchCountdown(launch: l, now: entry.date) }
                        .font(mono(12)).foregroundStyle(l.net.timeIntervalSince(entry.date) < 86400 ? amber : primary).multilineTextAlignment(.trailing).frame(maxWidth: 110, alignment: .trailing)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { WallpaperWidgetCaption(date: entry.date) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .topTrailing) { if entry.isDemo { Text("Demo").font(.caption2).padding(3).background(.ultraThinMaterial, in: Capsule()) } }
        .containerBackground(for: .widget) { WallpaperWidgetBackground(date: entry.date) }
        .widgetURL(URL(string: "omarchywall://briefing"))
    }
}

struct BriefingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Briefing", provider: BriefingProvider()) { BriefingWidgetView(entry: $0) }
            .configurationDisplayName("Morning Briefing")
            .description("Weather, your first event, what is due next and the next launch.")
            .supportedFamilies([.systemMedium, .systemLarge])
    }
}
#endif
