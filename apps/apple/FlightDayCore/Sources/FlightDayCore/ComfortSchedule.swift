import Foundation

/// Only shared helpers are writable here. HA owns every thermostat action and schedule trigger.
public enum ComfortSchedule {
    public static let switchID = "input_boolean.comfort_schedule_enabled"
    public static let periods = ["night", "wake", "day"]
    public static func summary(entities: [String: HAEntity]) -> String? {
        let values = periods.compactMap { period -> Double? in
            guard let helper = entities["input_number.\(period)_temperature"], !helper.isUnavailable,
                  let value = Double(helper.state), target(value, period: period, entities: entities) != nil else { return nil }
            return value
        }
        guard values.count == 3, let time = entities["input_datetime.day_temperature_time"].flatMap({ ScheduleTime($0.state) }) else { return nil }
        func degrees(_ value: Double) -> String { value == value.rounded() ? "\(Int(value))°" : String(format: "%.1f°", value) }
        return "Night \(degrees(values[0])) · Wake \(degrees(values[1])) · Day \(degrees(values[2])) from \(time.label)"
    }
    public static func enabled(_ value: Bool, entities: [String: HAEntity]) -> HAServiceCall? {
        guard let helper = entities[switchID], ["on", "off"].contains(helper.state) else { return nil }
        return HAServiceCall(domain: "input_boolean", service: value ? "turn_on" : "turn_off", entity: switchID, data: [:])
    }
    public static func target(_ value: Double, period: String, entities: [String: HAEntity]) -> HAServiceCall? {
        guard periods.contains(period), value.isFinite,
              let helper = entities["input_number.\(period)_temperature"], !helper.isUnavailable,
              let current = Double(helper.state), current.isFinite,
              let min = helper["min"].double, let max = helper["max"].double, let step = helper["step"].double,
              min.isFinite, max.isFinite, step.isFinite, step > 0, min <= max, (min...max).contains(value),
              abs((value - min) / step - ((value - min) / step).rounded()) < 0.00001 else { return nil }
        return HAServiceCall(domain: "input_number", service: "set_value", entity: helper.entityID, data: ["value": .number(value)])
    }
    public static func dayStarts(_ time: ScheduleTime, entities: [String: HAEntity]) -> HAServiceCall? {
        let id = "input_datetime.day_temperature_time"
        guard let helper = entities[id], !helper.isUnavailable, ScheduleTime(helper.state) != nil else { return nil }
        return HAServiceCall(domain: "input_datetime", service: "set_datetime", entity: id, data: ["time": .string(time.wire)])
    }
    public static func validate(_ command: HAServiceCall, entities: [String: HAEntity]) -> Bool {
        let expected: HAServiceCall?
        if command.entity == switchID { expected = enabled(command.service == "turn_on", entities: entities) }
        else if command.entity == "input_datetime.day_temperature_time", let time = command.data["time"]?.string.flatMap(ScheduleTime.init) { expected = dayStarts(time, entities: entities) }
        else if let period = periods.first(where: { command.entity == "input_number.\($0)_temperature" }), let value = command.data["value"]?.double { expected = target(value, period: period, entities: entities) }
        else { return false }
        return expected.map { $0.domain == command.domain && $0.service == command.service && $0.entity == command.entity && $0.data == command.data } ?? false
    }
}
