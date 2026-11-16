import Foundation

public enum ComfortAction: String, CaseIterable, Sendable {
    case resume, freshAir = "fresh_air", closeUp = "close_up", keepOpen = "keep_open"
    case notToday = "not_today", justOff = "just_off", keepOff = "keep_off", leaveIt = "leave_it", skip
    public var script: String {
        switch self {
        case .resume: "script.comfort_resume"
        case .freshAir: "script.comfort_fresh_air_start"
        case .closeUp: "script.comfort_fresh_air_end"
        case .keepOpen: "script.comfort_keep_open"
        case .skip: "script.comfort_plan_skip"
        default: "script.comfort_dismiss"
        }
    }
    public var label: String {
        switch self {
        case .resume: "Resume Auto"
        case .freshAir: "Fresh air mode"
        case .closeUp: "Close up"
        case .keepOpen: "Keep open 1 h"
        case .notToday: "Not today"
        case .justOff: "Just off"
        case .keepOff: "Keep off"
        case .leaveIt: "Leave it"
        case .skip: "Skip today"
        }
    }
}

/// A read model only. HA owns blending, timers, plans, guards and every automatic HVAC decision.
public struct SmartComfort: Sendable {
    public let available: Bool
    public let state: String
    public let data: JSONValue
    public let plan: JSONValue
    public init(entities: [String: HAEntity], connected: Bool, roles: Roles = RolesStore.current) {
        let sensor = entities["sensor.comfort_status"]
        available = roles.roles.thermostat != nil && roles.modules.smart_comfort && connected && sensor.map { ["disabled", "auto", "manual_hold", "manual_off", "fresh_air", "door_pause", "fault"].contains($0.state) } == true
        state = available ? sensor!.state : "unavailable"
        data = available ? .object(sensor!.attributes) : .null
        // Some HA template versions emit a Python dictionary string. Never evaluate it; use the real plan sensor.
        var candidate = data["plan"]
        if case .string(let text) = candidate { candidate = (try? JSONValue.parse(Data(text.utf8))) ?? .null }
        if candidate.object.isEmpty, connected, let sensor = entities["sensor.comfort_plan"], !sensor.isUnavailable {
            var attributes = sensor.attributes; attributes["state"] = .string(sensor.state); candidate = .object(attributes)
        }
        plan = connected ? candidate : .null
    }
    public var statusLine: String { data["status_line"].string ?? (RolesStore.current.roles.thermostat == nil ? "Add a thermostat" : "Comfort · waiting for the house") }
    public var indoor: JSONValue { data["indoor"] }
    public var roomNotice: String { indoor["notice"].string ?? "Room sensors · waiting for Apple Home" }
    public var planState: String { plan["state"].string ?? "none" }
    public var planSummary: String { plan["summary"].string ?? plan["plan"]["summary"].string ?? "" }
    public var planItems: [JSONValue] {
        if !plan["items"].array.isEmpty { return plan["items"].array }
        let body = plan["plan"].object.isEmpty ? plan : plan["plan"]
        var result = body["periods"].array.compactMap { period -> JSONValue? in
            guard let name = period["period"].string, let target = period["target_f"].double, target.isFinite else { return nil }
            return ["text": .string("\(name.capitalized) \(String(format: "%g", target))° — \(period["why"].string ?? "")")]
        }
        for key in ["precool", "fresh_air"] {
            let item = body[key]
            if let why = item["why"].string { result.append(["time": item["start"], "text": .string((key == "precool" ? "Pre-cool" : "Fresh air") + " · " + why)]) }
        }
        if let note = body["humidity_note"].string { result.append(["text": .string(note)]) }
        return result
    }
    public var planLine: String {
        switch planState {
        case "active": "Plan · " + planSummary
        case "suggested": "Plan (not applied) · " + planSummary
        case "skipped": "AI plan skipped today — on schedule"
        case "rejected": "AI plan rejected — on schedule"
        case "stale": "AI plan expired — on schedule"
        default: "AI plan unavailable — on schedule"
        }
    }
    public var briefingLine: String? {
        guard available else { return nil }
        if ["fresh_air", "manual_off"].contains(state) { return data["briefing_line"].string.flatMap { $0.isEmpty ? nil : $0 } }
        if ["active", "suggested"].contains(planState), !planSummary.isEmpty { return planSummary }
        return data["briefing_line"].string.flatMap { $0.isEmpty ? nil : $0 }
    }
    public static func quiet(bedroom: Bool, sleeping: Bool, night: Bool) -> Bool { bedroom && (sleeping || night) }
    public static func isNudge(_ event: JSONValue) -> Bool { event["action"].string == "comfort" }
    public static func command(_ action: ComfortAction, by: String, entities: [String: HAEntity], connected: Bool) -> HAServiceCall? {
        guard RolesStore.current.modules.smart_comfort, RolesStore.current.roles.thermostat != nil, connected, let script = entities[action.script], !script.isUnavailable else { return nil }
        var variables: [String: JSONValue] = ["by": .string(String(by.prefix(80)))]
        if action.script == "script.comfort_dismiss" { variables["kind"] = .string(action.rawValue) }
        if action == .keepOpen { variables["minutes"] = 60 }
        return HAServiceCall(domain: "script", service: "turn_on", entity: script.entityID, data: ["variables": .object(variables)])
    }
    public func advertisedAction(_ key: String, by: String, entities: [String: HAEntity], connected: Bool, fields: [String: JSONValue] = [:]) -> HAServiceCall? {
        guard ["replan", "dismiss"].contains(key), connected, let id = plan["actions"][key].string,
              id.hasPrefix("script.comfort_"), let script = entities[id], !script.isUnavailable else { return nil }
        var variables = fields; variables["by"] = .string(String(by.prefix(80)))
        return HAServiceCall(domain: "script", service: "turn_on", entity: id, data: ["variables": .object(variables)])
    }

    public static let settings: [(id: String, label: String)] = [
        ("input_boolean.comfort_auto", "Auto heat & cool"), ("input_select.comfort_manual_hold", "Manual changes last"),
        ("input_boolean.comfort_fresh_air_suggest", "Suggest fresh-air days"),
        ("input_number.fresh_air_outside_low", "Outside between · low"), ("input_number.fresh_air_outside_high", "Outside between · high"),
        ("input_select.fresh_air_humidity", "Humidity"), ("input_number.fresh_air_inside_low", "Tell me if inside drops below"),
        ("input_number.fresh_air_inside_high", "Tell me if inside rises above"), ("input_boolean.comfort_notify_phone", "Phone notifications"),
        ("input_number.comfort_switch_margin", "Switch heat/cool after"), ("input_number.fresh_air_gust_max", "Fresh-air gust limit"),
        ("input_select.comfort_focus_room", "Comfort for"), ("input_boolean.comfort_room_bias", "Aim for the rooms, not the thermostat"),
        ("input_number.comfort_rh_high", "Humidity: run the AC above"), ("input_boolean.comfort_ai_plan", "Use AI plan")
    ]
    public static func setting(id: String, value: JSONValue, entities: [String: HAEntity], connected: Bool) -> ScheduleWrite? {
        guard connected, settings.contains(where: { $0.id == id }), let helper = entities[id], !helper.isUnavailable else { return nil }
        switch helper.domain {
        case "input_boolean":
            guard ["on", "off"].contains(helper.state), case .bool(let on) = value else { return nil }
            return ScheduleWrite(domain: helper.domain, service: on ? "turn_on" : "turn_off", entities: [id], data: [:])
        case "input_select":
            guard let option = value.string, helper["options"].array.compactMap(\.string).contains(option),
                  helper["options"].array.compactMap(\.string).contains(helper.state) else { return nil }
            return ScheduleWrite(domain: helper.domain, service: "select_option", entities: [id], data: ["option": .string(option)])
        case "input_number": return number(id: id, value: value, entities: entities)
        default: return nil
        }
    }
    private static func number(id: String, value: JSONValue, entities: [String: HAEntity]) -> ScheduleWrite? {
        guard let helper = entities[id], !helper.isUnavailable, let current = Double(helper.state), current.isFinite,
              case .number(let value) = value, value.isFinite, let low = helper["min"].double, let high = helper["max"].double,
              let step = helper["step"].double, low.isFinite, high.isFinite, step.isFinite, step > 0, low <= high,
              (low...high).contains(current), (low...high).contains(value), abs((value - low) / step - ((value - low) / step).rounded()) < 0.00001 else { return nil }
        return ScheduleWrite(domain: "input_number", service: "set_value", entities: [id], data: ["value": .number(value)])
    }
    public func proposal(key: String, value: JSONValue, entities: [String: HAEntity], connected: Bool) -> ScheduleWrite? {
        let allowed = ["day_temperature", "night_temperature", "wake_temperature", "day_temperature_time", "comfort_switch_margin", "fresh_air_humidity", "fresh_air_outside_low", "fresh_air_outside_high", "comfort_rh_high", "comfort_room_bias"]
        guard connected, allowed.contains(key), plan["proposals"].array.contains(where: { $0["key"].string == key && $0["value"] == value }) else { return nil }
        if key == "day_temperature_time" {
            let id = "input_datetime." + key
            guard let helper = entities[id], let old = ScheduleTime(helper.state), let text = value.string, let new = ScheduleTime(text), new.second == 0 else { return nil }
            let gap = abs((old.hour * 60 + old.minute) - (new.hour * 60 + new.minute))
            guard min(gap, 1440 - gap) <= 15 else { return nil }
            return ScheduleWrite(domain: "input_datetime", service: "set_datetime", entities: [id], data: ["time": .string(new.wire)])
        }
        let id = (key == "comfort_room_bias" ? "input_boolean." : key == "fresh_air_humidity" ? "input_select." : "input_number.") + key
        if id.hasPrefix("input_number.") {
            guard let helper = entities[id], let old = Double(helper.state), let step = helper["step"].double, let new = value.double,
                  abs(new - old) <= step + 0.00001 else { return nil }
            return Self.number(id: id, value: value, entities: entities)
        }
        if id.hasPrefix("input_select."), let helper = entities[id] {
            let options = helper["options"].array.compactMap(\.string)
            guard let old = options.firstIndex(of: helper.state), let new = value.string.flatMap({ options.firstIndex(of: $0) }), abs(old - new) <= 1 else { return nil }
        }
        return Self.setting(id: id, value: value, entities: entities, connected: connected)
    }
}
