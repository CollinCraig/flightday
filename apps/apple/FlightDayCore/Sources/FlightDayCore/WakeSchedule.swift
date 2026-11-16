import Foundation

public struct HAServiceCall: Sendable {
    public let domain: String
    public let service: String
    public let entity: String
    public let data: [String: JSONValue]
}

public enum WakeSchedule {
    public static func calls(time: DateComponents?, enabled: Bool, day: Date? = nil, now: Date = .now, calendar: Calendar = ClockPreferences.shared.calendar) -> [HAServiceCall] {
        var calls: [HAServiceCall] = []
        if let hour = time?.hour, let minute = time?.minute {
            let targetDay = day ?? HAClient.wakeDay(for: time, now: now)
            if let at = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: targetDay) {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = calendar.timeZone
                formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
                calls.append(HAServiceCall(domain: "input_datetime", service: "set_datetime", entity: "input_datetime.launch_override", data: ["datetime": .string(formatter.string(from: at))]))
            }
        }
        calls.append(HAServiceCall(domain: "input_boolean", service: enabled ? "turn_on" : "turn_off", entity: "input_boolean.launch_alarm_enabled", data: [:]))
        return calls
    }
    public static func next(entities: [String: HAEntity], fallback: AlarmState = AlarmState(), now: Date = .now, calendar: Calendar = ClockPreferences.shared.calendar) -> AlarmState {
        let master = entities["input_boolean.launch_alarm_enabled"]?.isOn ?? false
        let override = entities["input_datetime.launch_override"]?.helperDate
        for offset in 0..<8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            let name = HAClient.weekdays[calendar.component(.weekday, from: day) - 1]
            let parts = entities["input_datetime.launch_time_\(name)"]?.state.split(separator: ":").compactMap { Int($0) } ?? []
            guard parts.count >= 2, let scheduled = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day) else { continue }
            let at = override.flatMap { $0 > now && calendar.isDate($0, inSameDayAs: day) ? $0 : nil } ?? scheduled
            guard at > now else { continue }
            return AlarmState(hour: calendar.component(.hour, from: at), minute: calendar.component(.minute, from: at), enabled: master && (entities["input_boolean.launch_alarm_\(name)"]?.isOn ?? false), source: "Home Assistant", date: at)
        }
        return fallback
    }
}
