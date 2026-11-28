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
        let sensor = entities[HAWakeControlService.nextWakeEntityID]
        // A usable sensor is authoritative, including an explicit disarmed state.
        if let sensor, !sensor.isUnavailable, let at = sensor.helperDate {
            return AlarmState(hour: calendar.component(.hour, from: at), minute: calendar.component(.minute, from: at), enabled: sensor["armed"].bool == true && at > now, source: "Home Assistant", date: at)
        }
        let sensorAllowsArming = sensor?["armed"].bool != false
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let alarmID = entities["input_text.launch_alarm_id"]?.state ?? ""
        let consumedID = String(alarmID.prefix(10))
        let lastJSON = entities["input_text.launch_last"].flatMap { try? JSONValue.parse(Data($0.state.utf8)) }
        let handledID = String((lastJSON?["id"].string ?? "").prefix(10))
        let override = entities["input_datetime.launch_override"]?.helperDate
        let lastDate = String((lastJSON?["date"].string ?? lastJSON?["id"].string ?? "").prefix(10))
        func consumed(_ day: Date) -> Bool {
            let key = formatter.string(from: day)
            if consumedID == key { return true }
            if lastJSON?["outcome"].string == "cancelled", lastDate == key { return true }
            // The guard deliberately moves the ID to yesterday when re-arming an override.
            if let override, override > now, calendar.isDate(override, inSameDayAs: day),
               let yesterday = calendar.date(byAdding: .day, value: -1, to: day) {
                let time = String(format: "%02d:%02d", calendar.component(.hour, from: override), calendar.component(.minute, from: override))
                if alarmID == formatter.string(from: yesterday) + "T" + time { return false }
            }
            return handledID == key
        }
        let master = (entities["input_boolean.launch_alarm_enabled"]?.isOn ?? false) && sensorAllowsArming
        for offset in 0..<8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            guard !consumed(day) else { continue }
            let name = HAClient.weekdays[calendar.component(.weekday, from: day) - 1]
            let parts = entities["input_datetime.launch_time_\(name)"]?.state.split(separator: ":").compactMap { Int($0) } ?? []
            guard parts.count >= 2, let scheduled = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day) else { continue }
            let at = override.flatMap { $0 > now && calendar.isDate($0, inSameDayAs: day) ? $0 : nil } ?? scheduled
            guard at > now else { continue }
            return AlarmState(hour: calendar.component(.hour, from: at), minute: calendar.component(.minute, from: at), enabled: master && (entities["input_boolean.launch_alarm_\(name)"]?.isOn ?? false), source: "Home Assistant", date: at)
        }
        return AlarmState(hour: fallback.hour, minute: fallback.minute, enabled: fallback.enabled && sensorAllowsArming && !consumed(now), source: fallback.source, date: fallback.date)
    }
}
