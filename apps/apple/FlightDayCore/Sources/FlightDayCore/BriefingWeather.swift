import Foundation

/// Field evidence is preserved for any later optional phrasing layer. No AI layer here.
public enum BriefingWeather {
    public struct Previous: Codable, Hashable, Sendable { public var date: String; public var highC: Double }
    public struct Hour: Codable, Hashable, Sendable { public var time: Date; public var chance: Double? }
    public struct Facts: Codable, Hashable, Sendable {
        public var source: String
        public var at: Date
        public var date: String
        public var condition: String? = nil
        public var highC: Double? = nil
        public var lowC: Double? = nil
        public var rainChance: Double? = nil
        public var windKmh: Double? = nil
        public var uv: Double? = nil
        public var hours: [Hour] = []
        public var yesterday: Previous? = nil
    }
    public struct Clause: Equatable, Sendable { public let text: String; public let fields: [String]; public let source: String }
    public static func day(_ date: Date) -> String {
        let f = DateFormatter(); f.calendar = ClockPreferences.shared.calendar; f.timeZone = f.calendar.timeZone; f.dateFormat = "yyyy-MM-dd"; return f.string(from: date)
    }
    public static func rowDate(_ value: JSONValue) -> Date? {
        if let date = value.date { return date }
        guard let text = value.string, text.count == 10 else { return nil }
        let format = DateFormatter(); format.calendar = ClockPreferences.shared.calendar; format.timeZone = format.calendar.timeZone; format.dateFormat = "yyyy-MM-dd"; format.isLenient = false
        return format.date(from: text)
    }
    public static func facts(_ row: JSONValue, source: String, unit: String, at: Date, hours: [JSONValue], now: Date) -> Facts? {
        guard AccuWeather.fresh(at, now: now, limit: 21600), let date = rowDate(row["datetime"]), day(date) == day(now), ["°F", "°C"].contains(unit) else { return nil }
        func c(_ v: Double?) -> Double? { v.flatMap { $0.isFinite ? (unit == "°F" ? ($0 - 32) * 5 / 9 : $0) : nil } }
        let names = ["sunny":"Sunny", "clear-night":"Clear", "partlycloudy":"Partly cloudy", "cloudy":"Cloudy", "rainy":"Rain", "pouring":"Heavy rain", "snowy":"Snow", "snowy-rainy":"Sleet", "fog":"Fog", "windy":"Windy", "windy-variant":"Windy", "hail":"Hail", "lightning":"Thunderstorm", "lightning-rainy":"Thunderstorm", "exceptional":"Exceptional conditions"]
        var f = Facts(source: source, at: at, date: day(date), condition: row["condition"].string.flatMap { names[$0] }, highC: c(row["temperature"].double), lowC: c(row["templow"].double), rainChance: row["precipitation_probability"].double, uv: row["uv_index"].double)
        if let wind = row["wind_speed"].double, wind.isFinite {
            if row["wind_speed_unit"].string == "km/h" { f.windKmh = wind }
            if row["wind_speed_unit"].string == "mph" { f.windKmh = wind * 1.609344 }
        }
        f.hours = hours.compactMap { h in h["datetime"].date.map { Hour(time: $0, chance: h["precipitation_probability"].double) } }
        return f
    }
    public static func phrases(_ f: Facts, unit: String, now: Date) -> [Clause] {
        guard ["°F", "°C"].contains(unit), AccuWeather.fresh(f.at, now: now, limit: 21600), f.date == day(now) else { return [] }
        func valid(_ v: Double?) -> Bool { v?.isFinite == true }
        func display(_ v: Double) -> Double { unit == "°C" ? v : v * 9 / 5 + 32 }
        var parts: [String] = [], fields: [String] = []
        if let c = f.condition { parts.append(c); fields.append("condition") }
        if let h = f.highC, h.isFinite { parts.append("high \(Int(display(h).rounded()))°"); fields.append("highC") }
        if let l = f.lowC, l.isFinite { parts.append("low \(Int(display(l).rounded()))°"); fields.append("lowC") }
        let previousDay = day(ClockPreferences.shared.calendar.date(byAdding: .day, value: -1, to: now)!)
        var comparison: String?
        if let h = f.highC, let y = f.yesterday, h.isFinite, y.highC.isFinite, y.date == previousDay {
            let delta = (h - y.highC) * (unit == "°C" ? 1 : 1.8)
            if abs(delta) >= 5 - 1e-9 { comparison = "\(Int(abs(delta).rounded()))° \(delta < 0 ? "colder" : "warmer") than yesterday" }
        }
        var advice: String?, evidence: [String] = []
        if let chance = f.rainChance, chance.isFinite, (50...100).contains(chance) {
            let wet = f.hours.filter { $0.time >= now && day($0.time) == f.date && valid($0.chance) && (50...100).contains($0.chance!) }.sorted { $0.time < $1.time }.first
            advice = wet.map { "Rain likely after \(ClockPreferences.time($0.time)); take an umbrella." } ?? "Rain likely today; take an umbrella."
            evidence = wet == nil ? ["rainChance"] : ["rainChance", "hours"]
        } else if let wind = f.windKmh, wind.isFinite, wind >= 30 { advice = "Windy today."; evidence = ["windKmh"] }
        else if let uv = f.uv, uv.isFinite, (6...30).contains(uv) { advice = "UV is high; use sun protection."; evidence = ["uv"] }
        else if let high = f.highC, high.isFinite, high <= 7 { advice = "Take a coat."; evidence = ["highC"] }
        else if let high = f.highC, high.isFinite, high <= 16 { advice = "Grab a jacket."; evidence = ["highC"] }
        else if let comparison { advice = comparison + "."; evidence = ["highC", "yesterday"] }
        else if let chance = f.rainChance, chance.isFinite, (0..<20).contains(chance) { advice = "No rain coat needed."; evidence = ["rainChance"] }
        let comparisonSuffix = comparison != nil && advice != nil && !evidence.contains("yesterday") && !parts.isEmpty ? "; " + comparison! : ""
        if !comparisonSuffix.isEmpty { fields.append("yesterday") }
        var result: [Clause] = []
        if !parts.isEmpty { result.append(.init(text: parts.joined(separator: ", ") + comparisonSuffix + ".", fields: fields, source: f.source)) }
        if let advice { result.append(.init(text: advice, fields: evidence, source: f.source)) }
        return Array(result.prefix(2))
    }
    public static func remember(_ f: Facts, key: String, now: Date, defaults: UserDefaults = .standard) -> Facts {
        guard AccuWeather.fresh(f.at, now: now, limit: 21600), f.date == day(now), let high = f.highC, high.isFinite else { return f }
        var value = f
        let yesterday = day(ClockPreferences.shared.calendar.date(byAdding: .day, value: -1, to: now)!)
        if let data = defaults.data(forKey: key), let old = try? JSONDecoder().decode(Facts.self, from: data) {
            if old.date == yesterday, let h = old.highC, h.isFinite { value.yesterday = .init(date: old.date, highC: h) }
            else if old.date == f.date { value.yesterday = old.yesterday }
        }
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
        return value
    }
}
