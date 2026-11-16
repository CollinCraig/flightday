import Foundation
import Observation

/// Read-only adapter for the morning verdict. Calendar success times and provider cache times never renew on failure.
@MainActor @Observable
public final class GoNoGoFeed {
    private var origin: HAConnection?
    private var calendarIDs: [String] = []
    private var rows: [String: [GoNoGo.Event]] = [:]
    private var calendarAsOf: Date?
    private var attemptedAt: Date?
    private var loading = false
    public init() {}

    private static var configuredCalendars: [String] {
        Array(Set(RolesStore.current.roles.agenda_calendars + RolesStore.current.roles.wake_rule_calendars)).sorted()
    }
    public func refreshCalendars(home: HomeStore, now: Date) async {
        guard home.status.isConnected, let client = home.client else { return }
        let requestedOrigin = client.connection, ids = Self.configuredCalendars
        if origin != requestedOrigin || calendarIDs != ids {
            origin = requestedOrigin; calendarIDs = ids; rows = [:]; calendarAsOf = nil; attemptedAt = nil
        }
        guard !loading, !ids.isEmpty, attemptedAt.map({ now.timeIntervalSince($0) >= 300 }) ?? true else { return }
        attemptedAt = now; loading = true
        defer { loading = false }
        let calendar = ClockPreferences.shared.calendar, start = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return }
        var result: [String: [GoNoGo.Event]] = [:]
        do {
            for id in ids {
                result[id] = try await client.events(calendar: id, from: start, to: end).map {
                    GoNoGo.Event(summary: $0.title, start: $0.start, end: $0.end, allDay: $0.allDay, calendar: id)
                }
            }
        } catch { return } // Keep the earlier timestamp; an unanswered calendar is never an empty checked calendar.
        guard home.client?.connection == requestedOrigin, home.status.isConnected, ids == Self.configuredCalendars else { return }
        rows = result; calendarAsOf = now
    }

    public func input(model: AppModel, now: Date) -> GoNoGo.Input? {
        let config = RolesStore.current, home = model.home, calendar = ClockPreferences.shared.calendar
        let launch = home.flightDayModel["launch"]
        let alarmID = launch["alarm_id"].string ?? home.alarmContext?.alarmID
        let recordedWake = alarmID.flatMap { GoNoGo.originalWake(alarmID: $0, calendar: calendar) }
        let todayWake: Date? = {
            let day = HAClient.weekdays[calendar.component(.weekday, from: now) - 1]
            if let state = home.entities["input_datetime.launch_time_" + day]?.state {
                let parts = state.split(separator: ":").compactMap { Int($0) }
                if parts.count >= 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) {
                    return calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: now)
                }
            }
            let alarm = home.localAlarm
            return alarm.enabled ? calendar.date(bySettingHour: alarm.hour, minute: alarm.minute, second: 0, of: now) : nil
        }()
        let wake = recordedWake.flatMap { calendar.isDate($0, inSameDayAs: now) || abs($0.timeIntervalSince(now)) <= 600 ? $0 : nil } ?? todayWake
        guard let wake else { return nil }
        var value = GoNoGo.Input(now: now, wake: wake, calendar: calendar, timeFormat: Self.clockFormat,
                                disconnectedSeconds: home.status.isConnected ? 0 : now.timeIntervalSince(home.connectionLostAt ?? .distantPast))
        value.excludedCalendars = model.personalContext.excludedSources
        value.calendarHasSource = !Self.configuredCalendars.isEmpty
        value.calendarRequired = !config.roles.wake_rule_calendars.isEmpty
        if origin == home.client?.connection, calendarIDs == Self.configuredCalendars {
            value.calendarAsOf = calendarAsOf
            value.wakeRuleEvents = config.roles.wake_rule_calendars.flatMap { rows[$0] ?? [] }
            value.agendaEvents = config.roles.agenda_calendars.flatMap { rows[$0] ?? [] }
        }
        let integrations = home.integrationModel
        let house = integrations.integrations.first { $0.id == "house_check" }
        value.houseCheckOn = house?.enabled ?? config.modules.house_check
        value.houseChecksAvailable = !home.flightDayModel["checks"].isNull
        let checkPeople = Dictionary(home.flightDayModel["checks"].array.compactMap { row -> (String, String)? in
            guard let person = row["person"].string, let source = row["source"].string, let key = row["key"].string else { return nil }
            return (source + "/" + key, person)
        }, uniquingKeysWith: { _, new in new })
        value.checks = integrations.checks.filter {
            model.personalContext.allows(person: checkPeople[$0.id], sharedScreen: home.pairedScreen)
        }.map { .init(status: $0.status, morning: $0.morning, title: $0.title) }

        if DemoHouse.enabled, let fixture = try? DemoHouse.resolved() {
            return Self.demoInput(fixture, base: value, agenda: config.roles.agenda_calendars, wakeRules: config.roles.wake_rule_calendars)
        }

        func alertSource(asOf: Date?) {
            if value.alertsHaveSource {
                if let earlier = value.alertsAsOf, let asOf { value.alertsAsOf = min(earlier, asOf) }
                else { value.alertsAsOf = nil }
            } else { value.alertsAsOf = asOf }
            value.alertsHaveSource = true
        }
        var current: [Date] = [], forecasts: [(Date, [GoNoGo.Hour])] = []
        for id in config.roles.weather where id != "open_meteo" {
            guard let entity = home.entities[id], !entity.isUnavailable, entity["temperature"].double?.isFinite == true else { continue }
            if let date = entity.lastUpdated { current.append(date) }
            if (entity["supported_features"].int ?? 0) & 2 != 0,
               let cached = home.forecasts[HouseWeather.cacheKey(entity: id, kind: "hourly")], cached.available != false {
                let unit = entity["precipitation_unit"].string
                let scale: Double? = unit == "in" ? 25.4 : unit == nil || unit == "mm" ? 1 : nil
                let hours = Self.hours(cached.rows, amountScale: scale)
                if !hours.isEmpty { forecasts.append((cached.observedAt, hours)) }
            }
            if case .array = entity["alerts"] {
                alertSource(asOf: entity.lastUpdated)
                value.alerts += Self.alerts(entity["alerts"])
            }
        }
        if config.roles.weather.contains("open_meteo"), let cached = NetCache.shared.cached("open-meteo"), let json = try? JSONValue.parse(cached.data) {
            // NetCache's recorded fetch time survives offline replays. Provider observation time can be older still.
            if json["current"]["temperature_2m"].double != nil {
                let observed = json["current"]["time"].double.map(Date.init(timeIntervalSince1970:)) ?? cached.fetchedAt
                current.append(min(observed, cached.fetchedAt))
            }
            let h = json["hourly"]
            let hours = h["time"].array.enumerated().compactMap { index, time -> GoNoGo.Hour? in
                guard let unix = time.double else { return nil }
                return .init(time: Date(timeIntervalSince1970: unix), probability: h["precipitation_probability"][index].double, precipitationMM: h["precipitation"][index].double)
            }
            if !hours.isEmpty { forecasts.append((cached.fetchedAt, hours)) }
        }
        value.weatherAsOf = current.first { now.timeIntervalSince($0) <= 5400 } ?? current.first
        let forecast = forecasts.first { now.timeIntervalSince($0.0) <= 21600 && $0.1.contains { $0.time.addingTimeInterval(3600) > now } } ?? forecasts.first
        value.forecastAsOf = forecast?.0; value.hourly = forecast?.1 ?? []
        if let cached = NetCache.shared.cached("nws-alerts"), let json = try? JSONValue.parse(cached.data), case .array = json["features"] {
            // Every available alert source has to be current, including a successful empty response.
            alertSource(asOf: cached.fetchedAt)
            value.alerts += Self.alerts(.array(json["features"].array.map { $0["properties"] }))
        } else if home.flightDayModel["home"]["country"].string == "US" || (home.flightDayModel["home"]["country"].isNull && model.homeLocation != nil) {
            alertSource(asOf: nil) // The configured US/legacy source hasn't answered; don't claim alerts were checked.
        }
        return value
    }

    private static var clockFormat: String {
        let mode = ClockPreferences.shared.mode
        if mode == .system {
            return DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .autoupdatingCurrent)?.contains("a") == true ? "12h" : "24h"
        }
        return mode.rawValue
    }
    /// Canonical sample data only. Caller-projected calendar IDs and module gates remain authoritative.
    static func demoInput(_ fixture: DemoFixture, base: GoNoGo.Input, agenda: [String], wakeRules: [String]) -> GoNoGo.Input {
        var value = base
        let weather = fixture.value["weather"], calendars = fixture.value["calendar_rows"]
        value.weatherAsOf = fixture.clock; value.forecastAsOf = fixture.clock
        value.hourly = hours(weather["hourly"], amountScale: 1)
        value.alertsHaveSource = !weather["alerts"].isNull; value.alertsAsOf = fixture.clock
        value.alerts = alerts(weather["alerts"])
        value.calendarHasSource = !Set(agenda + wakeRules).isEmpty
        value.calendarRequired = !wakeRules.isEmpty
        func events(_ ids: [String]) -> [GoNoGo.Event] {
            ids.flatMap { id in calendars[id]["events"].array.compactMap { row -> GoNoGo.Event? in
                guard let start = row["start"].date, let end = row["end"].date, let title = row["summary"].string else { return nil }
                return .init(summary: title, start: start, end: end, allDay: row["all_day"].bool == true, calendar: id)
            } }
        }
        let ids = Set(agenda + wakeRules)
        value.calendarAsOf = ids.allSatisfy { Self.isEventArray(calendars[$0]["events"]) } ? fixture.clock : nil
        value.agendaEvents = events(agenda); value.wakeRuleEvents = events(wakeRules)
        return value
    }

    private static func isEventArray(_ value: JSONValue) -> Bool { if case .array = value { return true }; return false }
    private static func hours(_ rows: JSONValue, amountScale: Double?) -> [GoNoGo.Hour] {
        rows.array.compactMap { row in
            guard let date = row["datetime"].date ?? row["t"].date else { return nil }
            let amount = row["precipitation"].double ?? row["precip_mm"].double
            return .init(time: date, probability: row["precipitation_probability"].double ?? row["precip_prob"].double,
                         precipitationMM: amount.flatMap { amount in amountScale.map { amount * $0 } })
        }
    }
    private static func alerts(_ rows: JSONValue) -> [GoNoGo.Alert] {
        rows.array.compactMap { row in
            guard let event = row["event"].string, let severity = row["severity"].string,
                  let start = row["starts"].date ?? row["onset"].date ?? row["effective"].date,
                  let end = row["ends"].date ?? row["expires"].date else { return nil }
            return .init(event: event, severity: severity, starts: start, ends: end)
        }
    }
}
