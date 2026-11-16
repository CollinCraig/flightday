import Foundation

// MARK: - Launches

public struct Launch: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var rocket: String
    public var mission: String
    public var type: String
    public var orbit: String
    public var about: String
    public var provider: String
    public var abbrev: String
    public var logoURL: URL?
    public var pad: String
    public var location: String
    public var net: Date
    public var precise: Bool
    /// Launch Library status abbreviation: Go, TBD, TBC, Hold, In Flight, Success, Failure, Partial Failure…
    public var status: String
    public var statusName: String
    public var imageURL: URL?
    public var credit: String
    public var webcastURL: URL?
    public var webcastLive: Bool
    public var infoURL: URL?
    public var programs: [String]
    /// Pad coordinates and country (for "visible from home" and the Other-USA tier).
    public var padLatitude: Double?
    public var padLongitude: Double?
    public var isUS: Bool
    /// Flights of this vehicle so far, when Launch Library reports it (0 = maiden flight).
    public var vehicleFlights: Int?
    /// A booster is returning to a landing zone on land (possible sonic boom near the Cape).
    public var boosterReturn: Bool
    /// Weather probability of go (percent) when Launch Library reports one.
    public var probability: Int?
    /// The provider's published countdown / ascent timeline, when Launch Library has one (seconds relative to T-0).
    public var timeline: [Milestone] = []

    public struct Milestone: Codable, Hashable, Sendable, Identifiable {
        public var label: String
        public var offset: TimeInterval
        public var id: String { "\(label)@\(offset)" }
        public init(label: String, offset: TimeInterval) { self.label = label; self.offset = offset }

        /// ISO-8601 durations as Launch Library writes them: "PT2M33S", "-PT45M", "P0DT1H0M0S", "PT-38M".
        public static func seconds(_ iso: String) -> TimeInterval? {
            let negative = iso.contains("-")
            var total = 0.0, number = "", seen = false
            for ch in iso where ch != "-" && ch != "P" && ch != "T" {
                if ch.isNumber || ch == "." { number.append(ch); continue }
                guard let v = Double(number) else { return nil }
                number = ""
                switch ch {
                case "D": total += v * 86400
                case "H": total += v * 3600
                case "M": total += v * 60
                case "S": total += v
                default: return nil
                }
                seen = true
            }
            return seen ? (negative ? -total : total) : nil
        }
    }

    /// wallhub says this mission is live right now (it knows about live webcasts and late milestones that the launch
    /// status alone does not show). When set, the launch is treated as live and not over.
    public var hubLive = false

    public init(id: String, name: String, rocket: String, mission: String, type: String = "", orbit: String = "", about: String = "",
                provider: String, abbrev: String = "", logoURL: URL? = nil, pad: String = "", location: String = "", net: Date,
                precise: Bool = true, status: String = "Go", statusName: String = "", imageURL: URL? = nil, credit: String = "",
                webcastURL: URL? = nil, webcastLive: Bool = false, infoURL: URL? = nil, programs: [String] = [],
                padLatitude: Double? = nil, padLongitude: Double? = nil, isUS: Bool = false, vehicleFlights: Int? = nil, boosterReturn: Bool = false, probability: Int? = nil) {
        self.id = id; self.name = name; self.rocket = rocket; self.mission = mission; self.type = type; self.orbit = orbit
        self.about = about; self.provider = provider; self.abbrev = abbrev; self.logoURL = logoURL; self.pad = pad
        self.location = location; self.net = net; self.precise = precise; self.status = status; self.statusName = statusName
        self.imageURL = imageURL; self.credit = credit; self.webcastURL = webcastURL; self.webcastLive = webcastLive
        self.infoURL = infoURL; self.programs = programs
        self.padLatitude = padLatitude; self.padLongitude = padLongitude; self.isUS = isUS
        self.vehicleFlights = vehicleFlights; self.boosterReturn = boosterReturn; self.probability = probability
    }

    public var isDone: Bool { ["Success", "Failure", "Partial Failure", "Payload Deployed", "Deployed"].contains(status) }
    public var isInFlight: Bool { status == "In Flight" }
    public var isGo: Bool { status == "Go" }
    public var isHold: Bool { status == "Hold" }

    /// The launch has ended for tracking purposes (finished and 30 minutes have passed, or it slipped a day into the past).
    public func hasEnded(now: Date = .now) -> Bool {
        if hubLive { return false }
        if isDone { return now.timeIntervalSince(net) > 30 * 60 }
        if isInFlight { return now.timeIntervalSince(net) > 6 * 3600 }
        return now.timeIntervalSince(net) > 3 * 3600
    }

    /// Something is happening right now: in flight, webcast live close to T-0, or terminal count of a Go launch.
    public func isLive(now: Date = .now) -> Bool {
        if hubLive { return true }
        if isInFlight { return now.timeIntervalSince(net) < 6 * 3600 }
        let dt = net.timeIntervalSince(now)
        if !isDone, webcastLive, abs(dt) < 3 * 3600 { return true }
        return precise && isGo && dt <= 10 * 60 && dt >= -20 * 60
    }

    public var providerClass: ProviderClass { ProviderClass.classify(self) }
    public var shortProvider: String { abbrev.isEmpty ? provider : (provider.count > 14 ? abbrev : provider) }
}

/// Priority tiers (SPEC v1.6.1): SpaceX + NASA > Blue Origin + Amazon > other USA > everyone else.
public enum ProviderClass: String, Codable, CaseIterable, Sendable, Identifiable {
    case spacexNasa = "spacex-nasa", blueAmazon = "blue-amazon", otherUSA = "other-usa", rest
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .spacexNasa: "SpaceX + NASA"
        case .blueAmazon: "Blue Origin + Amazon"
        case .otherUSA: "Other USA"
        case .rest: "Everyone else"
        }
    }
    public var detail: String {
        switch self {
        case .spacexNasa: "Starship, Dragon, Falcon, Artemis"
        case .blueAmazon: "New Glenn, New Shepard, Kuiper"
        case .otherUSA: "ULA, Rocket Lab (US pads), Firefly, Northrop…"
        case .rest: "all other providers"
        }
    }
    /// US tiers are sorted by significance before time.
    public var sortsBySignificance: Bool { self != .rest }

    public static func classify(_ l: Launch) -> ProviderClass {
        let text = "\(l.name) \(l.rocket) \(l.mission) \(l.programs.joined(separator: " "))".lowercased()
        let prov = "\(l.provider) \(l.abbrev)".lowercased()
        if prov.contains("spacex") || l.abbrev == "SpX" || prov.contains("nasa") || prov.contains("national aeronautics")
            || ["starship", "artemis", "falcon", "dragon", "sls "].contains(where: text.contains) { return .spacexNasa }
        if prov.contains("blue origin") || ["new glenn", "new shepard", "kuiper", "amazon"].contains(where: text.contains) { return .blueAmazon }
        return l.isUS ? .otherUSA : .rest
    }
}

public extension Launch {
    private var haystack: String { "\(name) \(rocket) \(mission) \(type) \(programs.joined(separator: " "))".lowercased() }

    var isCrewed: Bool {
        let t = haystack
        return type.lowercased().contains("human") || ["crew-", "crew dragon", " crew ", "axiom", "ax-", "starliner", "polaris", "shenzhou", "soyuz ms", "haven-", "gaganyaan"].contains(where: t.contains)
    }
    var isRoutineBatch: Bool { ["starlink", "kuiper", "amazon leo", "qianfan", "guowang"].contains(where: haystack.contains) }
    var isFromCape: Bool { ["cape canaveral", "kennedy space center"].contains(where: "\(pad) \(location)".lowercased().contains) }

    /// Popularity / significance heuristic (SPEC v1.6.1): crewed > Starship test flight > Artemis / NASA science flagship
    /// > maiden flight > Falcon Heavy / New Glenn > visible from home (Cape) > webcast available > routine batches.
    var significance: Int {
        let t = haystack
        if isCrewed { return 100 }
        if t.contains("starship") { return 90 }
        let science = ["planetary", "astrophysics", "heliophysics", "robotic exploration", "lunar exploration"].contains(where: type.lowercased().contains)
        if t.contains("artemis") || ((provider.contains("NASA") || programs.contains { $0.contains("NASA") }) && science) || (science && t.contains("nasa")) { return 80 }
        if vehicleFlights == 0 || ["maiden", "demo flight", "first flight", "inaugural"].contains(where: t.contains) { return 70 }
        if t.contains("falcon heavy") || t.contains("new glenn") { return 60 }
        if isRoutineBatch { return 10 }
        if isFromCape { return 50 }
        if webcastURL != nil { return 40 }
        return 30
    }
}

/// User preferences for which mission leads the dashboard (SPEC v1.6). Synced through wallhub when configured.
public struct LaunchPrefs: Codable, Sendable, Equatable {
    public var trackedLaunchID: String?
    public var trackedName: String?
    public var order: [ProviderClass]
    public var hidden: Set<ProviderClass>
    public var updatedAt: Date
    /// Fine tuning shared through wallhub: rules such as "rocket lab" or "spacex:starlink" (all colon-separated terms must
    /// match). Boosted launches sort ahead of every tier, demoted ones after.
    public var boost: [String] = []
    public var demote: [String] = []

    static func matches(_ rule: String, _ l: Launch) -> Bool {
        let hay = "\(l.provider) \(l.abbrev) \(l.rocket) \(l.name) \(l.mission)".lowercased()
        let terms = rule.lowercased().split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return !terms.isEmpty && terms.allSatisfy { hay.contains($0) }
    }
    /// Tier rank adjusted by the tweaks.
    public func rank(of l: Launch) -> Int {
        if boost.contains(where: { Self.matches($0, l) }) { return -1 }
        if demote.contains(where: { Self.matches($0, l) }) { return 100 }
        return rank(l.providerClass)
    }

    public static let defaultOrder: [ProviderClass] = [.spacexNasa, .blueAmazon, .otherUSA, .rest]

    public init(trackedLaunchID: String? = nil, trackedName: String? = nil, order: [ProviderClass] = LaunchPrefs.defaultOrder,
                hidden: Set<ProviderClass> = [], updatedAt: Date = .distantPast) {
        self.trackedLaunchID = trackedLaunchID; self.trackedName = trackedName
        self.order = order; self.hidden = hidden; self.updatedAt = updatedAt
    }

    public func rank(_ c: ProviderClass) -> Int { normalizedOrder.firstIndex(of: c) ?? normalizedOrder.count }

    /// Always contains every class exactly once, whatever was stored.
    public var normalizedOrder: [ProviderClass] {
        var seen = Set<ProviderClass>()
        var out = order.filter { seen.insert($0).inserted }
        for c in ProviderClass.allCases where !seen.contains(c) { out.append(c) }
        return out
    }
}

/// Which launch drives the hero tile, LIVE banner, background and Live Activity.
public struct MissionSelection: Sendable, Equatable {
    /// The launch the dashboard is focused on (tracked launch, or launch-day pick). Nil = no launch-day mode.
    public var focus: Launch?
    /// The launch that is live right now, if any (prefers the tracked one, then priority order).
    public var live: Launch?
    /// Other launches that are live or inside their window — shown as secondary chips.
    public var secondary: [Launch]
    public var isPinned: Bool
    /// The headline launch for widgets and the menu bar: focus, else the next upcoming by priority-aware order.
    public var headline: Launch?
    /// wallhub is set up but could not be reached, so this is the device's own pick by the same priority rules.
    public var offline = false

    public static let empty = MissionSelection(focus: nil, live: nil, secondary: [], isPinned: false, headline: nil)

    /// wallhub's featured mission when it is reachable; otherwise the same rule set applied locally:
    /// 1. a pinned mission that is not over leads, whatever its time or tier;
    /// 2. otherwise candidates are live launches or launches inside their window, sorted by
    ///    urgency (live → within 2 h → later) → tier → significance (US tiers) → NET.
    public static func select(launches: [Launch], prefs: LaunchPrefs, featured: Hub.Featured? = nil, hubExpected: Bool = false, now: Date = .now,
                              windowHours: Double = 12, featuredHours: Double = 72) -> MissionSelection {
        // wallhub reachable: its choice stands. The local rules below run only when it is not.
        if let featured, featured.selected != nil || !featured.secondary.isEmpty { return MissionSelection(featured: featured, now: now) }
        var local = selectLocally(launches: launches, prefs: prefs, now: now, windowHours: windowHours, featuredHours: featuredHours)
        local.offline = hubExpected
        return local
    }

    /// The same rule set on the device, for when wallhub is not configured or cannot be reached.
    static func selectLocally(launches: [Launch], prefs: LaunchPrefs, now: Date, windowHours: Double, featuredHours: Double) -> MissionSelection {
        let tracked = launches.first { $0.id == prefs.trackedLaunchID && !$0.hasEnded(now: now) }
        func hidden(_ l: Launch) -> Bool { prefs.hidden.contains(l.providerClass) }
        func rank(_ l: Launch) -> Int { prefs.rank(of: l) }
        func urgency(_ l: Launch) -> Int {
            if l.isLive(now: now) { return 0 }
            let dt = l.net.timeIntervalSince(now)
            return dt > -25 * 60 && dt <= 2 * 3600 ? 1 : 2
        }
        func inWindow(_ l: Launch) -> Bool {
            if l.isLive(now: now) { return true }
            if hidden(l) || l.hasEnded(now: now) || l.isDone || !l.precise || l.status == "TBD" { return false }
            let dt = l.net.timeIntervalSince(now)
            return dt > -25 * 60 && dt <= (rank(l) <= 0 ? featuredHours : windowHours) * 3600
        }
        func tierOrder(_ a: Launch, _ b: Launch) -> Bool? {
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            if a.providerClass.sortsBySignificance, a.significance != b.significance { return a.significance > b.significance }
            return nil
        }
        func before(_ a: Launch, _ b: Launch) -> Bool {
            if urgency(a) != urgency(b) { return urgency(a) < urgency(b) }
            return tierOrder(a, b) ?? (a.net < b.net)
        }

        let window = launches.filter(inWindow).sorted(by: before)
        let liveAll = launches.filter { $0.isLive(now: now) }.sorted { a, b in
            if (a.id == tracked?.id) != (b.id == tracked?.id) { return a.id == tracked?.id }
            return tierOrder(a, b) ?? (a.net > b.net)
        }
        let focus = tracked ?? window.first
        let live = liveAll.first
        var secondary: [Launch] = []
        for l in liveAll + window where l.id != focus?.id && l.id != live?.id && !secondary.contains(where: { $0.id == l.id }) {
            secondary.append(l)
        }
        // Headline for widgets / menu bar when nothing is in its window yet: the best of the next few days, else simply the next one.
        let upcoming = launches.filter { !hidden($0) && !$0.hasEnded(now: now) && !$0.isDone && $0.net > now.addingTimeInterval(-25 * 60) }.sorted { $0.net < $1.net }
        let soon = upcoming.filter { $0.precise && $0.net.timeIntervalSince(now) < 4 * 86400 }.sorted { a, b in tierOrder(a, b) ?? (a.net < b.net) }
        return MissionSelection(focus: focus, live: live, secondary: Array(secondary.prefix(4)), isPinned: tracked != nil,
                                headline: focus ?? live ?? soon.first ?? upcoming.first)
    }
}

public extension MissionSelection {
    /// The lead mission as wallhub chose it — used as given, so every screen in the house shows the same one.
    public init(featured f: Hub.Featured, now: Date = .now) {
        let sel = f.selected
        let live = sel.flatMap { $0.isLive(now: now) ? $0 : nil } ?? f.secondary.first { $0.isLive(now: now) }
        let chips = f.secondary.filter { l in
            l.id != sel?.id && l.id != live?.id && (l.isLive(now: now) || (l.precise && l.net.timeIntervalSince(now) < 12 * 3600 && l.net.timeIntervalSince(now) > -25 * 60))
        }
        self.init(focus: sel, live: live, secondary: Array(chips.prefix(3)), isPinned: f.reason == "pinned", headline: sel ?? f.secondary.first)
    }
}

// MARK: - Visible from home (SPEC v1.7)

public struct HomeVisibility: Sendable, Equatable {
    public enum Sky: String, Sendable { case day, twilight, night }
    public var bearing: Double
    public var compass: String
    public var distanceKm: Double
    /// Seconds after liftoff when the rocket should clear ~5° above the horizon (estimate).
    public var clearsHorizonAt: Int
    public var sky: Sky
    public var sonicBoom: Bool

    public var summary: String { "look \(compass) · clears the horizon ≈ T+\(clearsHorizonAt) s" }
    public var skyNote: String {
        switch sky {
        case .day: "daylight — watch for the contrail, ≈ 2–3 min"
        case .twilight: "twilight — sunlit plume (“jellyfish”) likely, up to ≈ 8 min"
        case .night: "night launch — bright flame, up to ≈ 8 min"
        }
    }

    /// Visible when the pad is within ~250 km of home. Returns nil otherwise or when either position is unknown.
    public static func assess(_ l: Launch, home: GeoPoint?) -> HomeVisibility? {
        guard let home, let la = l.padLatitude, let lo = l.padLongitude else { return nil }
        let pad = GeoPoint(latitude: la, longitude: lo)
        let d = Geo.distanceKm(home, pad)
        guard d < 250 else { return nil }
        let b = Geo.bearing(from: home, to: pad)
        // Altitude needed for 5° elevation at distance d (flat term + Earth curvature), then t from h ≈ ½·a·t² with a ≈ 5 m/s².
        let needKm = d * tan(5 * .pi / 180) + d * d / (2 * 6371)
        let t = (2 * needKm * 1000 / 5).squareRoot()
        let sun = Geo.solarElevation(at: home, date: l.net)
        let sky: Sky = sun > -1 ? .day : sun > -16 ? .twilight : .night
        return HomeVisibility(bearing: b, compass: Geo.compass(b), distanceKm: d, clearsHorizonAt: Int((t / 5).rounded() * 5), sky: sky, sonicBoom: l.boosterReturn)
    }
}

public enum Geo {
    public static func distanceKm(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let r = Double.pi / 180
        let dLat = (b.latitude - a.latitude) * r, dLon = (b.longitude - a.longitude) * r
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.latitude * r) * cos(b.latitude * r) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * 6371 * asin(min(1, h.squareRoot()))
    }
    public static func bearing(from a: GeoPoint, to b: GeoPoint) -> Double {
        let r = Double.pi / 180
        let dLon = (b.longitude - a.longitude) * r
        let y = sin(dLon) * cos(b.latitude * r)
        let x = cos(a.latitude * r) * sin(b.latitude * r) - sin(a.latitude * r) * cos(b.latitude * r) * cos(dLon)
        return (atan2(y, x) / r + 360).truncatingRemainder(dividingBy: 360)
    }
    /// Direction (azimuth, degrees from north) and height (elevation, degrees above the horizon) of a satellite seen from `home`.
    public static func lookAngles(from home: GeoPoint, latitude: Double, longitude: Double, altitudeKm: Double) -> (azimuth: Double, elevation: Double) {
        let r = Double.pi / 180, re = 6371.0
        func ecef(_ lat: Double, _ lon: Double, _ alt: Double) -> (Double, Double, Double) {
            let d = re + alt
            return (d * cos(lat * r) * cos(lon * r), d * cos(lat * r) * sin(lon * r), d * sin(lat * r))
        }
        let o = ecef(home.latitude, home.longitude, 0), s = ecef(latitude, longitude, altitudeKm)
        let dx = s.0 - o.0, dy = s.1 - o.1, dz = s.2 - o.2
        let la = home.latitude * r, lo = home.longitude * r
        // East, north, up components at the observer.
        let e = -sin(lo) * dx + cos(lo) * dy
        let n = -sin(la) * cos(lo) * dx - sin(la) * sin(lo) * dy + cos(la) * dz
        let u = cos(la) * cos(lo) * dx + cos(la) * sin(lo) * dy + sin(la) * dz
        let az = (atan2(e, n) / r + 360).truncatingRemainder(dividingBy: 360)
        let el = atan2(u, (e * e + n * n).squareRoot()) / r
        return (az, el)
    }

    public static func compass(_ deg: Double) -> String {
        let names = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
        return names[Int((deg / 22.5).rounded()) % 16]
    }
    /// Approximate solar elevation in degrees (NOAA low-accuracy equations — good to a fraction of a degree).
    public static func solarElevation(at p: GeoPoint, date: Date) -> Double {
        let r = Double.pi / 180
        let cal = Calendar(identifier: .gregorian)
        var utc = cal; utc.timeZone = TimeZone(identifier: "UTC")!
        let doy = Double(utc.ordinality(of: .day, in: .year, for: date) ?? 1)
        let c = utc.dateComponents([.hour, .minute, .second], from: date)
        let hours = Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60 + Double(c.second ?? 0) / 3600
        let g = 2 * Double.pi / 365 * (doy - 1 + (hours - 12) / 24)
        let eqTime = 229.18 * (0.000075 + 0.001868 * cos(g) - 0.032077 * sin(g) - 0.014615 * cos(2 * g) - 0.040849 * sin(2 * g))
        let decl = 0.006918 - 0.399912 * cos(g) + 0.070257 * sin(g) - 0.006758 * cos(2 * g) + 0.000907 * sin(2 * g) - 0.002697 * cos(3 * g) + 0.00148 * sin(3 * g)
        let trueSolarMinutes = hours * 60 + eqTime + 4 * p.longitude
        let hourAngle = (trueSolarMinutes / 4 - 180) * r
        let cosZenith = sin(p.latitude * r) * sin(decl) + cos(p.latitude * r) * cos(decl) * cos(hourAngle)
        return 90 - acos(max(-1, min(1, cosZenith))) / r
    }
}

// MARK: - Other space data

public struct SpaceEvent: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var type: String
    public var date: Date
    public var precise: Bool
    public var dayPrecise: Bool
    public var location: String
    public var imageURL: URL?
    public var about: String
    public var webcastURL: URL?
    public var webcastLive: Bool
}

public struct CrewMember: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var agency: String
    public var role: String
}

public struct Station: Codable, Identifiable, Hashable, Sendable {
    public var id: String { name }
    public var name: String
    public var short: String
    public var expedition: String
    public var people: [CrewMember]
}

public struct Crew: Codable, Hashable, Sendable {
    public var stations: [Station]
    public var count: Int { stations.reduce(0) { $0 + $1.people.count } }
    public static let empty = Crew(stations: [])
    public init(stations: [Station]) { self.stations = stations }
}

public struct NewsArticle: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var site: String
    public var url: URL?
    public var imageURL: URL?
    public var publishedAt: Date
}

public struct ISSFix: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var altitudeKm: Double
    public var velocityKmh: Double
    public var visibility: String
    public var timestamp: Date
}

public struct GeoPoint: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public init(latitude: Double, longitude: Double) { self.latitude = latitude; self.longitude = longitude }
}

public struct FlagshipMission: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var agency: String
    public var since: Date
    public var sinceLabel: String
    public var about: String
    public var nasaImageID: String
    public var imageURL: URL? { URL(string: "https://images-assets.nasa.gov/image/\(nasaImageID)/\(nasaImageID)~medium.jpg") }

    /// Long-running missions with well-known, fixed start dates (facts, not sample data).
    public static let all: [FlagshipMission] = [
        .init(id: "jwst", name: "James Webb Space Telescope", agency: "NASA · ESA · CSA", since: ISO.parse("2021-12-25T12:20:00Z")!,
              sinceLabel: "mission elapsed", about: "Infrared observatory at Sun–Earth L2, looking back to the first galaxies.", nasaImageID: "carina_nebula"),
        .init(id: "perseverance", name: "Perseverance · Mars 2020", agency: "NASA JPL", since: ISO.parse("2021-02-18T20:55:00Z")!,
              sinceLabel: "on Mars", about: "Exploring Jezero crater and caching samples for return to Earth.", nasaImageID: "PIA24937"),
        .init(id: "curiosity", name: "Curiosity · Mars Science Laboratory", agency: "NASA JPL", since: ISO.parse("2012-08-06T05:17:00Z")!,
              sinceLabel: "on Mars", about: "Climbing Mount Sharp in Gale crater, still doing science.", nasaImageID: "PIA26680"),
        .init(id: "clipper", name: "Europa Clipper", agency: "NASA JPL", since: ISO.parse("2024-10-14T16:06:00Z")!,
              sinceLabel: "en route to Jupiter", about: "Cruising to Jupiter to study the ocean moon Europa (arrival 2030).", nasaImageID: "PIA26077"),
        .init(id: "voyager", name: "Voyager 1", agency: "NASA JPL", since: ISO.parse("1977-09-05T12:56:00Z")!,
              sinceLabel: "in flight", about: "In interstellar space — the farthest human-made object.", nasaImageID: "PIA06193"),
    ]
}

// MARK: - Home

public struct Weather: Codable, Hashable, Sendable {
    public var temperature: Double
    public var unit: String
    public var condition: String
    public var symbol: String
    public var high: Double?
    public var low: Double?
    public var isDay: Bool
    public var sunrise: Date?
    public var sunset: Date?
    public var source: String
    /// The next twelve hours, when the source provides them.
    public var hours: [Hour] = []
    public var feelsLike: Double? = nil
    public var feelsLikeLabel: String = "Feels like"
    public var briefingWeather: BriefingWeather.Facts? = nil
    public var forecastSentence: String? = nil
    public var currentSource: String? = nil
    public var hourlySource: String? = nil
    public var dailySource: String? = nil
    public var feelsLikeSource: String? = nil
    public var usesAppleWeather: Bool {
        (currentSource ?? source) == "Apple Weather" || (!hours.isEmpty && hourlySource == "Apple Weather")
        || ((high != nil || low != nil) && dailySource == "Apple Weather") || (feelsLike != nil && feelsLikeSource == "Apple Weather")
    }

    public struct Hour: Codable, Hashable, Sendable, Identifiable {
        public var time: Date
        public var temperature: Double
        public var rainChance: Int
        public var symbol: String
        public var rainChanceKnown: Bool? = nil
        public var hasRainChance: Bool { rainChanceKnown ?? true }
        public var id: Date { time }
    }

    /// One line for the day: "Clear now, high 78°. Rain likely around 16:00."
    public var summary: String {
        if let forecastSentence, !forecastSentence.isEmpty, !["unknown", "unavailable"].contains(forecastSentence) { return forecastSentence }
        var parts = ["\(condition) now" + (high.map { ", high \(Int($0.rounded()))°" } ?? "") + (low.map { ", low \(Int($0.rounded()))°" } ?? "")]
        if let wet = hours.first(where: { $0.hasRainChance && $0.rainChance >= 50 }) {
            parts.append("Rain likely around \(ClockPreferences.time(wet.time)) (\(wet.rainChance)%)")
        } else if let peak = hours.filter(\.hasRainChance).map(\.rainChance).max(), !hours.isEmpty {
            parts.append(peak < 20 ? "No rain expected in the next 12 hours" : "Up to \(peak)% chance of rain")
        }
        return parts.joined(separator: ". ") + "."
    }
    public var isWet: Bool { ["rain", "storm", "drizzle", "snow"].contains { condition.lowercased().contains($0) } }
}

public struct AgendaEvent: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    public var location: String
    public var calendar: String
    /// Hex colour of the source calendar when known.
    public var colorHex: String?
    public var source: String
    /// The school calendar item's own web page, when provided by Home Assistant.
    public var url: URL?

    public var plainTitle: String { TaggedTitle(title).title }
    public var tag: String? { TaggedTitle(title).tag }
    /// Compatibility name used by existing event rows; the chip can be any tag.
    public var course: String? { tag }
    /// "today", "tomorrow", "Tue", "Nov 21" — all-day items are due that day; timed ones add the time.
    public func dueLabel(now: Date = .now) -> String {
        let cal = Calendar.current
        let day = cal.isDateInToday(start) ? "today" : cal.isDateInTomorrow(start) ? "tomorrow"
            : start.timeIntervalSince(now) < 6 * 86400 ? start.formatted(.dateTime.weekday(.abbreviated)) : start.formatted(.dateTime.month(.abbreviated).day())
        if allDay { return day }
        return "\(day) \(ClockPreferences.time(start))"
    }

    public init(id: String, title: String, start: Date, end: Date, allDay: Bool = false, location: String = "",
                calendar: String = "", colorHex: String? = nil, source: String, url: URL? = nil) {
        self.id = id; self.title = title; self.start = start; self.end = end; self.allDay = allDay
        self.location = location; self.calendar = calendar; self.colorHex = colorHex; self.source = source; self.url = url
    }
}

// MARK: - AI usage (schema omarchy-wall.usage/1)

public struct UsageReport: Codable, Sendable, Hashable {
    public var schema: String?
    public var generatedAt: String?
    public var mock: Bool?
    public var host: String?
    public var providers: [UsageProvider]?
    public var threads: [UsageThread]?
    public var hosts: [UsageHost]?
    public var t3: UsageT3?

    public var allHosts: [UsageHost] {
        if let hosts, !hosts.isEmpty { return hosts }
        if providers != nil || t3 != nil { return [UsageHost(host: host ?? "this machine", generatedAt: generatedAt, providers: providers ?? [], threads: threads, t3: t3)] }
        return []
    }
    public var generated: Date? { generatedAt.flatMap(ISO.parse) }
}

public struct UsageHost: Codable, Sendable, Hashable, Identifiable {
    public var id: String { host }
    public var host: String
    public var generatedAt: String?
    public var providers: [UsageProvider]
    public var threads: [UsageThread]?
    public var machine: UsageMachine?
    public var t3: UsageT3?
}

public struct UsageT3: Codable, Sendable, Hashable {
    public var prs: [UsagePullRequest]?
}

public struct UsagePullRequest: Codable, Sendable, Hashable {
    public var url: String
    public var state: String?
}

public struct UsageMachine: Codable, Sendable, Hashable {
    public var os: String?
    public var cpuCount: Int?
    public var load1: Double?
    public var memUsedPct: Double?
    public var diskFreeGb: Double?
    public var uptimeS: Int?
}

public struct UsageProvider: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var label: String?
    public var models: [UsageModel]
    public var limits: UsageLimits?
    public var costToday: Double { models.reduce(0) { $0 + ($1.costTodayUsd ?? 0) } }
    public var tokensToday: Int { models.reduce(0) { $0 + ($1.tokensToday.total ?? 0) } }
    public var short: String { String((label ?? id).prefix(2)).lowercased() }
}

public struct UsageModel: Codable, Sendable, Hashable {
    public var model: String
    public var label: String?
    public var tokensToday: UsageTokens
    public var tokensWeek: UsageTokens
    public var costTodayUsd: Double?
    public var costWeekUsd: Double?
}

public struct UsageTokens: Codable, Sendable, Hashable {
    public var input: Int?
    public var output: Int?
    public var total: Int?
}

public struct UsageLimits: Codable, Sendable, Hashable {
    public var fiveHour: UsageWindow?
    public var weekly: UsageWindow?
    public var limitHit: Bool?
    public var estimated: Bool?
}

public struct UsageWindow: Codable, Sendable, Hashable {
    public var usedPct: Double
    public var resetsAt: String?
    public var resets: Date? { resetsAt.flatMap(ISO.parse) }
}

public struct UsageThread: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var provider: String?
    public var model: String?
    public var machine: String?
    public var status: String
    public var durationS: Int?
}

// MARK: - Countdown formatting

public enum Countdown {
    /// "T-03:51:10", "T-4d 01:42:17", "T+00:13:18".
    public static func tMinus(to target: Date, now: Date = .now) -> String {
        label(to: target, now: now)
    }

    public static func label(to target: Date, now: Date = .now, alarm: Bool = false) -> String {
        let future = target > now
        let seconds = Int(abs(target.timeIntervalSince(now)))
        let days = seconds / 86400, hours = seconds / 3600, minutes = seconds / 60
        let sign = future ? "T-" : "T+"
        if future && days > 0 { return "\(sign)\(days)d \((seconds % 86400) / 3600)h" }
        if hours > 0 { return sign + String(format: "%d:%02d:%02d", hours, (seconds % 3600) / 60, seconds % 60) }
        if !future && seconds < 60 { return sign + String(format: "%02d", seconds) }
        if alarm && seconds < 60 { return sign + String(format: "0:%02d", seconds) }
        return sign + String(format: "%02d:%02d", minutes, seconds % 60)
    }

    public static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.down))
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60, sec = s % 60
        let hms = String(format: "%02d:%02d:%02d", h, m, sec)
        return d > 0 ? "\(d)d \(hms)" : hms
    }

    /// Compact form for small widgets: "3h 51m", "4d 1h", "13m", "now".
    public static func compact(to target: Date, now: Date = .now) -> String {
        label(to: target, now: now)
    }

    /// "2 d 15 h", "45 min" — for "T-minus until next event" lines.
    public static func words(to target: Date, now: Date = .now) -> String {
        let s = Int(max(0, target.timeIntervalSince(now)))
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        if d > 0 { return "\(d) d \(h) h" }
        if h > 0 { return "\(h) h \(m) min" }
        return "\(max(m, 0)) min"
    }

    public static func elapsedYears(since: Date, now: Date = .now) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .day], from: since, to: now)
        let y = c.year ?? 0, d = c.day ?? 0
        return y > 0 ? "\(y) y \(d) d" : "\(d) d"
    }
}

/// An active severe-weather alert for the home location (US National Weather Service).
public struct WeatherAlert: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var event: String
    public var severity: String
    public var headline: String
    public var ends: Date?
    public var isSevere: Bool { ["Severe", "Extreme"].contains(severity) }
}

/// The station is visible from home right now.
public struct LookUp: Sendable, Equatable {
    public var azimuth: Double
    public var elevation: Double
    public var rising: Bool
    /// When it drops back below the horizon.
    public var until: Date
    /// Shown by the test hook rather than a real pass.
    public var test: Bool
    public var compass: String { Geo.compass(azimuth) }
    public var headline: String { "ISS · \(rising ? "rising" : "passing") in the \(compass)" }
    public func detail(now: Date = .now) -> String {
        let left = max(1, Int((until.timeIntervalSince(now) / 60).rounded(.up)))
        return "\(Int(max(0, elevation).rounded()))° up · \(left) min left"
    }
}
