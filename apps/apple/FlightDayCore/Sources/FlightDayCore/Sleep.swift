import Foundation

/// One night's sleep, already summarised — never raw samples.
public struct SleepNight: Codable, Hashable, Sendable {
    public var bed: Date
    public var wake: Date
    /// Minutes actually asleep (all stages).
    public var asleepMinutes: Int
    public var inBedMinutes: Int
    /// Stage minutes when a watch recorded them; all nil otherwise.
    public var awakeMinutes: Int?
    public var remMinutes: Int?
    public var coreMinutes: Int?
    public var deepMinutes: Int?

    public init(bed: Date, wake: Date, asleepMinutes: Int, inBedMinutes: Int, awakeMinutes: Int? = nil, remMinutes: Int? = nil, coreMinutes: Int? = nil, deepMinutes: Int? = nil) {
        self.bed = bed; self.wake = wake; self.asleepMinutes = asleepMinutes; self.inBedMinutes = inBedMinutes
        self.awakeMinutes = awakeMinutes; self.remMinutes = remMinutes; self.coreMinutes = coreMinutes; self.deepMinutes = deepMinutes
    }
    public var hasStages: Bool { remMinutes != nil || coreMinutes != nil || deepMinutes != nil }
    public static func text(_ minutes: Int) -> String { "\(minutes / 60) h \(String(format: "%02d", minutes % 60)) m" }
    public var durationText: String { Self.text(asleepMinutes) }
}

/// What one person shares with the house: last night and a seven-day average. This is the whole payload sent to wallhub.
public struct SleepSummary: Codable, Hashable, Sendable, Identifiable {
    /// Stable per-person id (random, made on that person's phone).
    public var id: String
    public var name: String
    /// "apple-watch", "iphone" or "home-assistant".
    public var source: String
    public var updatedAt: Date
    public var lastNight: SleepNight?
    public var averageAsleepMinutes: Int?
    public var nights: Int

    public init(id: String, name: String, source: String, updatedAt: Date = .now, lastNight: SleepNight?, averageAsleepMinutes: Int?, nights: Int) {
        self.id = id; self.name = name; self.source = source; self.updatedAt = updatedAt
        self.lastNight = lastNight; self.averageAsleepMinutes = averageAsleepMinutes; self.nights = nights
    }

    public var sourceLabel: String {
        switch source {
        case "apple-watch": "Apple Watch"
        case "iphone": "iPhone"
        default: "Goodnight / wake times"
        }
    }

    /// Builds a summary from nights keyed by the morning they ended (newest first).
    public static func make(id: String, name: String, source: String, nights: [SleepNight], now: Date = .now) -> SleepSummary {
        let cal = Calendar.current
        let recent = nights.filter { now.timeIntervalSince($0.wake) < 8 * 86400 }.sorted { $0.wake > $1.wake }
        let last = recent.first { cal.isDateInToday($0.wake) || cal.isDateInYesterday($0.wake) }
        let avg = recent.isEmpty ? nil : recent.map(\.asleepMinutes).reduce(0, +) / recent.count
        return SleepSummary(id: id, name: name, source: source, updatedAt: now, lastNight: last, averageAsleepMinutes: avg, nights: recent.count)
    }
}

/// Per-device sleep-log choices. Nothing is read or shared until the person switches it on, on their own phone.
public struct SleepPrefs: Codable, Sendable, Equatable {
    public var personID: String
    public var name: String
    /// Read Sleep from Apple Health on this phone.
    public var useHealth: Bool
    /// Send the summary (never samples) to wallhub so the house screens can show it.
    public var share: Bool

    public init(personID: String = UUID().uuidString.lowercased(), name: String = "", useHealth: Bool = false, share: Bool = false) {
        self.personID = personID; self.name = name; self.useHealth = useHealth; self.share = share
    }
    public static func load() -> SleepPrefs {
        if let p = SharedContainer.load(SleepPrefs.self, key: "sleep.prefs") { return p }
        let fresh = SleepPrefs()
        SharedContainer.save(fresh, key: "sleep.prefs")
        return fresh
    }
    public func save() { SharedContainer.save(self, key: "sleep.prefs") }
}

public extension HAClient {
    /// Nights reconstructed from `input_boolean.sleep_mode` (on at Goodnight, off at wake) — the fallback when Health has nothing.
    func sleepModeNights(days: Int = 8) async throws -> [SleepNight] {
        let start = Date.now.addingTimeInterval(-Double(days) * 86400)
        let fmt = Date.ISO8601FormatStyle()
        let q = "history/period/\(fmt.format(start))?filter_entity_id=input_boolean.sleep_mode&end_time=\(fmt.format(.now))&minimal_response".replacingOccurrences(of: "+", with: "%2B")
        let rows = try JSONValue.parse(try await send(q))[0].array
        var nights: [SleepNight] = []
        var onAt: Date?
        for r in rows {
            guard let at = r["last_changed"].date else { continue }
            if r["state"].string == "on" { onAt = onAt ?? at }
            else if r["state"].string == "off", let bed = onAt {
                let minutes = Int(at.timeIntervalSince(bed) / 60)
                // Ignore test flips and naps: a night is between two and sixteen hours.
                if minutes >= 120, minutes <= 16 * 60 { nights.append(SleepNight(bed: bed, wake: at, asleepMinutes: minutes, inBedMinutes: minutes)) }
                onAt = nil
            }
        }
        return nights
    }
}

public extension Hub {
    /// Everyone who chose to share, as stored by wallhub (`GET /v1/sleep` → `{"people":[…]}`). It is health data, so every
    /// route needs the preferences bearer token — without one this returns nothing.
    static func sleep(token: String) async -> [SleepSummary] {
        if DemoHouse.enabled { return (try? await DemoHouse.transport.hub("sleep")).map(parseSleep) ?? [] }
        guard !token.isEmpty, let u = url("sleep") else { return [] }
        var r = URLRequest(url: u)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard !DemoHouse.enabled else { return [] }
        guard let (data, resp) = try? await session.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200, let j = try? JSONValue.parse(data) else { return [] }
        return parseSleep(j)
    }

    static func parseSleep(_ j: JSONValue) -> [SleepSummary] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return j["people"].array.compactMap { try? dec.decode(SleepSummary.self, from: $0.data) }
    }

    /// Shares (or with nil, withdraws) one person's summary: `PUT` / `DELETE /v1/sleep/<person id>` with the preferences token.
    static func shareSleep(_ summary: SleepSummary?, personID: String, token: String) async -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] == "1" { return false }
        #endif
        guard let u = url("sleep/\(personID)") else { return false }
        var r = URLRequest(url: u)
        r.httpMethod = summary == nil ? "DELETE" : "PUT"
        if !token.isEmpty { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let summary {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            r.httpBody = try? enc.encode(summary)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        guard !DemoHouse.enabled else { return true }
        guard let (_, resp) = try? await session.data(for: r), let code = (resp as? HTTPURLResponse)?.statusCode else { return false }
        return (200..<300).contains(code)
    }
}
