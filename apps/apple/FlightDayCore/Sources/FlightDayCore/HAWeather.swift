import Foundation

public struct HAWeatherForecast: Codable, Sendable, Equatable {
    public var origin: String
    public var observedAt: Date
    public var rows: JSONValue
    public var unit: String?
    public var available: Bool?
    public init(origin: String, observedAt: Date, rows: JSONValue, unit: String? = nil) {
        self.origin = origin; self.observedAt = observedAt; self.rows = rows
        self.unit = unit
        self.available = true
    }
    public func observing(_ rows: JSONValue, at date: Date, unit: String? = nil) -> Self {
        Self(origin: origin, observedAt: self.rows == rows && (unit ?? self.unit) == self.unit ? observedAt : date, rows: rows, unit: unit ?? self.unit)
    }
    public func isFresh(now: Date) -> Bool { available != false && AccuWeather.fresh(observedAt, now: now, limit: 6 * 3600) }
}

public enum HouseWeather {
    public static var entities: [String] { RolesStore.current.roles.weather.filter { $0 != "open_meteo" } }
    public static let appleAttributionURL = URL(string: "https://weatherkit.apple.com/legal-attribution.html")!
    public static func cacheKey(entity: String, kind: String) -> String { entity + "|" + kind }
    public static func subscription(_ id: Int) -> (entity: String, kind: String)? {
        guard id >= 1000, id < 1000 + entities.count * 2 else { return nil }
        return (entities[(id - 1000) / 2], id % 2 == 0 ? "daily" : "hourly")
    }
    public static func subscriptions(for entity: HAEntity) -> [(id: Int, kind: String)] {
        guard !entity.isUnavailable, let index = entities.firstIndex(of: entity.entityID) else { return [] }
        return [(1, "daily"), (2, "hourly")].enumerated().compactMap { offset, value in
            ((entity["supported_features"].int ?? 0) & value.0) != 0 ? (1000 + index * 2 + offset, value.1) : nil
        }
    }
    public static func select(entities: [String: HAEntity], supplement: Weather?, forecasts: [String: HAWeatherForecast] = [:], now: Date = .now, calendar: Calendar = .current) -> Weather? {
        var result = supplement
        // Layer lower-priority sources first. Each section retains its own provenance and fallback.
        for id in Self.entities.reversed() {
            if let selected = AccuWeather.weather(entities: entities, supplement: result, forecasts: forecasts, now: now, calendar: calendar, entityID: id) { result = selected }
        }
        return result
    }
}

extension AccuWeather {
    private static let conditions: Set<String> = ["clear-night", "cloudy", "fog", "hail", "lightning", "lightning-rainy", "partlycloudy", "pouring", "rainy", "snowy", "snowy-rainy", "sunny", "windy", "windy-variant", "exceptional"]
    public static func fresh(_ date: Date?, now: Date, limit: TimeInterval = 90 * 60) -> Bool {
        guard let date else { return false }
        return (-300..<limit).contains(now.timeIntervalSince(date))
    }
    public static func weather(entities: [String: HAEntity], supplement: Weather?, forecasts: [String: HAWeatherForecast] = [:], now: Date = .now, calendar: Calendar = .current, entityID: String = RolesStore.current.roles.weather.first ?? "") -> Weather? {
        guard HouseWeather.entities.contains(entityID), let entity = entities[entityID], !entity.isUnavailable, conditions.contains(entity.state),
              fresh(entity.lastUpdated, now: now), let temperature = entity["temperature"].double, temperature.isFinite,
              let native = unit(entity["temperature_unit"].string) else { return nil }
        let target = unit(supplement?.unit) ?? native
        let name = RolesStore.weatherName(entityID) ?? entity["friendly_name"].string ?? "Home Assistant weather"
        func cache(_ kind: String) -> HAWeatherForecast? {
            forecasts[HouseWeather.cacheKey(entity: entityID, kind: kind)] ?? (entityID == HouseWeather.entities.first ? forecasts[kind] : nil)
        }
        let features = entity["supported_features"].int ?? 0
        let day = entities["sun.sun"]?.state != "below_horizon" && entity.state != "clear-night"
        let condition = entity.state.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "partlycloudy", with: "partly cloudy").capitalized
        var hours: [Weather.Hour] = []
        if features & 2 != 0, let cached = cache("hourly"), cached.isFresh(now: now), cached.unit == nil || unit(cached.unit) != nil {
            hours = cached.rows.array.compactMap { row in
                guard let at = row["datetime"].date, at >= now, at <= now.addingTimeInterval(24 * 3600),
                      let value = row["temperature"].double, value.isFinite else { return nil }
                let probability = row["precipitation_probability"].double.flatMap { $0.isFinite && (0...100).contains($0) ? Int($0.rounded()) : nil }
                return Weather.Hour(time: at, temperature: convert(value, from: unit(cached.unit) ?? native, to: target), rainChance: probability ?? 0,
                                    symbol: symbol(row["condition"].string ?? entity.state, day: (6..<18).contains(calendar.component(.hour, from: at))), rainChanceKnown: probability != nil)
            }.sorted { $0.time < $1.time }
            hours = Array(hours.prefix(12))
        }
        let hourlyHA = !hours.isEmpty
        if !hourlyHA { hours = (supplement?.hours ?? []).filter { $0.time >= now && $0.temperature.isFinite } }
        var high = supplement?.high, low = supplement?.low
        var dailyHA = false
        if features & 1 != 0, let cached = cache("daily"), cached.isFresh(now: now), cached.unit == nil || unit(cached.unit) != nil,
           let row = cached.rows.array.first(where: { $0["datetime"].date.map { calendar.isDate($0, inSameDayAs: now) } == true }),
           let h = row["temperature"].double, let l = row["templow"].double, h.isFinite, l.isFinite, h >= l {
            high = convert(h, from: unit(cached.unit) ?? native, to: target); low = convert(l, from: unit(cached.unit) ?? native, to: target); dailyHA = true
        }
        var result = Weather(temperature: convert(temperature, from: native, to: target), unit: target, condition: condition,
                             symbol: symbol(entity.state, day: day), high: high, low: low, isDay: day,
                             sunrise: supplement?.sunrise, sunset: supplement?.sunset, source: name, hours: hours)
        if let cached = cache("daily"), cached.isFresh(now: now), let row = cached.rows.array.first(where: { BriefingWeather.rowDate($0["datetime"]).map { calendar.isDate($0, inSameDayAs: now) } == true }) {
            result.briefingWeather = BriefingWeather.facts(row, source: name, unit: cached.unit ?? native, at: cached.observedAt, hours: cache("hourly").flatMap { $0.isFresh(now: now) ? $0.rows.array : nil } ?? [], now: now)
        } else { result.briefingWeather = supplement?.briefingWeather }
        result.currentSource = name
        result.hourlySource = hourlyHA ? name : supplement?.hourlySource ?? supplement?.currentSource ?? supplement?.source
        result.dailySource = dailyHA ? name : supplement?.dailySource ?? supplement?.currentSource ?? supplement?.source
        if entityID == HouseWeather.entities.first, let sensor = entities[role: RolesStore.current.roles.weather_feels_like], !sensor.isUnavailable,
           fresh(sensor.lastUpdated, now: now), let value = Double(sensor.state), value.isFinite {
            result.feelsLike = convert(value, from: unit(sensor["unit_of_measurement"].string) ?? native, to: target)
        } else if let value = entity["apparent_temperature"].double, value.isFinite {
            result.feelsLike = convert(value, from: native, to: target)
        }
        if result.feelsLike != nil {
            result.feelsLikeLabel = name == "AccuWeather" ? "RealFeel" : "Feels like"
            result.feelsLikeSource = name
        } else if let value = supplement?.feelsLike, value.isFinite {
            result.feelsLike = value
            result.feelsLikeLabel = supplement?.feelsLikeLabel ?? "Feels like"
            result.feelsLikeSource = supplement?.feelsLikeSource ?? supplement?.currentSource ?? supplement?.source
        }
        var credit = name
        if !hours.isEmpty, let source = result.hourlySource, source != name { credit += " · hourly: " + source }
        if high != nil || low != nil, let source = result.dailySource, source != name { credit += " · high/low: " + source }
        if result.feelsLike != nil, let source = result.feelsLikeSource, source != name { credit += " · feels like: " + source }
        result.source = credit
        // Recompute the sentence from the chosen current/forecast sections, never a cached fallback condition.
        return result
    }
    private static func unit(_ value: String?) -> String? {
        switch value?.uppercased().replacingOccurrences(of: "°", with: "") { case "F", "FAHRENHEIT": "°F"; case "C", "CELSIUS": "°C"; default: nil }
    }
    private static func convert(_ value: Double, from: String, to: String) -> Double {
        from == to ? value : to == "°F" ? value * 9 / 5 + 32 : (value - 32) * 5 / 9
    }
    private static func symbol(_ condition: String, day: Bool) -> String {
        switch condition {
        case "sunny": day ? "sun.max.fill" : "moon.stars.fill"
        case "clear-night": "moon.stars.fill"
        case "partlycloudy": day ? "cloud.sun.fill" : "cloud.moon.fill"
        case "rainy", "pouring": "cloud.rain.fill"
        case "lightning", "lightning-rainy": "cloud.bolt.rain.fill"
        case "snowy", "snowy-rainy": "cloud.snow.fill"
        case "fog": "cloud.fog.fill"
        case "windy", "windy-variant": "wind"
        default: "cloud.fill"
        }
    }
}
