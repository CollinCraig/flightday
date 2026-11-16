import Foundation
import Observation

/// One image in the living-background rotation.
public struct Backdrop: Codable, Identifiable, Hashable, Sendable {
    public enum Source: Codable, Hashable, Sendable {
        case bundled(String)
        case remote(URL)
    }
    public var id: String
    public var source: Source
    public var title: String
    public var credit: String
    public var tags: [String]

    public static let liftoff = Backdrop(id: "omarchy:liftoff", source: .bundled("liftoff"), title: "Liftoff", credit: "Omarchy wallpaper", tags: ["dusk", "dawn", "rockets", "celebration"])
    public static let dawn = Backdrop(id: "omarchy:dawn", source: .bundled("dawn"), title: "Flight 14 at dawn", credit: "Omarchy wallpaper", tags: ["dawn", "day", "rockets"])

    /// Hand-picked NASA Image Library pictures (same curation as the wall panel's `bgsets.js`).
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
    public init(focus: Launch? = nil, live: Launch? = nil, nextEvent: AgendaEvent? = nil, weather: Weather? = nil, themeBackdropID: String = Backdrop.liftoff.id) {
        self.focus = focus; self.live = live; self.nextEvent = nextEvent; self.weather = weather; self.themeBackdropID = themeBackdropID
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
    private var local: Backdrop = .liftoff
    private var localReason: String = "rotation"
    public var interval: TimeInterval = BackgroundEngine.stressEvery ?? 300
    public var context = BackdropContext() { didSet { if context != oldValue { contextChanged(old: oldValue) } } }
    public var apod: SpaceAPI.APOD?

    private var history: [String] = []
    private var timer: Task<Void, Never>?

    public init() {}

    public func start() {
        guard timer == nil else { return }
        pick(initial: true)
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
        // A launch taking over (or ending) switches immediately; softer changes wait for the next tick.
        if old.focus?.id != context.focus?.id || old.live?.id != context.live?.id || old.themeBackdropID != context.themeBackdropID {
            pick(initial: true)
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
        let all = [Backdrop.liftoff, .dawn] + Backdrop.curated
        func tagged(_ tags: [String]) -> [Backdrop] { all.filter { b in tags.contains { b.tags.contains($0) } } }

        if let l = ctx.live ?? ctx.focus, let img = l.imageURL {
            let b = Backdrop(id: "launch:\(l.id)", source: .remote(img), title: "\(l.rocket) · \(l.mission)", credit: l.credit.isEmpty ? l.provider : l.credit, tags: ["rockets"])
            return (ctx.live != nil ? "live" : "launch day", [b])
        }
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
        if let apod { set.append(Backdrop(id: "apod:\(apod.url.lastPathComponent)", source: .remote(apod.url), title: apod.title, credit: apod.credit, tags: [part])) }
        return (part, set.isEmpty ? [Backdrop.liftoff] : set)
    }

    private var stressIndex = 0

    private func pick(initial: Bool) {
        if Self.stressEvery != nil, !initial, !Backdrop.curated.isEmpty {
            // Measurement: walk the whole curated set, a different full-size picture every tick.
            set(Backdrop.curated[stressIndex % Backdrop.curated.count]); stressIndex += 1; localReason = "stress"
            return
        }
        let (why, items) = Self.pool(for: context, apod: apod)
        localReason = why
        if initial, items.count > 1, let home = items.first(where: { $0.id == context.themeBackdropID }) ?? ([Backdrop.liftoff, .dawn].first { $0.id == context.themeBackdropID }) {
            // First frame is always the theme's own wallpaper: instant, offline, on brand.
            set(home)
            return
        }
        let fresh = items.filter { !history.suffix(max(1, min(6, items.count - 1))).contains($0.id) }
        set((fresh.isEmpty ? items : fresh).randomElement() ?? .liftoff)
    }

    private func set(_ b: Backdrop) {
        local = b
        history.append(b.id)
        if history.count > 24 { history.removeFirst(history.count - 24) }
    }
}
