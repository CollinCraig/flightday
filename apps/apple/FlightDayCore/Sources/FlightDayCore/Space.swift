import Foundation

/// Public space data: Launch Library 2, Spaceflight News, wheretheiss.at, NASA APOD, Open-Meteo.
/// All calls go through `NetCache`; the `cached…` variants read disk only (widgets, Top Shelf).
public enum SpaceAPI {
    public struct Loaded<T: Sendable>: Sendable {
        public let value: T
        public let fetchedAt: Date
        public let stale: Bool
    }

    static let ll = "https://ll.thespacedevs.com/2.3.0"

    public enum Key {
        public static let launches = "ll2-launches"
        public static let events = "ll2-events"
        public static let astronauts = "ll2-astronauts"
        public static let expeditions = "ll2-expeditions"
        public static let news = "snapi-articles"
    }

    // MARK: Launches

    /// wallhub first: one cache for the whole house. Falls through to the public API when the hub is unset or down.
    private static func viaHub(_ path: String, key: String, ttl: TimeInterval) async -> NetCache.Entry? {
        guard Hub.base != nil else { return nil }
        if let c = NetCache.shared.cached(key), c.age < min(ttl, 300) { return NetCache.Entry(data: c.data, fetchedAt: c.fetchedAt, stale: false) }
        guard let f = try? await Hub.feed(path) else { return nil }
        NetCache.shared.store(f.data, key: key, fetchedAt: f.fetchedAt)
        return NetCache.Entry(data: f.data, fetchedAt: f.fetchedAt, stale: f.stale)
    }

    public static func launches(ttl: TimeInterval = 1800) async throws -> Loaded<[Launch]> {
        if let e = await viaHub("launches", key: Key.launches, ttl: ttl), let v = try? parseLaunches(e.data), !v.isEmpty {
            return Loaded(value: v, fetchedAt: e.fetchedAt, stale: e.stale)
        }
        let e = try await NetCache.shared.get(URL(string: "\(ll)/launches/upcoming/?limit=10&mode=detailed")!, key: Key.launches, ttl: ttl)
        return Loaded(value: try parseLaunches(e.data), fetchedAt: e.fetchedAt, stale: e.stale)
    }

    public static func cachedLaunches() -> Loaded<[Launch]>? {
        guard let e = NetCache.shared.cached(Key.launches), let v = try? parseLaunches(e.data) else { return nil }
        return Loaded(value: v, fetchedAt: e.fetchedAt, stale: e.age > 1800)
    }

    /// Cached launches when fresh enough, otherwise one network attempt; never throws (widgets).
    public static func launchesForWidget(maxAge: TimeInterval = 3600) async -> Loaded<[Launch]>? {
        if let c = cachedLaunches(), Date.now.timeIntervalSince(c.fetchedAt) < maxAge { return c }
        return (try? await launches(ttl: maxAge)) ?? cachedLaunches()
    }

    public static func parseLaunches(_ data: Data) throws -> [Launch] {
        try JSONValue.parse(data)["results"].array.compactMap(mapLaunch).sorted { $0.net < $1.net }
    }

    static func image(_ o: JSONValue) -> URL? { o["image_url"].url ?? o["thumbnail_url"].url }
    static func thumb(_ o: JSONValue) -> URL? { o["thumbnail_url"].url ?? o["image_url"].url }

    static let agencies: [String: String] = [
        "National Aeronautics and Space Administration": "NASA",
        "Russian Federal Space Agency (ROSCOSMOS)": "Roscosmos",
        "China National Space Administration": "CNSA",
        "European Space Agency": "ESA",
        "Japan Aerospace Exploration Agency": "JAXA",
        "Canadian Space Agency": "CSA",
        "China Aerospace Science and Technology Corporation": "CASC",
        "Indian Space Research Organization": "ISRO",
        "United Launch Alliance": "ULA",
        "Rocket Lab Ltd": "Rocket Lab",
    ]

    static func firstSentence(_ text: String?) -> String {
        let t = (text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard t.count > 20 else { return t }
        var idx = t.index(t.startIndex, offsetBy: 20)
        while idx < t.endIndex, t.distance(from: t.startIndex, to: idx) < 180 {
            if ".!?".contains(t[idx]) {
                let next = t.index(after: idx)
                if next == t.endIndex || t[next] == " " { return String(t[...idx]) }
            }
            idx = t.index(after: idx)
        }
        return String(t.prefix(170))
    }

    static func mapLaunch(_ r: JSONValue) -> Launch? {
        guard let id = r["id"].string, let name = r["name"].string, let net = r["net"].date else { return nil }
        var launch = mapLaunchFields(r, id: id, name: name, net: net)
        launch?.timeline = r["timeline"].array.compactMap { t in
            guard let label = t["type"]["abbrev"].string ?? t["type"]["description"].string, let rel = t["relative_time"].string,
                  let offset = Launch.Milestone.seconds(rel) else { return nil }
            return Launch.Milestone(label: label, offset: offset)
        }.sorted { $0.offset < $1.offset }
        return launch
    }

    private static func mapLaunchFields(_ r: JSONValue, id: String, name: String, net: Date) -> Launch? {
        let cfg = r["rocket"]["configuration"]
        let lsp = r["launch_service_provider"]
        let sortedURLs: (JSONValue) -> [JSONValue] = { $0.array.sorted { ($0["priority"].int ?? 99) < ($1["priority"].int ?? 99) } }
        let vids = sortedURLs(r["vid_urls"]), infos = sortedURLs(r["info_urls"])
        let parts = name.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        let lspName = lsp["name"].string ?? ""
        let abbrev = lsp["abbrev"].string ?? lspName
        let provider = agencies[lspName] ?? (lspName.count > 26 && !abbrev.isEmpty ? abbrev : lspName)
        let precision = r["net_precision"]["id"].int
        return Launch(
            id: id, name: name,
            rocket: cfg["name"].string ?? parts.first ?? name,
            mission: r["mission"]["name"].string ?? (parts.count > 1 ? parts[1] : parts.first ?? name),
            type: r["mission"]["type"].string ?? "",
            orbit: r["mission"]["orbit"]["abbrev"].string ?? "",
            about: firstSentence(r["mission"]["description"].string),
            provider: provider, abbrev: abbrev,
            logoURL: thumb(lsp["logo"]) ?? thumb(lsp["social_logo"]),
            pad: r["pad"]["name"].string ?? "",
            location: r["pad"]["location"]["name"].string ?? "",
            net: net, precise: precision.map { $0 <= 2 } ?? true,
            status: r["status"]["abbrev"].string ?? "TBD",
            statusName: r["status"]["name"].string ?? "",
            imageURL: image(r["image"]) ?? image(cfg["image"]),
            credit: r["image"]["credit"].string ?? "",
            webcastURL: vids.first?["url"].url,
            webcastLive: r["webcast_live"].bool ?? false || vids.contains { $0["live"].bool == true },
            infoURL: infos.first?["url"].url,
            programs: r["program"].array.compactMap { $0["name"].string },
            padLatitude: r["pad"]["latitude"].double, padLongitude: r["pad"]["longitude"].double,
            isUS: isUS(r["pad"]),
            vehicleFlights: cfg["total_launch_count"].int,
            boosterReturn: r["rocket"]["launcher_stage"].array.contains { st in
                let landing = st["landing"]
                return landing["attempt"].bool != false && (landing["type"]["abbrev"].string == "RTLS" || (landing["landing_location"]["abbrev"].string ?? landing["location"]["abbrev"].string ?? "").hasPrefix("LZ"))
            },
            probability: r["probability"].int.flatMap { $0 >= 0 ? $0 : nil }
        )
    }

    static func isUS(_ pad: JSONValue) -> Bool {
        let codes = [pad["country"]["alpha_2_code"].string, pad["country"]["alpha_3_code"].string, pad["country_code"].string,
                     pad["location"]["country"]["alpha_2_code"].string, pad["location"]["country"]["alpha_3_code"].string, pad["location"]["country_code"].string]
        if codes.contains(where: { $0 == "US" || $0 == "USA" }) { return true }
        let name = pad["location"]["name"].string ?? ""
        return name.hasSuffix("USA") || name.hasSuffix("United States of America")
    }

    // MARK: Events

    public static func events(ttl: TimeInterval = 3600) async throws -> Loaded<[SpaceEvent]> {
        var hub = await viaHub("events", key: Key.events, ttl: ttl)
        if hub == nil { hub = try await NetCache.shared.get(URL(string: "\(ll)/events/upcoming/?limit=12")!, key: Key.events, ttl: ttl) }
        let e = hub!
        let list = try JSONValue.parse(e.data)["results"].array.compactMap(mapEvent).sorted { $0.date < $1.date }
        return Loaded(value: list, fetchedAt: e.fetchedAt, stale: e.stale)
    }

    static func mapEvent(_ r: JSONValue) -> SpaceEvent? {
        guard let id = r["id"].string, let name = r["name"].string, let date = r["date"].date else { return nil }
        let p = r["date_precision"]["id"].int
        let vids = r["vid_urls"].array.sorted { ($0["priority"].int ?? 99) < ($1["priority"].int ?? 99) }
        return SpaceEvent(id: id, name: name, type: r["type"]["name"].string ?? "Event", date: date,
                          precise: p.map { $0 <= 2 } ?? true, dayPrecise: p.map { $0 <= 5 } ?? true,
                          location: r["location"].string ?? "", imageURL: image(r["image"]),
                          about: firstSentence(r["description"].string), webcastURL: vids.first?["url"].url,
                          webcastLive: r["webcast_live"].bool ?? false)
    }

    // MARK: Crew

    public static func crew(ttl: TimeInterval = 6 * 3600) async throws -> Loaded<Crew> {
        _ = await viaHub("astronauts", key: Key.astronauts, ttl: ttl)   // refreshes the shared cache file when the hub is up
        async let a = try? NetCache.shared.get(URL(string: "\(ll)/astronauts/?in_space=true&limit=40")!, key: Key.astronauts, ttl: ttl)
        async let x = try? NetCache.shared.get(URL(string: "\(ll)/expeditions/?is_active=true&mode=detailed&limit=6")!, key: Key.expeditions, ttl: ttl)
        let (astros, exps) = await (a, x)
        guard astros != nil || exps != nil else { throw NetCache.NetError.offline("crew unavailable") }
        let crew = mapCrew(astronauts: astros.flatMap { try? JSONValue.parse($0.data)["results"].array } ?? [],
                           expeditions: exps.flatMap { try? JSONValue.parse($0.data)["results"].array } ?? [])
        return Loaded(value: crew, fetchedAt: astros?.fetchedAt ?? exps?.fetchedAt ?? .now, stale: (astros?.stale ?? true) && (exps?.stale ?? true))
    }

    static func agencyName(_ a: JSONValue) -> String {
        guard let n = a["name"].string else { return "" }
        return agencies[n] ?? a["abbrev"].string ?? n
    }

    static func mapCrew(astronauts: [JSONValue], expeditions: [JSONValue]) -> Crew {
        var stations: [Station] = []
        var placed = Set<String>()
        for ex in expeditions {
            let name = ex["spacestation"]["name"].string ?? ex["name"].string ?? "Station"
            var idx = stations.firstIndex { $0.name == name }
            if idx == nil {
                let short = name.localizedCaseInsensitiveContains("international") ? "ISS"
                    : name.replacingOccurrences(of: " Space Station", with: "", options: .caseInsensitive)
                stations.append(Station(name: name, short: short, expedition: ex["name"].string ?? "", people: []))
                idx = stations.count - 1
            }
            for c in ex["crew"].array {
                let a = c["astronaut"]
                guard let id = a["id"].string, let n = a["name"].string, placed.insert(id).inserted else { continue }
                stations[idx!].people.append(CrewMember(id: id, name: n, agency: agencyName(a["agency"]), role: c["role"]["role"].string ?? ""))
            }
        }
        let others = astronauts.filter { $0["type"]["name"].string != "Non-Human" }.compactMap { a -> CrewMember? in
            guard let id = a["id"].string, let n = a["name"].string, !placed.contains(id) else { return nil }
            return CrewMember(id: id, name: n, agency: agencyName(a["agency"]), role: "")
        }
        if !others.isEmpty {
            stations.append(Station(name: stations.isEmpty ? "In orbit" : "In transit", short: stations.isEmpty ? "Orbit" : "Transit", expedition: "", people: others))
        }
        return Crew(stations: stations.filter { !$0.people.isEmpty })
    }

    // MARK: News

    public static func news(ttl: TimeInterval = 900) async throws -> Loaded<[NewsArticle]> {
        if let e = await viaHub("news", key: Key.news, ttl: ttl), let v = try? parseNews(e.data), !v.isEmpty {
            return Loaded(value: v, fetchedAt: e.fetchedAt, stale: e.stale)
        }
        let e = try await NetCache.shared.get(URL(string: "https://api.spaceflightnewsapi.net/v4/articles/?limit=14")!, key: Key.news, ttl: ttl)
        return Loaded(value: try parseNews(e.data), fetchedAt: e.fetchedAt, stale: e.stale)
    }

    public static func cachedNews() -> [NewsArticle] {
        NetCache.shared.cached(Key.news).flatMap { try? parseNews($0.data) } ?? []
    }

    static func parseNews(_ data: Data) throws -> [NewsArticle] {
        try JSONValue.parse(data)["results"].array.compactMap { n in
            guard let id = n["id"].string, let title = n["title"].string, let at = n["published_at"].date else { return nil }
            return NewsArticle(id: id, title: title.trimmingCharacters(in: .whitespacesAndNewlines), site: n["news_site"].string ?? "",
                               url: n["url"].url, imageURL: n["image_url"].url, publishedAt: at)
        }
    }

    // MARK: ISS

    static let liveSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        return URLSession(configuration: c)
    }()

    public static func issFix() async throws -> ISSFix {
        var j: JSONValue = .null
        if let f = try? await Hub.feed("iss") { j = (try? JSONValue.parse(f.data)) ?? .null }
        if j["latitude"].double == nil {
            if DemoHouse.enabled && DemoHouse.selection.space == .snapshot { j = try JSONValue.parse(await DemoHouse.transport.cachedPayload("iss")) }
            else {
            let (data, _) = try await liveSession.data(from: URL(string: "https://api.wheretheiss.at/v1/satellites/25544?units=kilometers")!)
            j = try JSONValue.parse(data)
            }
        }
        guard let lat = j["latitude"].double, let lon = j["longitude"].double else { throw NetCache.NetError.offline("bad ISS fix") }
        return ISSFix(latitude: lat, longitude: lon, altitudeKm: j["altitude"].double ?? 0, velocityKmh: j["velocity"].double ?? 0,
                      visibility: j["visibility"].string ?? "", timestamp: Date(timeIntervalSince1970: j["timestamp"].double ?? Date.now.timeIntervalSince1970))
    }

    /// Ground track from 45 minutes ago to 50 minutes ahead (one full orbit), in two requests of ≤ 10 timestamps.
    public static func issTrack(around now: Date = .now) async -> [GeoPoint] {
        if DemoHouse.enabled && DemoHouse.selection.space == .snapshot { return [] }
        let t = Int(now.timeIntervalSince1970)
        let stamps = stride(from: -45 * 60, through: 50 * 60, by: 5 * 60).map { t + $0 }
        var out: [GeoPoint] = []
        for chunk in stride(from: 0, to: stamps.count, by: 10).map({ Array(stamps[$0..<min($0 + 10, stamps.count)]) }) {
            let q = chunk.map(String.init).joined(separator: ",")
            guard let url = URL(string: "https://api.wheretheiss.at/v1/satellites/25544/positions?timestamps=\(q)&units=kilometers"),
                  let (data, _) = try? await liveSession.data(from: url), let j = try? JSONValue.parse(data) else { return out }
            out += j.array.compactMap { p in
                guard let la = p["latitude"].double, let lo = p["longitude"].double else { return nil }
                return GeoPoint(latitude: la, longitude: lo)
            }
        }
        return out
    }

    // MARK: APOD

    public struct APOD: Sendable, Hashable {
        public var title: String
        public var url: URL
        public var credit: String
    }

    public static func apod(key: String) async -> APOD? {
        let k = key.isEmpty ? "DEMO_KEY" : key
        guard let url = URL(string: "https://api.nasa.gov/planetary/apod?api_key=\(k)&thumbs=true"),
              let e = try? await NetCache.shared.get(url, key: "apod", ttl: 6 * 3600), let j = try? JSONValue.parse(e.data) else { return nil }
        let title = j["title"].string ?? ""
        // The API has been returning placeholder "NASA Science" logo entries; never show those.
        guard j["media_type"].string == "image", let u = j["hdurl"].url ?? j["url"].url,
              !title.isEmpty, !title.localizedCaseInsensitiveContains("nasa science"), !u.absoluteString.contains("logo") else { return nil }
        return APOD(title: title, url: u, credit: "APOD · " + (j["copyright"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "NASA"))
    }

    // MARK: Weather (Open-Meteo)

    public static func weather(at p: GeoPoint, fahrenheit: Bool = true, cacheKey: String = "open-meteo") async throws -> Weather {
        if DemoHouse.enabled { return try DemoWeather.current() }
        let u = "https://api.open-meteo.com/v1/forecast?latitude=\(String(format: "%.3f", p.latitude))&longitude=\(String(format: "%.3f", p.longitude))"
            + "&current=temperature_2m,weather_code,is_day&daily=temperature_2m_max,temperature_2m_min,sunrise,sunset,weather_code,precipitation_probability_max,wind_speed_10m_max,uv_index_max"
            + "&hourly=temperature_2m,precipitation_probability,precipitation,weather_code,is_day"
            + "&temperature_unit=\(fahrenheit ? "fahrenheit" : "celsius")&timezone=auto&timeformat=unixtime&forecast_days=2"
        let e = try await NetCache.shared.get(URL(string: u)!, key: cacheKey, ttl: 900)
        let j = try JSONValue.parse(e.data)
        guard let t = j["current"]["temperature_2m"].double else { throw NetCache.NetError.offline("no weather") }
        let (cond, sym) = wmo(j["current"]["weather_code"].int ?? 0, day: j["current"]["is_day"].int != 0)
        let d = j["daily"]
        var w = Weather(temperature: t, unit: fahrenheit ? "°F" : "°C", condition: cond, symbol: sym,
                        high: d["temperature_2m_max"][0].double, low: d["temperature_2m_min"][0].double,
                        isDay: j["current"]["is_day"].int != 0,
                        sunrise: d["sunrise"][0].double.map(Date.init(timeIntervalSince1970:)),
                        sunset: d["sunset"][0].double.map(Date.init(timeIntervalSince1970:)), source: "Open-Meteo")
        let h = j["hourly"]
        let now = Date.now.addingTimeInterval(-1800)
        w.hours = h["time"].array.enumerated().compactMap { i, ts in
            guard let unix = ts.double, let temp = h["temperature_2m"][i].double else { return nil }
            let at = Date(timeIntervalSince1970: unix)
            guard at > now else { return nil }
            return Weather.Hour(time: at, temperature: temp, rainChance: h["precipitation_probability"][i].int ?? 0,
                                symbol: wmo(h["weather_code"][i].int ?? 0, day: h["is_day"][i].int != 0).1)
        }.prefix(12).map { $0 }
        w.briefingWeather = BriefingWeather.Facts(source: "Open-Meteo", at: e.stale ? .distantPast : e.fetchedAt, date: d["time"][0].double.map { BriefingWeather.day(Date(timeIntervalSince1970: $0)) } ?? "", highC: w.high.map { fahrenheit ? ($0 - 32) * 5 / 9 : $0 }, lowC: w.low.map { fahrenheit ? ($0 - 32) * 5 / 9 : $0 })
        if let code = d["weather_code"][0].int { w.briefingWeather?.condition = wmo(code, day: true).0 }
        w.briefingWeather?.rainChance = d["precipitation_probability_max"][0].double
        w.briefingWeather?.uv = d["uv_index_max"][0].double
        if let wind = d["wind_speed_10m_max"][0].double {
            if j["daily_units"]["wind_speed_10m_max"].string == "km/h" { w.briefingWeather?.windKmh = wind }
            if j["daily_units"]["wind_speed_10m_max"].string == "mph" { w.briefingWeather?.windKmh = wind * 1.609344 }
        }
        w.briefingWeather?.hours = h["time"].array.enumerated().compactMap { i, value in value.double.map { BriefingWeather.Hour(time: Date(timeIntervalSince1970: $0), chance: h["precipitation_probability"][i].double) } }
        return w
    }

    /// Active alerts for a point from the US National Weather Service (free, no key; empty outside the US).
    public static func weatherAlerts(at p: GeoPoint) async -> [WeatherAlert] {
        guard let url = URL(string: "https://api.weather.gov/alerts/active?point=\(String(format: "%.3f", p.latitude)),\(String(format: "%.3f", p.longitude))"),
              let e = try? await NetCache.shared.get(url, key: "nws-alerts", ttl: 600, headers: ["Accept": "application/geo+json"]),
              let j = try? JSONValue.parse(e.data) else { return [] }
        return j["features"].array.compactMap { f in
            let a = f["properties"]
            guard let id = a["id"].string ?? f["id"].string, let event = a["event"].string else { return nil }
            return WeatherAlert(id: id, event: event, severity: a["severity"].string ?? "", headline: a["headline"].string ?? event, ends: a["ends"].date ?? a["expires"].date)
        }
    }

    /// Weather at a launch pad around launch time (Open-Meteo): wind, gusts, cloud, temperature, chance of rain.
    public struct PadWeather: Sendable, Equatable {
        public var at: Date
        public var windKmh: Double
        public var gustKmh: Double?
        public var cloudPercent: Int
        public var temperatureC: Double
        public var rainChance: Int?
        /// true = the hour of launch from the forecast; false = conditions now (launch is beyond the forecast range).
        public var forLaunchHour: Bool
        public var line: String {
            var parts = ["wind \(Int(windKmh.rounded())) km/h" + (gustKmh.map { ", gusts \(Int($0.rounded()))" } ?? ""), "cloud \(cloudPercent)%", "\(Int((temperatureC * 9 / 5 + 32).rounded()))°F"]
            if let r = rainChance, r >= 10 { parts.append("rain \(r)%") }
            return parts.joined(separator: " · ")
        }
    }

    public static func padWeather(latitude: Double, longitude: Double, at net: Date) async -> PadWeather? {
        let u = "https://api.open-meteo.com/v1/forecast?latitude=\(String(format: "%.3f", latitude))&longitude=\(String(format: "%.3f", longitude))"
            + "&hourly=wind_speed_10m,wind_gusts_10m,cloud_cover,temperature_2m,precipitation_probability&timeformat=unixtime&forecast_days=10&timezone=UTC"
        guard let url = URL(string: u), let e = try? await NetCache.shared.get(url, key: "padwx-" + NetCache.slug(u), ttl: 1800), let j = try? JSONValue.parse(e.data) else { return nil }
        let h = j["hourly"]
        let times = h["time"].array.compactMap(\.double)
        guard !times.isEmpty else { return nil }
        let inRange = net.timeIntervalSince1970 <= (times.last ?? 0) + 3600 && net.timeIntervalSinceNow > -6 * 3600
        let target = inRange ? net.timeIntervalSince1970 : Date.now.timeIntervalSince1970
        guard let i = times.indices.min(by: { abs(times[$0] - target) < abs(times[$1] - target) }), let wind = h["wind_speed_10m"][i].double else { return nil }
        return PadWeather(at: Date(timeIntervalSince1970: times[i]), windKmh: wind, gustKmh: h["wind_gusts_10m"][i].double, cloudPercent: h["cloud_cover"][i].int ?? 0,
                          temperatureC: h["temperature_2m"][i].double ?? 0, rainChance: h["precipitation_probability"][i].int, forLaunchHour: inRange)
    }

    static func wmo(_ code: Int, day: Bool) -> (String, String) {
        switch code {
        case 0: ("Clear", day ? "sun.max.fill" : "moon.stars.fill")
        case 1, 2: ("Partly cloudy", day ? "cloud.sun.fill" : "cloud.moon.fill")
        case 3: ("Overcast", "cloud.fill")
        case 45, 48: ("Fog", "cloud.fog.fill")
        case 51...57: ("Drizzle", "cloud.drizzle.fill")
        case 61...67, 80...82: ("Rain", "cloud.rain.fill")
        case 71...77, 85, 86: ("Snow", "cloud.snow.fill")
        case 95...99: ("Storm", "cloud.bolt.rain.fill")
        default: ("Cloudy", "cloud.fill")
        }
    }

    // MARK: Usage

    public static func usage(from urlString: String) async throws -> UsageReport {
        #if FLIGHTDAY_HOUSE

        guard let url = URL(string: urlString), url.scheme != nil else { throw NetCache.NetError.offline("bad usage URL") }
        let e = try await NetCache.shared.get(url, key: "usage", ttl: 60)
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode(UsageReport.self, from: e.data)
    
    
        #else
        throw HAError.protocolError("Builder desk unavailable in Public")
        #endif
    }
}
