import Foundation

public protocol RainNowcastProviding: Sendable {
    func forecast(home: GeoPoint, now: Date) async throws -> RainNowcast
    func delivery(_ json: JSONValue, now: Date) async throws -> RainNowcast
}
extension RainNowcastProviding {
    public func delivery(_ json: JSONValue, now: Date) async throws -> RainNowcast {
        if DemoHouse.enabled, json["source"].string == "demo" { return try DemoWeather.rain(json, now: DemoHouse.now) }
        return try AppleRainAdapter.parse(json, now: now)
    }
}

/// Source-neutral intervals; adapters own units, thresholds and timestamp semantics.
public struct RainNowcast: Sendable, Equatable {
    public struct Point: Sendable, Equatable {
        public var start: Date
        public var end: Date
        public var wet: Bool
        public var intensity: String?
        public var amountMm: Double?
        public var probability: Double?
        public init(start: Date, end: Date, wet: Bool, intensity: String? = nil, amountMm: Double? = nil, probability: Double? = nil) {
            self.start = start; self.end = end; self.wet = wet; self.intensity = intensity; self.amountMm = amountMm; self.probability = probability
        }
    }
    public let fetchedAt: Date
    public let source: String
    public let resolutionMinutes: Int
    public let points: [Point]
    public let expiresAt: Date?
    public let attributionURL: URL?
    public let authoritativeDry: Bool
    public let authoritativeSummary: String?
    public init(fetchedAt: Date, source: String, resolutionMinutes: Int, points: [Point], expiresAt: Date? = nil, attributionURL: URL? = nil, authoritativeDry: Bool = false, authoritativeSummary: String? = nil) {
        self.fetchedAt = fetchedAt; self.source = source; self.resolutionMinutes = resolutionMinutes; self.points = points
        self.expiresAt = expiresAt; self.attributionURL = attributionURL; self.authoritativeDry = authoritativeDry
        self.authoritativeSummary = authoritativeSummary
    }
    public func usable(now: Date) -> Bool {
        (-300..<1800).contains(now.timeIntervalSince(fetchedAt)) && (expiresAt == nil || expiresAt! > now)
            && points.contains { $0.start <= now && $0.end > now }
    }
    public var message: String? { summary(now: fetchedAt) }
    public static func parse(_ json: JSONValue, now: Date) throws -> RainNowcast {
        let series = json["minutely_15"]
        let points: [Point] = series["time"].array.enumerated().compactMap { index, value in
            guard let timestamp = value.double, timestamp.isFinite,
                  let amount = series["precipitation"][index].double, amount.isFinite, amount >= 0 else { return nil }
            // The precipitation sum at t describes [t−900, t).
            let end = Date(timeIntervalSince1970: timestamp), start = end.addingTimeInterval(-900)
            guard end > now, start < now.addingTimeInterval(7200) else { return nil }
            let probability = series["precipitation_probability"][index].double.flatMap { $0.isFinite && (0...100).contains($0) ? $0 : nil }
            return Point(start: start, end: end, wet: amount >= 0.1,
                         intensity: amount < 0.1 ? nil : amount < 1 ? "light" : amount <= 4 ? "moderate" : "heavy",
                         amountMm: amount, probability: probability)
        }.sorted { $0.start < $1.start }
        guard !points.isEmpty else { throw HAError.protocolError("Rain forecast unavailable") }
        return RainNowcast(fetchedAt: now, source: "Open-Meteo · 15 min forecast", resolutionMinutes: 15, points: points)
    }
    public func summary(now: Date) -> String? {
        guard usable(now: now) else { return nil }
        if authoritativeDry { return points.allSatisfy({ !$0.wet }) ? "No rain in the next hour" : nil }
        if let authoritativeSummary { return authoritativeSummary.isEmpty ? nil : AppleRainAdapter.localizedSummary(authoritativeSummary) }
        let horizon = now.addingTimeInterval(7200)
        let list = points.filter { $0.start < horizon && $0.end > now && $0.end > $0.start }.sorted { $0.start < $1.start }
        guard let current = list.first, current.start <= now else { return nil }
        var covered = current.end
        if current.wet {
            for next in list.dropFirst() {
                guard abs(next.start.timeIntervalSince(covered)) <= 1 else { break }
                if !next.wet {
                    let end = min(next.start, horizon)
                    return "Rain for the next \(minutes(end, after: now)) min, ending ~\(Self.time(end))"
                }
                covered = next.end
                if covered >= horizon { break }
            }
            return nil // The shared copy requires an observed ending; gaps never imply dry weather.
        }
        for next in list.dropFirst() {
            guard abs(next.start.timeIntervalSince(covered)) <= 1 else { return nil }
            if next.wet { return "Rain starting ~\(Self.time(next.start)) · \(next.intensity ?? "light")" }
            covered = next.end
        }
        return covered >= now.addingTimeInterval(3600) ? "No rain in the next hour" : nil
    }
    private func minutes(_ date: Date, after now: Date) -> Int { min(120, max(1, Int(ceil(date.timeIntervalSince(now) / 60)))) }
    private static func time(_ date: Date) -> String {
        ClockPreferences.time(date)
    }
    public static func canShow(bedroom: Bool, sleeping: Bool, now: Date, sunrise: Date?, sunset: Date?, calendar: Calendar = .current) -> Bool {
        guard bedroom else { return true }
        guard !sleeping else { return false }
        if let sunrise, let sunset, calendar.isDate(sunrise, inSameDayAs: now), calendar.isDate(sunset, inSameDayAs: now) {
            return now >= sunrise && now < sunset
        }
        return (6..<20).contains(calendar.component(.hour, from: now))
    }
}

public enum AppleRainAdapter {
    /// The hub owns the sentence. Only its ISO clock tokens are localized, exactly as on the web.
    public static func localizedSummary(_ text: String, mode: ClockMode? = nil, zone: TimeZone? = nil) -> String {
        let regex = try! NSRegularExpression(pattern: #"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})"#)
        var result = text
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let original = Range(match.range, in: text), let range = Range(match.range, in: result),
                  let date = ISO.parse(String(text[original])) else { continue }
            result.replaceSubrange(range, with: ClockPreferences.parts(date, mode: mode, zone: zone).text)
        }
        return result
    }
    public static func parse(_ json: JSONValue, now: Date) throws -> RainNowcast {
        let summary: String?
        switch json["summary"] { case .null: summary = nil; case .string(let value): summary = value; default: throw HAError.protocolError("Invalid Apple rain summary") }
        guard json["source"].string == "apple", json["unavailable"].bool != true,
              let asOf = json["as_of"].date, (-60..<900).contains(now.timeIntervalSince(asOf)),
              let raw = json["attribution_url"].string, let url = URL(string: raw), url.scheme == "https", url.host == "weatherkit.apple.com",
              url.path == "/legal-attribution.html", url.user == nil, url.password == nil,
              json.object.keys.contains("summary"),
              !json["minutes"].array.isEmpty, json["minutes"].array.count <= 60 else { throw HAError.protocolError("Apple rain unavailable") }
        var points: [RainNowcast.Point] = []
        for row in json["minutes"].array {
            guard let start = row["t"].date, case .number(let rate) = row["intensity_mm_h"], rate.isFinite, rate >= 0,
                  case .number(let chance) = row["chance"], chance.isFinite, (0...1).contains(chance),
                  points.last.map({ abs($0.end.timeIntervalSince(start)) < 1 }) ?? true else { throw HAError.protocolError("Invalid Apple rain intervals") }
            let amount = rate / 4
            points.append(.init(start: start, end: start.addingTimeInterval(60), wet: amount >= 0.1,
                                intensity: amount < 0.1 ? nil : amount < 1 ? "light" : amount <= 4 ? "moderate" : "heavy", amountMm: amount, probability: chance * 100))
        }
        let result = RainNowcast(fetchedAt: asOf, source: "Apple Weather", resolutionMinutes: 1, points: points,
                                 expiresAt: min(now.addingTimeInterval(300), asOf.addingTimeInterval(900)), attributionURL: url, authoritativeDry: summary == nil, authoritativeSummary: summary)
        guard result.usable(now: now) else { throw HAError.protocolError("Apple rain intervals expired") }
        return result
    }
}

public struct RainDeliveryTracker: Sendable {
    private var lastAsOf: Date?
    private var expires: Date?
    public init() {}
    public mutating func accept(_ json: JSONValue, now: Date) throws -> RainNowcast {
        let parsed = try AppleRainAdapter.parse(json, now: now)
        if let lastAsOf, parsed.fetchedAt < lastAsOf { throw HAError.protocolError("Older rain delivery") }
        let end = lastAsOf == parsed.fetchedAt ? min(expires ?? .distantPast, parsed.expiresAt!) : parsed.expiresAt!
        guard end > now else { throw HAError.protocolError("Replayed rain delivery expired") }
        lastAsOf = parsed.fetchedAt; expires = end
        return RainNowcast(fetchedAt: parsed.fetchedAt, source: parsed.source, resolutionMinutes: 1, points: parsed.points,
                           expiresAt: end, attributionURL: parsed.attributionURL, authoritativeDry: parsed.authoritativeDry, authoritativeSummary: parsed.authoritativeSummary)
    }
}

public actor HouseRainNowcast: RainNowcastProviding {
    private let fetch: @Sendable () async throws -> JSONValue
    private let fallback: any RainNowcastProviding
    private var tracker = RainDeliveryTracker()
    private var fallbackCache: RainNowcast?
    private var fallbackHome: GeoPoint?
    public init() { fetch = { try await Hub.json("weather/nowcast") }; fallback = OpenMeteoRainNowcast() }
    public init(fetch: @escaping @Sendable () async throws -> JSONValue, fallback: any RainNowcastProviding) { self.fetch = fetch; self.fallback = fallback }
    public func forecast(home: GeoPoint, now: Date) async throws -> RainNowcast {
        if DemoHouse.enabled { return try DemoWeather.rain(await fetch(), now: DemoHouse.now) }
        do { let json = try await fetch(); return try tracker.accept(json, now: now) }
        catch {
            if let cached = fallbackCache, fallbackHome == home, cached.usable(now: now), now.timeIntervalSince(cached.fetchedAt) < 900 { return cached }
            let result = try await fallback.forecast(home: home, now: now)
            fallbackCache = result; fallbackHome = home
            return result
        }
    }
    public func delivery(_ json: JSONValue, now: Date) throws -> RainNowcast {
        if DemoHouse.enabled, json["source"].string == "demo" { return try DemoWeather.rain(json, now: DemoHouse.now) }
        return try tracker.accept(json, now: now)
    }
}

public actor OpenMeteoRainNowcast: RainNowcastProviding {
    public typealias Fetcher = @Sendable (URL) async throws -> JSONValue
    private var probabilitySupported = true
    private let fetch: Fetcher
    public init() { fetch = Self.download }
    public init(fetch: @escaping Fetcher) { self.fetch = fetch }
    public func forecast(home: GeoPoint, now: Date = .now) async throws -> RainNowcast {
        do { return try await load(home: home, now: now, probability: probabilitySupported) }
        catch HAError.http(400) where probabilitySupported {
            probabilitySupported = false
            return try await load(home: home, now: now, probability: false)
        }
    }
    private func load(home: GeoPoint, now: Date, probability: Bool) async throws -> RainNowcast {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", home.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", home.longitude)),
            URLQueryItem(name: "minutely_15", value: probability ? "precipitation,precipitation_probability" : "precipitation"),
            URLQueryItem(name: "precipitation_unit", value: "mm"),
            URLQueryItem(name: "forecast_minutely_15", value: "12"), URLQueryItem(name: "past_minutely_15", value: "4"),
            URLQueryItem(name: "timeformat", value: "unixtime"), URLQueryItem(name: "timezone", value: "auto")
        ]
        return try RainNowcast.parse(await fetch(components.url!), now: now)
    }
    private static func download(_ url: URL) async throws -> JSONValue {
        if DemoHouse.enabled { throw HAError.protocolError("Demo uses bundled weather") }
        let configuration = URLSessionConfiguration.ephemeral; configuration.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw HAError.http(status) }
        return try JSONValue.parse(data)
    }
}
