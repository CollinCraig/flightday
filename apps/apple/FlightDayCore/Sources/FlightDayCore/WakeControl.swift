import Foundation

public struct EffectiveWake: Sendable, Equatable {
    public enum State: Sendable, Equatable { case armed, off, unavailable }
    public let state: State
    public let date: Date?
    public let overridden: Bool
}

public enum WakeControl {
    private static func overrideDate(_ entities: [String: HAEntity], calendar: Calendar) -> Date? {
        guard let text = entities["input_datetime.launch_override"]?.state else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = calendar.timeZone; f.dateFormat = "yyyy-MM-dd HH:mm:ss"; f.isLenient = false
        return f.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
    public static func next(_ entities: [String: HAEntity], now: Date = .now, calendar: Calendar = ClockPreferences.shared.calendar) -> EffectiveWake {
        guard let master = entities["input_boolean.launch_alarm_enabled"], ["on", "off"].contains(master.state) else { return EffectiveWake(state: .unavailable, date: nil, overridden: false) }
        guard master.isOn else { return EffectiveWake(state: .off, date: nil, overridden: false) }
        let override = overrideDate(entities, calendar: calendar)
        var sawPlan = false
        var enabledWithoutTime = false
        for offset in 0..<8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            let key = HAClient.weekdays[calendar.component(.weekday, from: day) - 1]
            guard let enabled = entities["input_boolean.launch_alarm_\(key)"], ["on", "off"].contains(enabled.state) else { continue }
            sawPlan = true
            guard enabled.isOn else { continue }
            enabledWithoutTime = true
            if let override, override > now, calendar.isDate(override, inSameDayAs: day) {
                return EffectiveWake(state: .armed, date: override, overridden: true)
            }
            guard let text = entities["input_datetime.launch_time_\(key)"]?.state, let time = ScheduleTime(text),
                  let at = calendar.date(bySettingHour: time.hour, minute: time.minute, second: time.second, of: day), at > now else { continue }
            return EffectiveWake(state: .armed, date: at, overridden: false)
        }
        return EffectiveWake(state: sawPlan && !enabledWithoutTime ? .off : .unavailable, date: nil, overridden: false)
    }
    public static func defaultTime(_ entities: [String: HAEntity], lastUsed: ScheduleTime? = nil, now: Date = .now, calendar: Calendar = ClockPreferences.shared.calendar) -> ScheduleTime? {
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) else { return lastUsed }
        let key = HAClient.weekdays[calendar.component(.weekday, from: tomorrow) - 1]
        if let text = entities["input_datetime.launch_time_\(key)"]?.state, let time = ScheduleTime(text) { return time }
        if let lastUsed { return lastUsed }
        guard let at = overrideDate(entities, calendar: calendar), calendar.component(.year, from: at) > 2000 else { return nil }
        return ScheduleTime(clock: at, calendar: calendar)
    }
    public static func tomorrowTime(_ entities: [String: HAEntity], now: Date = .now, calendar: Calendar = ClockPreferences.shared.calendar) -> ScheduleTime? {
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), let at = overrideDate(entities, calendar: calendar), calendar.isDate(at, inSameDayAs: tomorrow) { return ScheduleTime(clock: at, calendar: calendar) }
        return defaultTime(entities, now: now, calendar: calendar)
    }
    public static func delayed(minutes: Int, wake: Date?, running: Bool, now: Date = .now) throws -> Date {
        // Arithmetic only: HA-W1 validates the same-date/11-minute/12-hour limits.
        // Running wakes use their effective launch_at, never the device's current time.
        guard (5...240).contains(minutes), let wake else { throw HAError.protocolError("No wake time is available") }
        return wake.addingTimeInterval(Double(minutes) * 60)
    }
    public static func picked(_ time: ScheduleTime, after base: Date, calendar: Calendar = ClockPreferences.shared.calendar) throws -> Date {
        guard let at = calendar.nextDate(after: base, matching: DateComponents(hour: time.hour, minute: time.minute, second: 0), matchingPolicy: .nextTimePreservingSmallerComponents) else { throw HAError.protocolError("Choose a valid wake time") }
        return at
    }
    public static func overrideWrite(at: Date, entities: [String: HAEntity], now: Date = .now, calendar: Calendar = ClockPreferences.shared.calendar) throws -> ScheduleWrite {
        guard at > now, let helper = entities["input_datetime.launch_override"], !helper.isUnavailable, helper["has_date"].bool == true else { throw HAError.protocolError("Wake override is unavailable") }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = calendar.timeZone; f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return ScheduleWrite(domain: "input_datetime", service: "set_datetime", entities: [helper.entityID], data: ["datetime": .string(f.string(from: at))])
    }
}

public struct WakeRun: Identifiable, Codable, Sendable {
    public let id: String
    public let at: Date
    public let action: String
    public let by: String
    public init(id: String, at: Date, action: String, by: String) { self.id = id; self.at = at; self.action = action; self.by = by }
}
@MainActor public extension HomeStore {
    var wakeControlEntities: [String: HAEntity] {
        #if DEBUG
        if wakeControlCapture {
            var values = WakeControlSample.entities()
            if let wakeCaptureOverride {
                let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = ClockPreferences.shared.calendar.timeZone; f.dateFormat = "yyyy-MM-dd HH:mm:ss"
                values["input_datetime.launch_override"] = HAEntity(entityID: "input_datetime.launch_override", state: f.string(from: wakeCaptureOverride), attributes: ["has_date": true])
            }
            return values
        }
        #endif
        return entities
    }
    var wakeControlCapture: Bool {
        #if DEBUG
        return DemoHouse.enabled && ProcessInfo.processInfo.environment["FD_CAPTURE_WAKE_CONTROL"] == "1"
        #else
        return false
        #endif
    }
    var effectiveWake: EffectiveWake {
        if contract == 3 && !wakeControlCapture {
            guard let wake = try? NextWakeStatus(launch: flightDayModel["launch"]) else { return EffectiveWake(state: .unavailable, date: nil, overridden: false) }
            return EffectiveWake(state: wake.armed ? .armed : .off, date: wake.at, overridden: ["override", "delayed"].contains(wake.source))
        }
        if !wakeControlCapture, let entity = entities[HAWakeControlService.nextWakeEntityID] {
            let raw: JSONValue = ["state": .string(entity.state), "attributes": .object(entity.attributes)]
            guard let wake = try? NextWakeStatus(json: raw) else { return EffectiveWake(state: .unavailable, date: nil, overridden: false) }
            return EffectiveWake(state: wake.armed ? .armed : .off, date: wake.at, overridden: wake.source == "override")
        }
        return WakeControl.next(wakeControlEntities)
    }
    var wakeIsRunning: Bool {
        launchInProgress || ["countdown", "launching", "alarm", "snoozed", "launch", "ramp"].contains(entities["input_select.launch_state"]?.state ?? "")
    }
    func makeWakeControlService() throws -> any WakeControlService {
        if wakeControlCapture { return try WakeHistorySample.service(wake: effectiveWake.date ?? .now.addingTimeInterval(3600)) }
        guard let info = clientInfo, WakeControlAccess.controlsVisible(info: info, model: flightDayModel), let client else { throw FlightDayCommandError("unauthorized") }
        if let wakeControlService { return wakeControlService }
        if info.contract == 3 { return try V3WakeControlService(connection: client.connection, info: info) }
        return try HAWakeControlService(client: client, info: info)
    }
}
