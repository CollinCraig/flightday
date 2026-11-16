import SwiftUI
import FlightDayCore

// MARK: - Navigation shared by every platform

/// The five areas, the same on every platform. (Ambient is the idle state, not an area.)
public enum Workspace: String, CaseIterable, Identifiable, Sendable {
    case home, space, house, night, status
    public var id: String { rawValue }
    public var label: String { rawValue.capitalized }
    public var symbol: String {
        switch self {
        case .home: "house"
        case .space: "globe.americas"
        case .house: "lightbulb"
        case .night: "moon"
        case .status: "gauge.with.dots.needle.33percent"
        }
    }
}

@MainActor @Observable
public final class Router {
    public enum Sheet: Identifiable, Hashable {
        case goodnight, sequence, settings, priorities, briefing, schedule
        /// Flight Director for one launch (pre-launch board, then the webcast once it is live).
        case launch(Launch)
        public var id: String {
            switch self {
            case .goodnight: "goodnight"
            case .sequence: "sequence"
            case .settings: "settings"
            case .schedule: "schedule"
            case .priorities: "priorities"
            case .briefing: "briefing"
            case .launch(let l): "launch-\(l.id)"
            }
        }
    }
    public var sheet: Sheet?
    public var workspace: Workspace = .home
    /// Idle state: full-bleed background, clock, next event. Any input leaves it.
    public var ambient = false
    /// When the launch sequence is a real alarm, the moment of liftoff (nil = preview).
    public var alarmAt: Date?
    /// While the alarm is snoozed: when its one-minute countdown starts.
    public var snoozedUntil: Date?
    /// Launch selected in the manifest (the globe flies to its pad).
    public var selectedLaunchID: String?
    public var settingsField: String?
    public var previewNight = false
    public init() {}

    /// Kiosk start: OW_OPEN=omarchywall://ambient (or mission, goodnight, watch/<id>, …) opens that view at launch and
    /// OW_TRACK=<launch id | next> pins a mission. Passed in the launch environment; never needed in normal use.
    public func applyLaunchEnvironment(model: AppModel) async {
        let env = ProcessInfo.processInfo.environment
        if let field = env["OW_SETTINGS_FIELD"] { settingsField = field }
        // OW_AMBIENT=still|animated|live sets this screen's ambient style for the run.
        if let a = env["OW_AMBIENT"], ["still", "animated", "wallpaper", "stream", "live"].contains(a) { model.screen.ambient = a }
        // OW_BRIGHTNESS=0…100 sets this screen's brightness for the run (100 clears it).
        if let b = env["OW_BRIGHTNESS"].flatMap(Int.init) { model.screen.brightness = b >= 100 ? nil : max(0, b) }
        guard env["OW_OPEN"] != nil || env["OW_TRACK"] != nil || env["OW_ALARM"] != nil || env["OW_SNOOZE"] != nil else { return }
        try? await Task.sleep(for: .milliseconds(900))
        // Captures only: OW_ALARM=<seconds to liftoff> opens the alarm, OW_SNOOZE=<seconds> the snoozed screen. Local; nothing is
        // sent. Handheld screens only: Apple TV runs these in its own night state (TVRoot).
        #if !os(tvOS)
        if let s = env["OW_ALARM"].flatMap(Double.init) {
            #if DEBUG
            if DemoHouse.enabled, env["FD_CAPTURE_PORTFOLIO"] == "1", let client = model.home.client {
                _ = try? await client.action("test_alarm", data: ["seconds": .number(s)])
                // Explicit local Demo preview also works on personal screens not enrolled for house alarms.
                snoozedUntil = nil; alarmAt = DemoHouse.now.addingTimeInterval(s); sheet = .sequence
            } else { apply(WallEvent(.launchSequence(at: Date.now.addingTimeInterval(s)))) }
            #else
            apply(WallEvent(.launchSequence(at: Date.now.addingTimeInterval(s))))
            #endif
        }
        if let s = env["OW_SNOOZE"].flatMap(Double.init) { alarmAt = nil; snoozedUntil = Date.now.addingTimeInterval(s); sheet = .sequence }
        #endif
        if let id = env["OW_TRACK"], let l = model.space.launches.first(where: { $0.id == id }) ?? (id == "next" ? model.space.selection.headline : nil) { model.space.track(l) }
        if let s = env["OW_OPEN"], let url = URL(string: s) { handle(url: url, model: model) }
    }

    /// Handheld screens (iPhone, Mac, Watch): the alarm arrives as the launch-sequence sheet when the house names this
    /// screen (or names none); Snooze turns that sheet into the snoozed screen, I'm up jumps to the briefing and Scrub
    /// closes it. A control from elsewhere never opens a sheet that is not up.
    public func apply(_ e: WallEvent, screenID: String = ScreenPrefs.deviceID, now: Date = .now) {
        let showingAlarm = sheet == .sequence && (alarmAt != nil || snoozedUntil != nil)
        switch e.action {
        case .launchSequence(let at):
            if !e.advanced, let current = alarmAt, abs(current.timeIntervalSince(at)) < 5, sheet == .sequence { return }
            if let screen = RolesStore.current.screen(screenID), !screen.alarm { return }
            if !e.targets(screenID) && !e.targets(RolesStore.current.screen(screenID)?.legacy_id ?? screenID) { return }
            snoozedUntil = nil; alarmAt = at; sheet = .sequence
        case .up:
            guard showingAlarm else { return }
            if snoozedUntil != nil || (alarmAt?.timeIntervalSince(now) ?? 0) > -7 { alarmAt = now.addingTimeInterval(-7) }
            snoozedUntil = nil
        case .snooze(let until):
            guard showingAlarm else { return }
            alarmAt = nil; snoozedUntil = until
        case .wakeDelayed, .wakeCancelled:
            guard showingAlarm, e.returnsToNight else { return }
            alarmAt = nil; snoozedUntil = nil; sheet = nil; workspace = .night; ambient = false; previewNight = true
        case .scrub:
            guard showingAlarm else { alarmAt = nil; snoozedUntil = nil; return }
            alarmAt = nil; snoozedUntil = nil; sheet = nil
        default: break
        }
    }

    public func handle(url: URL, model: AppModel) {
        guard url.scheme == "omarchywall" else { return }
        switch url.host {
        case "configure": model.handle(url: url)
        case "goodnight": sheet = .goodnight
        case "sequence": sheet = .sequence
        case "settings": sheet = .settings
        case "schedule": sheet = .schedule
        case "home": workspace = .home; ambient = false
        case "space", "mission": workspace = .space; ambient = false
        case "house": workspace = .house; ambient = false
        case "night": workspace = .night; ambient = false
        case "status", "machines": workspace = .status; ambient = false
        case "ambient": ambient = true
        case "priorities": sheet = .priorities
        case "briefing": sheet = .briefing
        case "launch", "watch":
            workspace = .space; ambient = false
            let id = url.lastPathComponent
            if let l = model.space.launches.first(where: { $0.id == id }) ?? model.space.selection.headline { sheet = .launch(l) }
        default: break
        }
    }
}

// MARK: - Buttons

public struct OButtonStyle: ButtonStyle {
    var prominent: Bool
    var tint: Color?
    var padded: Bool
    public init(prominent: Bool = false, tint: Color? = nil, padded: Bool = false) { self.prominent = prominent; self.tint = tint; self.padded = padded }
    public func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration, prominent: prominent, tint: tint, padded: padded) }

    struct Inner: View {
        let configuration: Configuration
        let prominent: Bool
        let tint: Color?
        let padded: Bool
        @Environment(\.theme) private var t
        @Environment(\.uiScale) private var u
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let c = tint ?? t.acc
            let night = t.id == "goodnight-night"
            let shape = RoundedRectangle(cornerRadius: (t.surface == .glass ? 14 : 8) * min(u, 1.6), style: .continuous)
            configuration.label
                .padding(.horizontal, padded ? 12 : 0).padding(.vertical, padded ? 10 : 0)
                .frame(minHeight: padded ? 44 : nil)
                .foregroundStyle(night ? t.fg2 : prominent ? t.onAcc : t.fg2)
                .background(night ? Color.black : prominent ? c : (focused ? t.sel : t.bg2.opacity(0.72)), in: shape)
                .overlay(shape.strokeBorder(focused ? (night ? t.fg : t.acc) : (prominent && !night ? .clear : t.line), lineWidth: focused ? 3 : 1))
                .scaleEffect(night ? 1 : configuration.isPressed ? 0.98 : (focused ? 1.02 : 1))
                .opacity(enabled ? 1 : 0.45)
                .shadow(color: focused ? Color.black.opacity(0.5) : .clear, radius: 10 * u, y: 4 * u)
                .animation(.easeOut(duration: 0.14), value: focused)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

public extension View {
    /// Standard padded label for `OButtonStyle` buttons.
    /// Standard button padding. The label keeps to one line at its natural width, so it is never broken mid-word.
    func obuttonLabel(_ u: CGFloat) -> some View { lineLimit(1).fixedSize(horizontal: true, vertical: false).padding(.horizontal, 12 * u).padding(.vertical, 8 * u) }
}

/// Row highlight that also works with the tvOS focus engine and keyboard focus. `selected` shows the small status pill.
public struct RowButtonStyle: ButtonStyle {
    var selected: Bool
    public init(selected: Bool = false) { self.selected = selected }
    public func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration, selected: selected) }
    struct Inner: View {
        let configuration: Configuration
        let selected: Bool
        @Environment(\.theme) private var t
        @Environment(\.uiScale) private var u
        @Environment(\.isFocused) private var focused
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8 * min(u, 1.6), style: .continuous)
            configuration.label
                .padding(.horizontal, 8 * u)
                .background((focused || selected ? t.sel.opacity(focused ? 1 : 0.6) : configuration.isPressed ? t.sel.opacity(0.5) : .clear), in: shape)
                .overlay(shape.strokeBorder(focused ? t.acc : .clear, lineWidth: 3))
                .overlay(alignment: .leading) { if selected { Capsule().fill(t.acc).frame(width: 3 * u).padding(.vertical, 10 * u) } }
                .scaleEffect(focused ? 1.02 : 1)
                .animation(.easeOut(duration: 0.14), value: focused)
                .padding(.horizontal, -8 * u)
        }
    }
}

/// Slim "Watch" pill — opens the Flight Director / webcast on this device.
public struct WatchPill: View {
    let launch: Launch
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init(_ launch: Launch) { self.launch = launch }
    public var body: some View {
        let live = launch.isLive()
        Button { router.sheet = .launch(launch) } label: {
            Label(live ? "Watch live" : "Watch", systemImage: "play.fill")
                .ofont(.chip, .semibold).labelStyle(.titleAndIcon)
                .padding(.horizontal, 10 * u).padding(.vertical, 5 * u)
        }
        .buttonStyle(OButtonStyle(prominent: live, tint: live ? t.red : nil))
        .clipShape(Capsule())
        .accessibilityLabel("Watch \(launch.rocket) \(launch.mission)")
    }
}

// MARK: - Vehicle silhouettes

public enum Vehicle: Sendable {
    case starship, falcon9, falconHeavy, newGlenn, vulcan, electron, sls, generic

    public init(_ l: Launch) {
        let n = l.rocket.lowercased() + " " + l.name.lowercased()
        self = if n.contains("starship") { .starship }
        else if n.contains("falcon heavy") { .falconHeavy }
        else if n.contains("falcon") { .falcon9 }
        else if n.contains("new glenn") { .newGlenn }
        else if n.contains("vulcan") || n.contains("atlas") { .vulcan }
        else if n.contains("electron") { .electron }
        else if n.contains("sls") || n.contains("space launch system") { .sls }
        else { .generic }
    }
}

/// Monochrome launch-vehicle silhouette drawn to scale-ish inside its bay (bottom-aligned).
public struct VehicleSilhouette: Shape {
    let vehicle: Vehicle
    public init(_ vehicle: Vehicle) { self.vehicle = vehicle }

    public func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height, cx = r.midX, base = r.maxY

        /// A core stage: straight body with an ogive nose; `fairing` widens the top section.
        func core(x: CGFloat, width: CGFloat, height: CGFloat, nose: CGFloat, fairing: CGFloat = 0, fairingLen: CGFloat = 0) {
            let top = base - height
            let hw = width / 2, fw = hw + fairing
            p.move(to: CGPoint(x: x - hw, y: base))
            if fairing > 0 {
                p.addLine(to: CGPoint(x: x - hw, y: top + nose + fairingLen))
                p.addLine(to: CGPoint(x: x - fw, y: top + nose + fairingLen - fairing * 1.6))
                p.addLine(to: CGPoint(x: x - fw, y: top + nose))
                p.addQuadCurve(to: CGPoint(x: x, y: top), control: CGPoint(x: x - fw, y: top + nose * 0.25))
                p.addQuadCurve(to: CGPoint(x: x + fw, y: top + nose), control: CGPoint(x: x + fw, y: top + nose * 0.25))
                p.addLine(to: CGPoint(x: x + fw, y: top + nose + fairingLen - fairing * 1.6))
                p.addLine(to: CGPoint(x: x + hw, y: top + nose + fairingLen))
            } else {
                p.addLine(to: CGPoint(x: x - hw, y: top + nose))
                p.addQuadCurve(to: CGPoint(x: x, y: top), control: CGPoint(x: x - hw, y: top + nose * 0.2))
                p.addQuadCurve(to: CGPoint(x: x + hw, y: top + nose), control: CGPoint(x: x + hw, y: top + nose * 0.2))
            }
            p.addLine(to: CGPoint(x: x + hw, y: base))
            p.closeSubpath()
        }
        func fin(x: CGFloat, y: CGFloat, dx: CGFloat, dy: CGFloat) {
            p.move(to: CGPoint(x: x, y: y - dy))
            p.addLine(to: CGPoint(x: x + dx, y: y))
            p.addLine(to: CGPoint(x: x, y: y))
            p.closeSubpath()
        }

        switch vehicle {
        case .starship:
            let bw = w * 0.2
            core(x: cx, width: bw, height: h * 0.98, nose: h * 0.13)
            for s: CGFloat in [-1, 1] {
                fin(x: cx + s * bw / 2, y: base - h * 0.60, dx: s * w * 0.09, dy: h * 0.10)   // aft flaps
                fin(x: cx + s * bw / 2, y: base - h * 0.84, dx: s * w * 0.06, dy: h * 0.06)   // forward flaps
                p.addRect(CGRect(x: cx + s * bw / 2 - (s < 0 ? w * 0.07 : 0), y: base - h * 0.565, width: w * 0.07, height: h * 0.012)) // grid fins
            }
        case .falcon9:
            let bw = w * 0.11
            core(x: cx, width: bw, height: h * 0.84, nose: h * 0.09, fairing: w * 0.025, fairingLen: h * 0.13)
            for s: CGFloat in [-1, 1] { fin(x: cx + s * bw / 2, y: base, dx: s * w * 0.07, dy: h * 0.09) }
        case .falconHeavy:
            let bw = w * 0.11
            core(x: cx, width: bw, height: h * 0.84, nose: h * 0.09, fairing: w * 0.025, fairingLen: h * 0.13)
            for s: CGFloat in [-1, 1] { core(x: cx + s * (bw + w * 0.01), width: bw, height: h * 0.56, nose: h * 0.06) }
        case .newGlenn:
            let bw = w * 0.2
            core(x: cx, width: bw, height: h * 0.96, nose: h * 0.12)
            for s: CGFloat in [-1, 1] {
                fin(x: cx + s * bw / 2, y: base, dx: s * w * 0.08, dy: h * 0.13)
                fin(x: cx + s * bw / 2, y: base - h * 0.50, dx: s * w * 0.05, dy: h * 0.04)
            }
        case .vulcan:
            let bw = w * 0.15
            core(x: cx, width: bw, height: h * 0.78, nose: h * 0.10, fairing: w * 0.02, fairingLen: h * 0.16)
            for s: CGFloat in [-1, 1] { core(x: cx + s * (bw / 2 + w * 0.035), width: w * 0.055, height: h * 0.28, nose: h * 0.04) }
        case .electron:
            core(x: cx, width: w * 0.1, height: h * 0.62, nose: h * 0.09)
            for s: CGFloat in [-1, 1] { fin(x: cx + s * w * 0.05, y: base, dx: s * w * 0.05, dy: h * 0.06) }
        case .sls:
            let bw = w * 0.16
            core(x: cx, width: bw, height: h * 0.92, nose: h * 0.16)
            for s: CGFloat in [-1, 1] { core(x: cx + s * (bw / 2 + w * 0.045), width: w * 0.075, height: h * 0.56, nose: h * 0.05) }
        case .generic:
            let bw = w * 0.13
            core(x: cx, width: bw, height: h * 0.7, nose: h * 0.1)
            for s: CGFloat in [-1, 1] { fin(x: cx + s * bw / 2, y: base, dx: s * w * 0.07, dy: h * 0.08) }
        }
        return p
    }
}

public struct VehicleBay: View {
    let launch: Launch
    var width: CGFloat = 40
    var height: CGFloat = 58
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init(_ launch: Launch, width: CGFloat = 40, height: CGFloat = 58) { self.launch = launch; self.width = width; self.height = height }
    public var body: some View {
        VehicleSilhouette(Vehicle(launch))
            .fill(t.fg2.opacity(0.82))
            .padding(.top, 3 * u)
            .frame(width: width * u, height: height * u)
            .overlay(alignment: .bottom) { Rectangle().fill(t.line).frame(height: 1) }
            .accessibilityHidden(true)
    }
}

// MARK: - Launch chips

public struct LaunchChips: View {
    let launch: Launch
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init(_ launch: Launch) { self.launch = launch }
    public var body: some View {
        HStack(spacing: 5 * u) {
            if launch.isLive() { Chip("LIVE", color: t.red, filled: true, dot: true) }
            else { Chip(launch.status, color: launch.isGo ? t.grn : launch.isHold ? t.red : nil).accessibilityLabel("Status \(launch.statusName)") }
            if model.space.isTracked(launch) { Chip("Tracking", color: t.acc) }
            if let v = model.visibility(of: launch) {
                Chip("Visible \(v.compass) · T+\(v.clearsHorizonAt)s", color: t.grn).accessibilityLabel("Visible from home, look \(v.compass)")
            }
        }
    }
}

// MARK: - LIVE banner

public struct LiveBanner: View {
    let launch: Launch
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    @Environment(\.calm) private var calm
    @State private var pulse = false

    public init(_ launch: Launch) { self.launch = launch }

    public var body: some View {
        Button { router.sheet = .launch(launch) } label: {
            HStack(spacing: 10 * u) {
                HStack(spacing: 5 * u) {
                    Circle().fill(t.red).frame(width: 7 * u, height: 7 * u).opacity(pulse ? 0.35 : 1)
                    Text("LIVE").ofont(.eyebrow, .bold).foregroundStyle(t.red)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10 * u) {
                        Text("\(launch.rocket) · \(launch.mission)").ofont(.secondary, .semibold).foregroundStyle(t.fg2).lineLimit(1).fixedSize()
                        Text(launch.isInFlight ? "in flight" : launch.statusName.lowercased()).ofont(.chip).foregroundStyle(t.fg).lineLimit(1).fixedSize()
                    }
                    Text(launch.rocket).ofont(.secondary, .semibold).foregroundStyle(t.fg2).lineLimit(1)
                }
                Spacer(minLength: 0)
                CountdownText(to: launch.net).ofont(.secondary, .semibold, mono: true).foregroundStyle(t.fg2)
                Label("Watch ›", systemImage: "play.fill").ofont(.button).labelStyle(.titleAndIcon).foregroundStyle(t.fg2)
            }
            .padding(.horizontal, 14 * u)
            .padding(.vertical, 8 * u)
            .frame(maxWidth: .infinity)
            .background(t.red.opacity(0.12), in: RoundedRectangle(cornerRadius: t.radius * min(u, 1.6), style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: t.radius * min(u, 1.6), style: .continuous).strokeBorder(t.red.opacity(0.45), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .onAppear { if !calm { withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { pulse = true } } }
        .accessibilityLabel("Live now: \(launch.rocket), \(launch.mission). Watch")
    }
}

// MARK: - Launch control (hero)

public struct LaunchControlTile: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var clockSize: CGFloat
    public init(clockSize: CGFloat = 60) { self.clockSize = clockSize }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { ctx in
            let sel = model.space.selection(at: ctx.date)
            Tile("") {
                Chip("offline", color: t.org).opacity(sel.offline ? 1 : 0).accessibilityHidden(!sel.offline)
                let alarm = model.home.alarm
                Chip("Alarm \(alarm.timeText)").opacity(alarm.enabled ? 1 : 0).accessibilityHidden(!alarm.enabled)
            } content: {
                VStack(alignment: .leading, spacing: 12 * u) {
                    GeometryReader { geometry in
                        FixedScreenClock(ClockPreferences.parts(DisplayClock.now), size: min(clockSize * u, geometry.size.width / 5.8))
                            .frame(width: geometry.size.width, height: clockSize * u * 1.4, alignment: .topLeading)
                    }.frame(height: clockSize * u * 1.4).foregroundStyle(t.fg2)
                    Text(Fmt.dayLine(ctx.date)).ofont(.body, .medium).foregroundStyle(t.fg2)
                        .lineLimit(1).frame(height: 26 * u, alignment: .leading)
                    Text((model.weather ?? model.home.weather).map { "\(Int($0.temperature.rounded()))\($0.unit) \($0.condition)" } ?? "")
                        .ofont(.chip).foregroundStyle(t.fg).lineLimit(1)
                        .frame(height: 22 * u, alignment: .leading)
                    Hairline()
                    if let l = sel.focus ?? sel.headline {
                        HeroLaunch(launch: l, now: ctx.date)
                    } else {
                        Standby("antenna.radiowaves.left.and.right", "No launch data yet", model.space.errors["launches"] ?? "")
                    }
                    if !sel.secondary.isEmpty {
                        HStack(spacing: 6 * u) {
                            ForEach(sel.secondary.prefix(3)) { l in
                                Button { router.sheet = .launch(l) } label: {
                                    Chip("\(l.rocket) · \(Countdown.compact(to: l.net, now: ctx.date))", color: l.isLive(now: ctx.date) ? t.red : nil, dot: l.isLive(now: ctx.date))
                                        // A finger-sized target around the small chip (the chip itself stays compact).
                                        .frame(minHeight: 44 * min(u, 1)).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(l.rocket), \(l.mission), \(l.isLive(now: ctx.date) ? "live now" : Fmt.when(l.net, precise: l.precise))")
                                .accessibilityHint("Opens this launch")
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    if let ev = model.agenda.next {
                        HStack(spacing: 8 * u) {
                            Text("NEXT").ofont(.eyebrow, .semibold).tracking(1.1 * u).foregroundStyle(t.mut)
                            Text(ev.title).ofont(.secondary, .medium).foregroundStyle(t.fg2).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer(minLength: 4 * u)
                            TimeText(Fmt.when(ev.start)).ofont(.chip, .regular, mono: true).foregroundStyle(t.fg)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

struct HeroLaunch: View {
    let launch: Launch
    let now: Date
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u

    var body: some View {
        HStack(alignment: .top, spacing: 14 * u) {
            VehicleBay(launch, width: 44, height: 92)
            VStack(alignment: .leading, spacing: 6 * u) {
                HStack(spacing: 7 * u) {
                    AgencyBadge(launch)
                    Text(launch.rocket).ofont(.title, .semibold).foregroundStyle(t.fg2).lineLimit(1)
                }
                Text(launch.mission).ofont(.secondary).foregroundStyle(t.fg).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if launch.precise {
                    CountdownText(to: launch.net).ofont(.count, .bold, mono: true).foregroundStyle(t.countdownColor(launch.net, now: now)).minimumScaleFactor(0.5).lineLimit(1)
                } else {
                    TimeText("NET \(Fmt.when(launch.net, precise: false))").ofont(.title, .bold, mono: true).foregroundStyle(t.fg2)
                }
                TimeText("\(launch.pad.isEmpty ? launch.location : launch.pad) · \(Fmt.when(launch.net, precise: launch.precise))").ofont(.chip).foregroundStyle(t.fg).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                LaunchChips(launch)
                HStack(spacing: 8 * u) {
                    WatchPill(launch)
                    TrackButton(launch)
                }
                .padding(.top, 2 * u)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

public struct TrackButton: View {
    let launch: Launch
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init(_ launch: Launch) { self.launch = launch }
    public var body: some View {
        let on = model.space.isTracked(launch)
        Button { if on { model.space.untrack() } else { model.space.track(launch) } } label: {
            Label(on ? "Tracking" : "Track", systemImage: on ? "pin.fill" : "pin")
                .ofont(.chip, .semibold).labelStyle(.titleAndIcon)
                .padding(.horizontal, 10 * u).padding(.vertical, 5 * u)
        }
        .buttonStyle(OButtonStyle(prominent: on))
        .clipShape(Capsule())
        .accessibilityHint(on ? "Stops tracking this launch" : "Makes this launch lead the dashboard, widgets and Live Activity")
    }
}

// MARK: - Launch manifest

public struct ManifestRow: View {
    let launch: Launch
    var compact = false
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init(_ launch: Launch, compact: Bool = false) { self.launch = launch; self.compact = compact }

    public var body: some View {
        HStack(alignment: .center, spacing: 12 * u) {
            VehicleBay(launch, width: compact ? 30 : 40, height: compact ? 44 : 58)
            VStack(alignment: .leading, spacing: 4 * u) {
                HStack(spacing: 6 * u) {
                    AgencyBadge(launch)
                    Text(launch.rocket).ofont(compact ? 13.5 : 15, .semibold).foregroundStyle(t.fg2).fixedSize(horizontal: false, vertical: true)
                }
                Text(launch.mission).ofont(.secondary).foregroundStyle(t.fg).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if !compact { LaunchChips(launch) }
            }
            Spacer(minLength: 6 * u)
            VStack(alignment: .trailing, spacing: 4 * u) {
                if launch.precise {
                    CountdownText(to: launch.net).ofont(compact ? 12.5 : 14, .semibold, mono: true).foregroundStyle(t.countdownColor(launch.net))
                }
                TimeText(Fmt.when(launch.net, precise: launch.precise)).ofont(.chip, .regular, mono: true).foregroundStyle(t.fg)
                if compact { Chip(launch.status, color: launch.isGo ? t.grn : launch.isLive() || launch.isHold ? t.red : nil) }
            }
            .fixedSize()
        }
        .padding(.vertical, 9 * u)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The launch manifest. `selectable` = selecting a row flies the globe to its pad (wide layouts); otherwise a tap opens the Flight Director.
public struct ManifestList: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var limit: Int
    var selectable: Bool
    var compact: Bool
    public init(limit: Int = 8, selectable: Bool = false, compact: Bool = false) { self.limit = limit; self.selectable = selectable; self.compact = compact }

    public var body: some View {
        let list = Array(model.space.upcoming.prefix(limit))
        if list.isEmpty {
            Standby("antenna.radiowaves.left.and.right", "No launch data yet", model.space.errors["launches"] ?? "")
        } else {
            VStack(spacing: 0) {
                ForEach(list) { l in
                    Button {
                        if selectable, router.selectedLaunchID != l.id { router.selectedLaunchID = l.id } else { router.sheet = .launch(l) }
                    } label: { ManifestRow(l, compact: compact) }
                        .buttonStyle(RowButtonStyle(selected: selectable && router.selectedLaunchID == l.id))
                        .contextMenu {
                            Button(model.space.isTracked(l) ? "Stop tracking" : "Track", systemImage: model.space.isTracked(l) ? "pin.slash" : "pin") {
                                if model.space.isTracked(l) { model.space.untrack() } else { model.space.track(l) }
                            }
                            Button("Flight Director", systemImage: "play.rectangle") { router.sheet = .launch(l) }
                        }
                    if l.id != list.last?.id { Hairline() }
                }
            }
        }
    }
}

public struct ManifestTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var limit: Int
    var selectable: Bool
    var compact: Bool
    /// false = size to content (inside an outer scroll view).
    var scrolls: Bool
    public init(limit: Int = 8, selectable: Bool = false, compact: Bool = false, scrolls: Bool = true) {
        self.limit = limit; self.selectable = selectable; self.compact = compact; self.scrolls = scrolls
    }
    public var body: some View {
        Tile("Launch manifest", fill: scrolls) {
            AsOf(model.space.updated["launches"], stale: model.space.isStale("launches", after: 45 * 60))
        } content: {
            Group {
                if scrolls {
                    ScrollView { ManifestList(limit: limit, selectable: selectable, compact: compact) }.scrollIndicators(.hidden)
                } else {
                    ManifestList(limit: limit, selectable: selectable, compact: compact)
                }
            }
            .dimmedWhenStale(model.space.isStale("launches", after: 45 * 60))
        }
    }
}

// MARK: - Telemetry strips

/// NASA-style aligned telemetry columns.
public struct TelemetryStrip: View {
    let items: [(String, String)]
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init(_ items: [(String, String)]) { self.items = items }
    public var body: some View {
        // One row where every value fits in full; otherwise two per row (a phone at large text), never a cut-off number.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16 * u) { ForEach(items, id: \.0) { cell($0, $1) } }
            VStack(alignment: .leading, spacing: 6 * u) {
                ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { i in
                    HStack(alignment: .top, spacing: 16 * u) {
                        ForEach(items[i..<min(i + 2, items.count)], id: \.0) { cell($0, $1).frame(minWidth: 96 * u, alignment: .leading) }
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension TelemetryStrip {
    func cell(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2 * u) {
            Text(k).ofont(.eyebrow, .semibold).tracking(1 * u).foregroundStyle(t.mut)
            Text(v).ofont(.secondary, .medium, mono: true).foregroundStyle(t.fg2).lineLimit(1).fixedSize()
        }
    }
}

public extension ISSFix {
    var telemetry: [(String, String)] {
        [("LAT", String(format: "%.2f°%@", abs(latitude), latitude >= 0 ? "N" : "S")),
         ("LON", String(format: "%.2f°%@", abs(longitude), longitude >= 0 ? "E" : "W")),
         ("ALT", String(format: "%.0f km", altitudeKm)),
         ("VEL", "\(Int(velocityKmh).formatted()) km/h")]
    }
}

/// "10 in space" chip with the roster in a popover.
public struct CrewChip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    @State private var open = false
    public init() {}
    public var body: some View {
        let crew = model.space.crew
        if crew.count > 0 {
            Button { open = true } label: {
                HStack(spacing: 6 * u) {
                    Text("\(crew.count)").ofont(.secondary, .semibold, mono: true).foregroundStyle(t.fg2)
                    Text("in space").ofont(.eyebrow, .semibold).tracking(1 * u).foregroundStyle(t.mut)
                }
                .padding(.horizontal, 10 * u).padding(.vertical, 6 * u)
            }
            .buttonStyle(OButtonStyle())
            .accessibilityLabel("\(crew.count) people in space. Show roster")
            #if os(iOS) || os(macOS)
            .popover(isPresented: $open) { CrewRoster().padding(18 * u).frame(minWidth: 300 * u, minHeight: 260 * u).environment(\.theme, t).environment(\.uiScale, u).presentationBackground(t.bg) }
            #else
            .sheet(isPresented: $open) { CrewRoster().padding(18 * u).environment(\.theme, t).environment(\.uiScale, u) }
            #endif
        }
    }
}

public struct CrewRoster: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init() {}
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5 * u) {
                Text("\(model.space.crew.count) people in space").ofont(.body, .semibold).foregroundStyle(t.fg2)
                ForEach(model.space.crew.stations) { s in
                    Text("\(s.short)\(s.expedition.isEmpty ? "" : " · \(s.expedition)")".uppercased()).ofont(.eyebrow, .semibold).tracking(1 * u).foregroundStyle(t.mut).padding(.top, 8 * u)
                    ForEach(s.people) { p in
                        HStack {
                            Text(p.name).ofont(.secondary).foregroundStyle(t.fg2)
                            Spacer(minLength: 12 * u)
                            Text(p.agency).ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.fg)
                        }
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

// MARK: - Wire (news + events)

public struct WireTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var limit: Int
    public init(limit: Int = 5) { self.limit = limit }
    public var body: some View {
        Tile("Space news") {
            AsOf(model.space.updated["news"], stale: model.space.isStale("news", after: 60 * 60))
        } content: {
            let list = Array(model.space.news.prefix(limit))
            if list.isEmpty {
                Standby("newspaper", "No headlines yet", model.space.errors["news"] ?? "")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(list) { n in
                            Button { if let url = n.url { openURL(url) } } label: {
                                VStack(alignment: .leading, spacing: 3 * u) {
                                    Text(n.title).ofont(.secondary, .medium).foregroundStyle(t.fg2).lineLimit(2).multilineTextAlignment(.leading)
                                    HStack(spacing: 6 * u) {
                                        Text(n.site).ofont(.eyebrow).foregroundStyle(t.fg)
                                        Text(Fmt.ago(n.publishedAt)).ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8 * u)
                            }
                            .buttonStyle(RowButtonStyle())
                            if n.id != list.last?.id { Hairline() }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

public struct EventsTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var limit: Int
    public init(limit: Int = 4) { self.limit = limit }
    public var body: some View {
        Tile("Events") {
            if let age = model.space.ageText("events") { Text(age).ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut) }
        } content: {
            let list = Array(model.space.events.filter { $0.date > Date.now.addingTimeInterval(-3600) }.prefix(limit))
            if list.isEmpty {
                Standby("calendar", "No events listed", model.space.errors["events"] ?? "")
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(list) { e in
                        HStack(alignment: .firstTextBaseline, spacing: 10 * u) {
                            VStack(alignment: .leading, spacing: 2 * u) {
                                Text(e.name).ofont(.secondary, .medium).foregroundStyle(t.fg2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                Text([e.type, e.location].filter { !$0.isEmpty }.joined(separator: " · ")).ofont(.eyebrow).foregroundStyle(t.fg).lineLimit(1)
                            }
                            Spacer(minLength: 6 * u)
                            TimeText(e.dayPrecise ? Fmt.when(e.date, precise: e.precise) : e.date.formatted(.dateTime.month(.abbreviated).year(.twoDigits)))
                                .ofont(.chip, .regular, mono: true).foregroundStyle(t.countdownColor(e.date)).fixedSize()
                        }
                        .padding(.vertical, 8 * u)
                        .accessibilityElement(children: .combine)
                        if e.id != list.last?.id { Hairline() }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

// MARK: - 2D night map (fallback where the globe is unavailable: Watch, Reduce Motion)

public struct FlatMapView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    @State private var map: DecodedImage?
    @State private var trajectory: LaunchTrajectory?
    public init() {}

    public var body: some View {
        let space = model.space
        GeometryReader { geo in
            ZStack {
                t.bg4
                if let map { Image(decorative: map.cg, scale: 1).resizable().aspectRatio(contentMode: .fill).frame(width: geo.size.width, height: geo.size.height).clipped() }
                Canvas { ctx, size in
                    let scale = max(size.width / 2, size.height)
                    let w = scale * 2, h = scale
                    let ox = (size.width - w) / 2, oy = (size.height - h) / 2
                    func pt(_ lat: Double, _ lon: Double) -> CGPoint { CGPoint(x: ox + (lon + 180) / 360 * w, y: oy + (90 - lat) / 180 * h) }
                    var past = Path(), future = Path()
                    var prev: GeoPoint?
                    for (i, p) in space.track.enumerated() {
                        let isPast = i <= 9
                        if let prev, abs(prev.longitude - p.longitude) < 180 {
                            if isPast { past.addLine(to: pt(p.latitude, p.longitude)) } else { future.addLine(to: pt(p.latitude, p.longitude)) }
                        } else {
                            if isPast { past.move(to: pt(p.latitude, p.longitude)) } else { future.move(to: pt(p.latitude, p.longitude)) }
                        }
                        if i == 9 { future.move(to: pt(p.latitude, p.longitude)) }
                        prev = p
                    }
                    ctx.stroke(past, with: .color(t.acc.opacity(0.9)), lineWidth: 1.3 * u)
                    ctx.stroke(future, with: .color(t.org.opacity(0.9)), style: StrokeStyle(lineWidth: 1.3 * u, dash: [4 * u, 4 * u]))
                    if let trajectory {
                        var ascent = Path()
                        var previous: GeoPoint?
                        for point in trajectory.points {
                            let location = point.location
                            if let previous, abs(previous.longitude - location.longitude) < 180 { ascent.addLine(to: pt(location.latitude, location.longitude)) }
                            else { ascent.move(to: pt(location.latitude, location.longitude)) }
                            previous = location
                        }
                        ctx.stroke(ascent, with: .color(t.org), lineWidth: 2 * u)
                    }
                    if let home = model.homeLocation {
                        let p = pt(home.latitude, home.longitude)
                        ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3 * u, y: p.y - 3 * u, width: 6 * u, height: 6 * u)), with: .color(t.grn))
                    }
                    if let iss = space.iss {
                        let p = pt(iss.latitude, iss.longitude)
                        ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 8 * u, y: p.y - 8 * u, width: 16 * u, height: 16 * u)), with: .color(.white.opacity(0.5)), lineWidth: 1 * u)
                        ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3.5 * u, y: p.y - 3.5 * u, width: 7 * u, height: 7 * u)), with: .color(.white))
                    }
                }
            }
        }
        .task { map = await ImageLoader.shared.bundled("earth-night", maxPixel: 1920) }
        .task { await space.watchISS() }
        .task(id: space.selection.headline.map { "\($0.id):\($0.status)" }) {
            trajectory = nil
            if let launch = space.selection.headline, launch.isInFlight { trajectory = try? await Hub.trajectory(launch.id) }
        }
        .overlay(alignment: .bottomLeading) {
            if let trajectory { Text(trajectory.estimated ? "Ascent · estimated" : "Ascent").ofont(.eyebrow).foregroundStyle(t.org).padding(10) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("World map")
        .accessibilityValue(model.skySummary(selected: nil))
    }
}

public extension AppModel {
    /// What the globe shows, in words — VoiceOver reads this in place of the picture.
    func skySummary(selected: Launch?) -> String {
        var parts: [String] = []
        if let s = selected {
            var line = "Centred on \(s.pad.isEmpty ? "the launch pad" : s.pad) for \(s.rocket)"
            if let v = visibility(of: s) { line += ", \(Int(v.distanceKm.rounded())) kilometres from home, look \(v.compass)" }
            parts.append(line)
        }
        if let iss = space.iss {
            let lat = String(format: "%.0f degrees %@", abs(iss.latitude), iss.latitude >= 0 ? "north" : "south")
            let lon = String(format: "%.0f degrees %@", abs(iss.longitude), iss.longitude >= 0 ? "east" : "west")
            parts.append("The space station is over \(lat), \(lon), \(Int(iss.altitudeKm.rounded())) kilometres up")
        } else {
            parts.append("The space station's position is not available")
        }
        let others = objects.filter { $0.id != "25544" }.map(\.name)
        if !others.isEmpty { parts.append("Also tracked: \(others.formatted(.list(type: .and)))") }
        if let p = nextPass { parts.append("Next pass over home \(Fmt.when(p.rise)), highest \(Int(p.maxElevation.rounded())) degrees, \(p.visible ? "visible" : "in Earth's shadow")") }
        let pads = space.upcoming.prefix(8).filter { $0.padLatitude != nil }.count
        if pads > 0 { parts.append("\(pads) upcoming launch\(pads == 1 ? "" : "es") marked at their pads") }
        if homeLocation != nil { parts.append("Home is marked") }
        return parts.joined(separator: ". ") + "."
    }
}
