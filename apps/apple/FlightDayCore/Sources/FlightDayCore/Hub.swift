import Foundation
import os

/// wallhub (`../omarchy-wall-rust`) — the house's shared backend. When its address is set, every screen reads launches,
/// news, the ISS, plan limits, T3 activity and the background scene from it (one cache for the whole house, no per-device
/// Launch Library budget); without it the apps talk to the public APIs directly.
public enum Hub {
    #if FLIGHTDAY_HOUSE
    public static let defaultURL = Bundle.main.object(forInfoDictionaryKey: "FlightDayDefaultHubURL") as? String ?? ""
    #else
    public static let defaultURL = ""
    #endif
    private static let state = OSAllocatedUnfairLock<URL?>(initialState: Hub.parse(ConnectionConfig.load().wallhubURL))

    static func parse(_ s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !t.isEmpty, let u = URL(string: t), u.scheme?.hasPrefix("http") == true, u.host != nil else { return nil }
        return u
    }

    public static var base: URL? { DemoHouse.enabled ? DemoHouse.connection.baseURL : state.withLock { $0 } }
    public static func configure(_ urlString: String) { let u = parse(urlString); state.withLock { $0 = u }; downUntil.withLock { $0 = .distantPast } }
    public static func url(_ path: String) -> URL? { base.flatMap { URL(string: $0.absoluteString + "/v1/" + path) } }

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        return URLSession(configuration: c)
    }()

    /// Circuit breaker: once a request cannot connect or times out, calls for the next 30 s fail at once, so a dead
    /// wallhub costs one timeout rather than one per feed and the direct sources take over within seconds.
    private static let downUntil = OSAllocatedUnfairLock<Date>(initialState: .distantPast)
    public static var isHeldOff: Bool { downUntil.withLock { $0 > .now } }

    static func json(_ path: String) async throws -> JSONValue {
        if DemoHouse.enabled { return try await DemoHouse.transport.hub(path) }
        guard let u = url(path) else { throw NetCache.NetError.offline("wallhub not set") }
        if isHeldOff { throw NetCache.NetError.offline("wallhub is not answering") }
        do {
            let (data, resp) = try await session.data(from: u)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw NetCache.NetError.http((resp as? HTTPURLResponse)?.statusCode ?? 0) }
            return try JSONValue.parse(data)
        } catch let e as URLError {
            downUntil.withLock { $0 = Date.now.addingTimeInterval(30) }
            throw e
        }
    }

    /// A space feed envelope `{data, fetched_at, stale, …}` → the upstream payload plus its real age.
    static func feed(_ path: String) async throws -> (data: Data, fetchedAt: Date, stale: Bool) {
        let j = try await json(path)
        guard !j["data"].isNull else { throw NetCache.NetError.offline(j["error"].string ?? "no data") }
        return (j["data"].data, j["fetched_at"].date ?? .now, j["stale"].bool ?? false)
    }

    // MARK: Featured mission

    /// `GET /v1/launches/featured`: `{reason, pin_pending, selected: {id, kind, data: <Launch Library launch>}, secondary: [{…}], sources}`.
    public struct Featured: Sendable, Equatable {
        /// The mission that leads every screen (nil when the hub has picked an event rather than a launch, or nothing).
        public var selected: Launch?
        /// Why: "live", "pinned", "window", "priority"…
        public var reason: String
        /// The remaining launches, in the hub's priority order.
        public var secondary: [Launch]
        public var fetchedAt: Date
        /// Selected first, then the rest — the ordered list for manifests and Top Shelf.
        public var ordered: [Launch] { (selected.map { [$0] } ?? []) + secondary }
    }

    public static func parseFeatured(_ data: Data, fetchedAt: Date = .now) throws -> Featured { parseFeatured(try JSONValue.parse(data), fetchedAt: fetchedAt) }

    public static func parseFeatured(_ j: JSONValue, fetchedAt: Date = .now) -> Featured {
        let reason = j["reason"].string ?? ""
        func launch(_ item: JSONValue) -> Launch? { item["kind"].string ?? "launch" == "launch" ? SpaceAPI.mapLaunch(item["data"]) : nil }
        var selected = launch(j["selected"])
        // "live" is the hub's judgement (webcast, late milestones) and must not be second-guessed from the status field.
        if reason == "live" { selected?.hubLive = true }
        return Featured(selected: selected, reason: reason, secondary: j["secondary"].array.compactMap(launch), fetchedAt: fetchedAt)
    }

    /// Fetches the featured mission and keeps a copy on disk for widgets, Top Shelf and intents.
    public static func featured() async throws -> Featured {
        let j = try await json("launches/featured")
        NetCache.shared.store(j.data, key: "hub-featured")
        return parseFeatured(j)
    }

    /// The last featured mission seen by any process of the app, if recent enough to trust.
    public static func cachedFeatured(maxAge: TimeInterval = 20 * 60) -> Featured? {
        guard base != nil, let e = NetCache.shared.cached("hub-featured"), e.age < maxAge, let f = try? parseFeatured(e.data, fetchedAt: e.fetchedAt) else { return nil }
        return f
    }

    /// For widgets, Top Shelf and intents: the hub's pick (fresh, then cached), otherwise the local rules.
    public static func selectionForExtensions(now: Date = .now) async -> MissionSelection {
        if base != nil, let f = (try? await featured()) ?? cachedFeatured() { return MissionSelection(featured: f, now: now) }
        let launches = await SpaceAPI.launchesForWidget()?.value ?? []
        return MissionSelection.select(launches: launches, prefs: SpaceStore.storedPrefs(), hubExpected: base != nil, now: now)
    }

    // MARK: Plan limits (what is left of each subscription window)

    public struct PlanLimit: Codable, Identifiable, Hashable, Sendable {
        public var provider: String
        public var account: String
        public var window: String
        public var usedPercent: Double
        public var resetsAt: Date?
        public var stale: Bool
        public var id: String { "\(provider)-\(account)-\(window)" }
        public var leftPercent: Double { max(0, 100 - usedPercent) }
        public var label: String { provider == "claude" ? "Claude" : provider == "codex" ? "Codex" : provider.capitalized }
        public var windowLabel: String { window == "seven_day" ? "weekly" : window == "five_hour" ? "5-hour" : window.replacingOccurrences(of: "_", with: " ") }
    }

    public struct Limits: Sendable, Equatable {
        public var limits: [PlanLimit]
        public var unavailable: [String]
        public var generatedAt: Date?
        /// Providers the hub cannot measure are hidden, never shown as empty gauges.
        public var visible: [PlanLimit] { limits.filter { !unavailable.contains($0.provider) } }
    }

    public static func limits() async throws -> Limits {
        #if FLIGHTDAY_HOUSE

        let j = try await json("limits")
        let list = j["limits"].array.compactMap { l -> PlanLimit? in
            guard let p = l["provider"].string, let used = l["used_percent"].double else { return nil }
            return PlanLimit(provider: p, account: l["account"].string ?? "", window: l["window"].string ?? "", usedPercent: used,
                             resetsAt: l["resets_at"].date, stale: l["stale"].bool ?? false)
        }
        let limits = Limits(limits: list, unavailable: j["unavailable"].array.compactMap(\.string), generatedAt: j["generated_at"].date)
        SharedContainer.save(limits.visible, key: "hub.limits")
        return limits
    
    
        #else
        throw HAError.protocolError("Builder desk unavailable in Public")
        #endif
    }
    public static func cachedLimits() -> [PlanLimit] {
        #if FLIGHTDAY_HOUSE

        return SharedContainer.load([PlanLimit].self, key: "hub.limits") ?? []
    
        #else
        return []
        #endif
    }

    // MARK: T3 agent activity

    public struct Agent: Codable, Identifiable, Hashable, Sendable {
        public var id: String
        public var title: String
        public var machine: String
        public var model: String
        public var project: String
        public var status: String
        public var startedAt: Date?
        public var endedAt: Date?
        public var isRunning: Bool { status == "running" }
    }
    public struct Activity: Codable, Sendable, Equatable {
        public var running: Int
        public var finishedToday: Int
        public var agents: [Agent]
    }

    public static func activity() async throws -> Activity {
        #if FLIGHTDAY_HOUSE

        let j = try await json("t3")
        var running = 0, finished = 0
        var agents: [Agent] = []
        for h in j["hosts"].array {
            let s = h["summary"]
            running += s["running"].int ?? 0
            finished += s["finished_today"].int ?? 0
            agents += s["agents"].array.compactMap { a in
                guard let id = a["id"].string, let title = a["title"].string else { return nil }
                return Agent(id: id, title: title, machine: a["machine"].string ?? h["host"].string ?? "", model: a["model"].string ?? "",
                             project: a["project_title"].string ?? "", status: a["status"].string ?? "", startedAt: a["started_at"].date, endedAt: a["ended_at"].date)
            }
        }
        agents.sort { ($0.isRunning ? 1 : 0, $0.startedAt ?? .distantPast) > ($1.isRunning ? 1 : 0, $1.startedAt ?? .distantPast) }
        return Activity(running: running, finishedToday: finished, agents: agents)
    
    
        #else
        throw HAError.protocolError("Builder desk unavailable in Public")
        #endif
    }

    // MARK: Shared background scene

    /// The one live stream wallhub picked for every screen (launch webcast > pad cam > ISS / NASA rotation).
    public struct Stream: Sendable, Equatable {
        public var title: String
        public var kind: String
        public var url: URL
        public var videoID: String?
        public var isYouTube: Bool
        public var live: Bool
    }

    public static func parseStream(_ j: JSONValue) -> Stream? {
        guard let url = j["url"].url else { return nil }
        return Stream(title: j["title"].string ?? j["launch"]["name"].string ?? "Live", kind: j["kind"].string ?? "", url: url,
                      videoID: j["video_id"].string, isYouTube: j["is_youtube"].bool ?? false, live: j["live"].bool ?? false)
    }

    /// The shared scene plus the shared live stream, in one request.
    public static func sceneAndStream() async throws -> (scene: (backdrop: Backdrop, reason: String)?, stream: Stream?) {
        let j = try await json("background/now")
        return (scene(from: j), parseStream(j["stream"]))
    }

    public static func scene() async throws -> (backdrop: Backdrop, reason: String)? { scene(from: try await json("background/now")) }

    static func scene(from j: JSONValue) -> (backdrop: Backdrop, reason: String)? {
        let item = j["item"]
        guard let id = item["id"].string else { return nil }
        // Prefer the hub's own cached copy (LAN, already downscaled).
        let cached = item["cached_src"].string.flatMap { p in base.flatMap { URL(string: $0.absoluteString + p) } }
        guard let src = cached ?? item["src"].url else { return nil }
        return (Backdrop(id: "hub:\(id)", source: .remote(src), title: item["title"].string ?? "", credit: item["credit"].string ?? "", tags: []), j["reason"].string ?? "rotation")
    }

    // MARK: General headlines and the picture of the day

    /// General-news headlines (NPR, BBC, PBS…) as collected by the hub.
    public static func headlines() async throws -> [NewsArticle] {
        let f = try await feed("headlines")
        return try JSONValue.parse(f.data)["items"].array.compactMap { n in
            guard let title = n["title"].string, let at = n["published_at"].date else { return nil }
            return NewsArticle(id: n["url"].string ?? title, title: title.trimmingCharacters(in: .whitespacesAndNewlines), site: n["source"].string ?? "",
                               url: n["url"].url, imageURL: nil, publishedAt: at)
        }
    }

    /// NASA's picture of the day through the hub (which falls back to the NASA Image Library when APOD itself is down).
    public static func apod() async throws -> SpaceAPI.APOD? {
        let j = try JSONValue.parse(try await feed("apod").data)
        guard j["media_type"].string == "image", let url = j["url"].url ?? j["hdurl"].url, let title = j["title"].string else { return nil }
        let from = j["source"].string == "nasa-images" ? "NASA Image Library" : "APOD"
        return SpaceAPI.APOD(title: title, url: url, credit: "\(from) · " + (j["copyright"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "NASA"))
    }

    // MARK: Passes over home

    public struct Pass: Codable, Sendable, Equatable, Identifiable {
        public var rise: Date
        public var culmination: Date?
        public var set: Date?
        public var maxElevation: Double
        /// Sunlit against a dark sky — worth going outside for.
        public var visible: Bool
        public var id: Date { rise }
        /// "max 54° · 11 min · in shadow"
        public var summary: String {
            var parts = ["max \(Int(maxElevation.rounded()))°"]
            if let set { parts.append("\(max(1, Int((set.timeIntervalSince(rise) / 60).rounded()))) min") }
            parts.append(visible ? "visible" : "in shadow")
            return parts.joined(separator: " · ")
        }
    }

    /// The next pass of an object over home (wallhub computes it from the home location it reads from Home Assistant).
    public static func nextPass(objectID: String = "25544") async -> Pass? {
        guard let j = try? await json("objects/\(objectID)/passes"), j["available"].bool != false else { return nil }
        let list = (j["passes"].array.isEmpty ? j["data"].array : j["passes"].array).compactMap { p -> Pass? in
            guard let rise = p["rise"].date else { return nil }
            return Pass(rise: rise, culmination: p["culmination"].date, set: p["set"].date, maxElevation: p["max_elevation_deg"].double ?? 0, visible: p["visible"].bool ?? false)
        }.filter { ($0.set ?? $0.rise) > .now }.sorted { $0.rise < $1.rise }
        return list.first { $0.visible } ?? list.first
    }

    // MARK: AI brief and AI news

    /// The daily AI brief wallhub receives (`/v1/ai/brief`): a few bullets, each with the article it came from.
    public struct AIBrief: Codable, Sendable, Equatable {
        public struct Bullet: Codable, Sendable, Equatable, Identifiable {
            public var text: String
            public var sourceTitle: String
            public var url: URL?
            public var id: String { text }
        }
        public var bullets: [Bullet]
        public var generatedAt: Date?
        public var model: String
    }

    /// nil when the hub has no brief or marks it stale — the section is then simply not shown.
    public static func aiBrief() async -> AIBrief? {
        guard let j = try? await json("ai/brief"), j["stale"].bool != true else { return nil }
        let bullets = j["bullets"].array.compactMap { b -> AIBrief.Bullet? in
            guard let text = b["text"].string, !text.isEmpty else { return nil }
            return AIBrief.Bullet(text: text, sourceTitle: b["source_title"].string ?? "", url: b["url"].url)
        }
        return bullets.isEmpty ? nil : AIBrief(bullets: bullets, generatedAt: j["generated_at"].date, model: j["model"].string ?? "")
    }

    public static func aiNews() async -> [NewsArticle] {
        guard let f = try? await feed("ai/news"), !f.stale, let j = try? JSONValue.parse(f.data) else { return [] }
        return j["items"].array.compactMap { n in
            guard let title = n["title"].string, let at = n["published_at"].date else { return nil }
            return NewsArticle(id: n["id"].string ?? title, title: title, site: n["source"].string ?? "", url: n["url"].url, imageURL: nil, publishedAt: at)
        }
    }

    // MARK: Tracked objects (ISS, Hubble, Tiangong, visiting vehicles)

    public struct OrbitObject: Identifiable, Hashable, Sendable {
        public var id: String
        public var name: String
        public var position: GeoPoint
        public var altitudeKm: Double
        public var velocityKms: Double
    }

    public static func objects() async throws -> [OrbitObject] {
        try await json("objects")["data"].array.compactMap { o in
            guard o["available"].bool != false, let id = o["id"].string, let la = o["position"]["latitude"].double, let lo = o["position"]["longitude"].double else { return nil }
            let raw = o["name"].string ?? id
            let name = raw.hasPrefix("ISS") ? "ISS" : raw.hasPrefix("CSS") ? "Tiangong" : raw == "HST" ? "Hubble" : raw.capitalized
            return OrbitObject(id: id, name: name, position: GeoPoint(latitude: la, longitude: lo),
                               altitudeKm: o["position"]["altitude_km"].double ?? 0, velocityKms: o["position"]["velocity_km_s"].double ?? 0)
        }
    }
}
