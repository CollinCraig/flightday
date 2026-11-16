import Foundation
import FlightDayCore

/// Uses the same selected current source and freshness limit as the weather tiles. Reads existing cache only.
struct WallpaperWeatherInput {
    let fresh: Bool
    let observedAt: Date?
    let cloudCover: Double?
    let source: String
    @MainActor init(model: AppModel, now: Date) {
        if DemoHouse.enabled {
            fresh = true; observedAt = now; cloudCover = nil; source = "Sample data"
            return
        }
        let current = model.weather
        source = current?.currentSource ?? current?.source ?? "Weather unavailable"
        var observation: Date?
        var cover: Double?
        for id in HouseWeather.entities.reversed() {
            guard let entity = model.home.entities[id],
                  let selected = AccuWeather.weather(entities: model.home.entities, supplement: nil,
                    forecasts: model.home.forecasts, now: now, entityID: id),
                  source == (selected.currentSource ?? selected.source) || source.hasPrefix(selected.currentSource ?? selected.source) else { continue }
            observation = entity.lastUpdated
            cover = entity["cloud_coverage"].double.flatMap { (0...100).contains($0) ? $0 : nil }
            break
        }
        if source == "Open-Meteo", let entry = NetCache.shared.cached("open-meteo"),
           let json = try? JSONValue.parse(entry.data) {
            let provider = json["current"]["time"].double.map(Date.init(timeIntervalSince1970:))
            observation = provider.map { min($0, entry.fetchedAt) } ?? entry.fetchedAt
        }
        observedAt = observation
        fresh = current != nil && AccuWeather.fresh(observation, now: now)
        cloudCover = fresh ? cover : nil
    }
}

/// Schedule-only styling. It never starts Goodnight, sets sleep mode or sends a house action.
@MainActor func wallpaperScheduleNight(model: AppModel, now: Date) -> Bool {
    let calendar = ClockPreferences.shared.calendar
    let next = WakeSchedule.next(entities: model.home.entities, fallback: model.home.alarm, now: now, calendar: calendar)
    guard let wake = next.date, now < wake else { return false }
    let weekday = HAClient.weekdays[calendar.component(.weekday, from: wake)-1]
    guard let bedtime = model.home.scheduleDays.first(where: { $0.id == weekday && $0.enabled && $0.ready })?.bedtime,
          let bed = SleepSchedule.bedAt(wake: wake, bedtime: bedtime, calendar: calendar) else { return false }
    return now >= bed && now < wake
}
