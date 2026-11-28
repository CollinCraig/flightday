import Foundation
import Observation

/// One image in the living-background rotation.
public struct Backdrop: Codable, Identifiable, Hashable, Sendable {
    public enum Source: Codable, Hashable, Sendable {
        case bundled(String)
        case remote(URL)
        /// No picture: the view shows the theme's own colour and credits nothing.
        case themeColour
    }
    public var id: String
    public var source: Source
    public var title: String
    public var credit: String
    public var tags: [String]

    /// Theme home pictures. `dawn` is an entry of the curated NASA set below; every curated entry is cleared in FlightDayUI's PROVENANCE.md.
    /// `themeColour` is no picture: themes without a cleared NASA home picture open on their own colour. No bundled
    /// wallpaper ships with the app.
    public static let themeColour = Backdrop(id: "theme:colour", source: .themeColour, title: "", credit: "", tags: [])
    public static let dawn = nasa("NHQ202208170016", title: "Artemis I Rollout", credit: "NASA/Joel Kowsky", tags: ["dawn", "rockets"])

    private static func nasa(_ id: String, title: String, credit: String, tags: [String]) -> Backdrop {
        Backdrop(id: "nasa:\(id)", source: .remote(URL(string: "https://images-assets.nasa.gov/image/\(id)/\(id)~large.jpg")!), title: title, credit: credit, tags: tags)
    }

    /// Hand-picked NASA Image Library pictures. Only pictures whose own NASA record states release and points to the NASA
    /// media guidelines, credited to NASA alone, are kept (FD rule, checked 2026-11-27; see FlightDayUI's PROVENANCE.md).
    public static let curated: [Backdrop] = {
        struct Raw: Decodable { let id: String; let title: String; let credit: String; let tags: [String] }
        guard let url = Bundle.module.url(forResource: "backgrounds", withExtension: "json"),
              let data = try? Data(contentsOf: url), let raw = try? JSONDecoder().decode([Raw].self, from: data) else { return [] }
        return raw.compactMap { r in
            guard let u = URL(string: "https://images-assets.nasa.gov/image/\(r.id)/\(r.id)~large.jpg") else { return nil }
            return Backdrop(id: "nasa:\(r.id)", source: .remote(u), title: r.title, credit: r.credit, tags: r.tags)
        }
    }()
}

/// What the scheduler looks at when choosing the next image.
public struct BackdropContext: Sendable, Equatable {
    public var focus: Launch?
    public var live: Launch?
    public var nextEvent: AgendaEvent?
    public var weather: Weather?
    public var themeBackdropID: String
    /// The theme itself. Colour themes share one home (`themeColour`), so a switch between them is told apart by this.
    public var theme: String
    public init(focus: Launch? = nil, live: Launch? = nil, nextEvent: AgendaEvent? = nil, weather: Weather? = nil, themeBackdropID: String = Backdrop.themeColour.id,
                theme: String = "") {
        self.focus = focus; self.live = live; self.nextEvent = nextEvent; self.weather = weather; self.themeBackdropID = themeBackdropID; self.theme = theme
    }
}

/// The "mission control feed": rotation with launch-, event-, weather-, season- and time-aware rules.
/// Priority: launch day > calendar keyword sets > holiday / season > weather > time of day.
@MainActor @Observable
public final class BackgroundEngine {
    /// The scene wallhub's background director chose for the whole house; when set it wins, so every screen shows the same picture.
    public var shared: (backdrop: Backdrop, reason: String)?
    /// The live stream wallhub picked for all screens, when there is one (used by screens whose ambient style is "live").
    public var stream: Hub.Stream?
    public var current: Backdrop { Self.stressEvery == nil ? (shared?.backdrop ?? local) : local }
    /// Measurement runs only: `OW_BACKDROP_EVERY=<seconds>` ignores the house's shared pick and rotates this often, so a
    /// short run pushes many different pictures through the image cache. Never set in normal use.
    static let stressEvery: TimeInterval? = ProcessInfo.processInfo.environment["OW_BACKDROP_EVERY"].flatMap(TimeInterval.init).map { max(2, $0) }
    /// Why this image is up ("launch day", "night", "holidays"…).
    public var reason: String { shared?.reason ?? localReason }
    private var local: Backdrop = .themeColour
    private var localReason: String = "rotation"
    public var interval: TimeInterval = BackgroundEngine.stressEvery ?? 300
    public var context = BackdropContext() { didSet { if context != oldValue { contextChanged(old: oldValue) } } }
    public var apod: SpaceAPI.APOD?

    private var history: [String] = []
    private var timer: Task<Void, Never>?
    /// False until the first context arrives. That first sync (at startup) opens the theme, like a theme change.
    private var contextSynced = false

    public init() {}

    public func start() {
        guard timer == nil else { return }
        open()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(self?.interval ?? 300))
                self?.advance()
            }
        }
    }

    public func stop() { timer?.cancel(); timer = nil }

    public func advance() { pick(initial: false) }

    private func contextChanged(old: BackdropContext) {
        // Startup and theme changes (also from one colour theme to another) open on the theme's own home; a launch
        // taking over (or ending) later switches immediately; softer changes wait for the next tick.
        if !contextSynced || old.themeBackdropID != context.themeBackdropID || old.theme != context.theme {
            contextSynced = true
            open()
        } else if old.focus?.id != context.focus?.id || old.live?.id != context.live?.id {
            // Only a launch picture taking over or ending switches at once. Any other launch change (public track: every
            // one, since launches are text only) leaves the picture on screen until the next tick, so a colour theme is
            // never moved off its colour by the launch feed answering after the first context.
            let launchPools: Set<String> = ["live", "launch day"]
            if launchPools.contains(Self.pool(for: context, apod: apod).reason) || launchPools.contains(Self.pool(for: old, apod: apod).reason) {
                pick(initial: true)
            }
        }
    }

    struct EventRule { let label: String; let pattern: String; let tags: [String]; let leadMinutes: Double }
    static let eventRules: [EventRule] = [
        .init(label: "birthday", pattern: "birthday|b-?day|party|anniversary|celebrat", tags: ["celebration", "aurora"], leadMinutes: 720),
        .init(label: "trip", pattern: "flight|trip|travel|airport|vacation|road ?trip", tags: ["voyage"], leadMinutes: 360),
        .init(label: "game day", pattern: "\\bgame\\b|match|kickoff|playoff|grand prix|\\bf1\\b|race day", tags: ["rockets"], leadMinutes: 180),
        .init(label: "dinner", pattern: "dinner|date night|restaurant|supper", tags: ["dusk"], leadMinutes: 120),
        .init(label: "movie night", pattern: "movie|film|cinema", tags: ["deepspace"], leadMinutes: 90),
        .init(label: "launch watch", pattern: "launch|starship|liftoff|rocket", tags: ["rockets"], leadMinutes: 240),
    ]

    static func seasonal(_ date: Date) -> (label: String, tags: [String], isSeason: Bool)? {
        let cal = Calendar.current
        let m = cal.component(.month, from: date), d = cal.component(.day, from: date)
        if (m == 12 && d == 31) || (m == 1 && d == 1) { return ("new year", ["celebration"], false) }
        if m == 2 && (13...14).contains(d) { return ("valentine’s", ["valentine"], false) }
        if m == 4 && d == 12 { return ("yuri’s night", ["rockets", "voyage"], false) }
        if m == 7 && (3...4).contains(d) { return ("july 4th", ["celebration", "rockets"], false) }
        if m == 7 && (16...24).contains(d) { return ("apollo 11 week", ["voyage", "rockets"], false) }
        if m == 10 && d >= 25 { return ("halloween", ["halloween"], false) }
        if m == 11 {
            let first = cal.component(.weekday, from: cal.date(from: DateComponents(year: cal.component(.year, from: date), month: 11, day: 1))!) - 1
            let th = 1 + ((11 - first) % 7) + 21
            if (th - 1...th + 1).contains(d) { return ("thanksgiving", ["autumn", "dusk"], false) }
        }
        if m == 12 && (12...26).contains(d) { return ("holidays", ["christmas", "winter"], false) }
        if m == 12 || m <= 2 { return ("winter", ["winter"], true) }
        if (9...11).contains(m) { return ("autumn", ["autumn"], true) }
        return nil
    }

    static func daypart(_ now: Date, weather: Weather?) -> String {
        if let rise = weather?.sunrise, let set = weather?.sunset {
            if abs(now.timeIntervalSince(rise)) < 45 * 60 { return "dawn" }
            if abs(now.timeIntervalSince(set)) < 45 * 60 { return "dusk" }
            return now > rise && now < set ? "day" : "night"
        }
        switch Calendar.current.component(.hour, from: now) {
        case 5..<8: return "dawn"
        case 8..<17: return "day"
        case 17..<20: return "dusk"
        default: return "night"
        }
    }

    /// The candidate pool and its reason for a context — pure, so it can be unit-tested.
    public static func pool(for ctx: BackdropContext, now: Date = .now, apod: SpaceAPI.APOD? = nil) -> (reason: String, items: [Backdrop]) {
        let all = [Backdrop.dawn].filter { !Backdrop.curated.contains($0) } + Backdrop.curated
        func tagged(_ tags: [String]) -> [Backdrop] { all.filter { b in tags.contains { b.tags.contains($0) } } }

        // Public track: launches are text only (FD-STORE-7). No launch picture reaches the rotation, the dashboard, Apple
        // TV, Ambient or a takeover, whatever a cached or hub-supplied Launch carries.
        if let ev = ctx.nextEvent {
            let minutes = ev.start.timeIntervalSince(now) / 60
            for r in eventRules where minutes > -60 && minutes <= r.leadMinutes && ev.title.range(of: r.pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                let set = tagged(r.tags)
                if !set.isEmpty { return (r.label, set) }
            }
        }
        if let s = seasonal(now), !s.isSeason {
            let set = tagged(s.tags)
            if !set.isEmpty { return (s.label, set) }
        }
        if let w = ctx.weather, w.isWet {
            let set = tagged(w.condition.lowercased().contains("storm") ? ["storm"] : ["rain", "storm"])
            if !set.isEmpty { return (w.condition.lowercased(), set) }
        }
        let part = daypart(now, weather: ctx.weather)
        var set = tagged([part])
        if let s = seasonal(now), s.isSeason { set += tagged(s.tags) }
        return (part, set.isEmpty ? [Backdrop.themeColour] : set)
    }

    private var stressIndex = 0

    /// A theme opens on its own home, whatever the pool: the cleared NASA picture or the theme colour, never a launch
    /// picture (the launch pool has one item, so the rotation rule below would pick it at once).
    private func open() {
        localReason = Self.pool(for: context, apod: apod).reason
        set([Backdrop.themeColour, .dawn].first { $0.id == context.themeBackdropID } ?? .themeColour)
    }

    private func pick(initial: Bool) {
        if Self.stressEvery != nil, !initial, !Backdrop.curated.isEmpty {
            // Measurement: walk the whole curated set, a different full-size picture every tick.
            set(Backdrop.curated[stressIndex % Backdrop.curated.count]); stressIndex += 1; localReason = "stress"
            return
        }
        let (why, items) = Self.pool(for: context, apod: apod)
        localReason = why
        if initial, items.count > 1, let home = items.first(where: { $0.id == context.themeBackdropID }) ?? ([Backdrop.themeColour, .dawn].first { $0.id == context.themeBackdropID }) {
            // First frame is the theme's own picture (from the disk cache once it has been fetched), or its colour.
            set(home)
            return
        }
        let fresh = items.filter { !history.suffix(max(1, min(6, items.count - 1))).contains($0.id) }
        set((fresh.isEmpty ? items : fresh).randomElement() ?? .themeColour)
    }

    private func set(_ b: Backdrop) {
        local = b
        history.append(b.id)
        if history.count > 24 { history.removeFirst(history.count - 24) }
    }
}
