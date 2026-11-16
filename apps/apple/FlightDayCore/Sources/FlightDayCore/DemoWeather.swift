import Foundation

/// Sample provenance stays explicit. It never borrows Apple's mark or fetches Open-Meteo.
public enum DemoWeather {
    public static func current() throws -> Weather {
        let fixture = try DemoHouse.fixture(), value = fixture["weather"], current = value["current"]
        let condition = current["condition"].string ?? "unknown"
        let symbol = condition.contains("lightning") ? "cloud.bolt.rain" : condition.contains("rain") ? "cloud.rain" : condition.contains("night") ? "moon.stars" : condition.contains("cloud") ? "cloud.sun" : "sun.max"
        let sun = fixture["states"].array.first { $0["entity_id"].string == "sun.sun" } ?? .null
        var weather = Weather(temperature: current["temperature"].double ?? 0, unit: "°F", condition: condition.replacingOccurrences(of: "-", with: " ").capitalized, symbol: symbol,
            high: value["daily"][0]["temperature"].double, low: value["daily"][0]["templow"].double, isDay: !condition.contains("night"),
            sunrise: sun["attributes"]["next_rising"].date, sunset: sun["attributes"]["next_setting"].date, source: "Sample data")
        weather.hours = value["hourly"].array.compactMap { row in
            guard let at = row["datetime"].date, let temperature = row["temperature"].double else { return nil }
            return Weather.Hour(time: at, temperature: temperature, rainChance: row["precipitation_probability"].int ?? 0, symbol: row["condition"].string?.contains("rain") == true ? "cloud.rain" : "sun.max")
        }
        weather.feelsLike = current["apparent_temperature"].double
        let extra = value["briefing_weather"], daily = value["daily"][0]
        weather.briefingWeather = BriefingWeather.facts(daily, source: "Sample data", unit: "°F", at: DemoHouse.now, hours: value["hourly"].array, now: DemoHouse.now)
        weather.briefingWeather?.uv = extra["uv_index"].double
        if extra["wind_speed_unit"].string == "km/h" { weather.briefingWeather?.windKmh = extra["wind_speed"].double }
        if let y = extra["yesterday"]["temperature"].double, let date = BriefingWeather.rowDate(extra["yesterday"]["datetime"]) {
            weather.briefingWeather?.yesterday = .init(date: BriefingWeather.day(date), highC: (y - 32) * 5 / 9)
        }
        return weather
    }
    public static func rain(_ value: JSONValue, now: Date) throws -> RainNowcast {
        guard value["source"].string == "demo" else { throw HAError.protocolError("Sample rain unavailable") }
        let rows = value["minutes"].array
        let points = rows.enumerated().compactMap { i, row -> RainNowcast.Point? in
            guard let at = row["t"].date, let rate = row["intensity_mm_h"].double else { return nil }
            let end = i + 1 < rows.count ? rows[i + 1]["t"].date ?? at.addingTimeInterval(300) : at.addingTimeInterval(300)
            return .init(start: at, end: end, wet: rate > 0, intensity: rate < 1 ? "light" : rate < 4 ? "moderate" : "heavy", probability: row["chance"].double.map { $0 * 100 })
        }
        let at = value["summary"]["at"].date
        let summary = at.map { "Rain from " + ClockPreferences.time($0) + " · " + (value["summary"]["intensity"].string ?? "light") }
        return RainNowcast(fetchedAt: value["as_of"].date ?? now, source: "Sample data", resolutionMinutes: 5, points: points, expiresAt: nil, attributionURL: nil, authoritativeDry: value["summary"].isNull, authoritativeSummary: summary)
    }
}
