import Foundation

public enum GoodnightPolicy {
    // Choices moved to House → Cabin climate (owner-approved, 15 November 2026).
    public static let goodnightClimateInConfirmation = false
    public static let groups = ["wake", "sound", "house", "screen", "try", "alarm_settings"]
    public static let minimumTarget = 44.0
    public static let confirmationSeconds = 2.8
    public static func needsClimateChoice(state: String, enabled: Bool = goodnightClimateInConfirmation) -> Bool { enabled && ["manual_off", "fresh_air"].contains(state) }
    public static func acceptsSelect(openedAt: Double, now: Double) -> Bool { now - openedAt >= 0.4 }
    public static func focusOrder(scopeControl: Bool, asleep: Bool = false) -> [String] { (asleep ? ["delay", "sound"] : ["wake", "alarm", "sound"] + (scopeControl ? ["scope"] : [])) + ["primary", "more"] }
    public static func night(sleeping: Bool, personal: Bool, bedroom: Bool, now: Date, calendar: Calendar = .current) -> Bool {
        sleeping || (personal || bedroom) && (calendar.component(.hour, from: now) >= 20 || calendar.component(.hour, from: now) < 4)
    }
}
public enum GoodnightCopy {
    public static let values: [String: String] = {
        guard let url = Bundle.module.url(forResource: "goodnight-copy", withExtension: "json"), let data = try? Data(contentsOf: url),
              let value = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }; return value
    }()
    public static func text(_ key: String, _ fields: [String: String] = [:]) -> String {
        fields.reduce(values["goodnight." + key] ?? key) { $0.replacingOccurrences(of: "{" + $1.key + "}", with: $1.value) }
    }
}
public struct GoodnightSnapshot: Sendable {
    public let contract: Int
    public let connected: Bool
    public let now: Date
    public let calendar: Calendar
    public let entities: [String: HAEntity]
    public let model: JSONValue
    public let roleConfig: JSONValue
    public let wake: Date?
    public let changedForDay: Bool
    public let defaultAlarm: Bool
    public let masterOn: Bool?
    public let sleeping: Bool
    public let sound: String
    public let sounds: [String]
    public let powerLabelKey: String?
    public var supportsScope: Bool { contract == 3 }
    public func entity(_ key: String) -> HAEntity? {
        if contract == 3 { guard let id = model["entities"][key].string else { return nil }; return entities[id] }
        return FlightDayKeys.legacy[key].flatMap { entities[$0] }
    }
    public init(contract: Int, connected: Bool, entities: [String: HAEntity], model: JSONValue = .null, roleConfig: JSONValue = .null, now: Date = .now, calendar: Calendar = ClockPreferences.shared.calendar) {
        self.contract = contract; self.connected = connected; self.entities = entities; self.model = model; self.roleConfig = roleConfig; self.now = now; self.calendar = calendar
        func read(_ key: String) -> HAEntity? {
            let id = contract == 3 ? model["entities"][key].string : FlightDayKeys.legacy[key]
            return id.flatMap { entities[$0] }
        }
        masterOn = read("alarm_enabled").map(\.isOn)
        sleeping = read("sleep_mode")?.isOn == true
        sound = read("sleep_sound")?.state ?? "Off"
        let options = read("sleep_sound")?["options"].array.compactMap(\.string) ?? []
        sounds = options.filter { $0 != "Off" }
        let explicit: Date?
        let source: String?
        if contract == 3 { explicit = model["launch"]["next_wake"]["at"].date; source = model["launch"]["next_wake"]["source"].string }
        else { explicit = entities[HAWakeControlService.nextWakeEntityID]?.state.flatMapISO; source = entities[HAWakeControlService.nextWakeEntityID]?["source"].string }
        let override = read("wake_override")?.helperDate
        let validOverride = override.flatMap { $0 > now && calendar.component(.year, from: $0) > 2000 ? $0 : nil }
        let skippedToday = contract == 3 ? model["launch"]["next_wake"]["skipped_today"].bool == true : entities[HAWakeControlService.nextWakeEntityID]?["skipped_today"].bool == true
        var next = explicit.flatMap { $0 > now ? $0 : nil } ?? validOverride
        if next == nil {
            for offset in 0..<8 {
                if offset == 0 && skippedToday { continue }
                guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
                let key = String(HAClient.weekdays[calendar.component(.weekday, from: day) - 1].prefix(3))
                guard read("alarm_" + key)?.isOn == true, let raw = read("wake_" + key)?.state, let time = ScheduleTime(raw),
                      let at = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: day), at > now else { continue }
                next = at; break
            }
        }
        wake = next
        changedForDay = ["override", "delayed"].contains(source ?? "") && explicit == next && next != nil || validOverride == next && next != nil
        if let next {
            let key = String(HAClient.weekdays[calendar.component(.weekday, from: next) - 1].prefix(3))
            defaultAlarm = read("alarm_" + key)?.isOn == true || changedForDay || model["launch"]["next_wake"]["armed"].bool == true
        } else { defaultAlarm = false }
        let off = roleConfig["roles"]["goodnight_off"]
        func includes(_ field: String) -> Bool { off[field].string == "all" || !off[field].array.isEmpty }
        powerLabelKey = includes("lights") ? (includes("media") ? "power_both" : "power_lights") : includes("media") ? "power_tvs" : nil
    }
    public var day: Date { wake ?? calendar.date(byAdding: .day, value: 1, to: now) ?? now }
    public var dayKey: String { String(HAClient.weekdays[calendar.component(.weekday, from: day) - 1].prefix(3)) }
    public var weeklyWake: Date? {
        guard let raw = entity("wake_" + dayKey)?.state, let time = ScheduleTime(raw) else { return nil }
        return calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: day)
    }
    public func quickTime(weekend: Bool) -> ScheduleTime? {
        let names = weekend ? ["sat", "sun"] : ["mon", "tue", "wed", "thu", "fri"]
        return names.compactMap { entity("wake_" + $0)?.state }.compactMap(ScheduleTime.init).first
    }
    public func weeklyAlarm(on date: Date) -> Bool { entity("alarm_" + HAClient.weekdays[calendar.component(.weekday, from: date) - 1].prefix(3))?.isOn == true }
    public var caption: String {
        let df = DateFormatter(); df.calendar = calendar; df.timeZone = calendar.timeZone; df.dateFormat = "EEEE"
        let name = df.string(from: day)
        let prefix = calendar.isDate(day, inSameDayAs: now) ? GoodnightCopy.text("today") : calendar.isDate(day, inSameDayAs: calendar.date(byAdding: .day, value: 1, to: now) ?? now) ? GoodnightCopy.text("tomorrow") : ""
        return GoodnightCopy.text("wake_caption", ["day": prefix.isEmpty ? name : prefix + ", " + name])
    }
}
private extension String { var flatMapISO: Date? { JSONValue.string(self).date } }

public struct GoodnightDraft: Sendable {
    public var wake: Date?
    public var alarm: Bool
    public var sound: String
    public var scope = "house"
    public var more = false
    public var useWeekly = false
    public var alarmTouched = false
    public init(_ snapshot: GoodnightSnapshot) { wake = snapshot.wake; alarm = snapshot.defaultAlarm; sound = snapshot.sound }
    public mutating func shift(_ minutes: Int) { if let wake { self.wake = wake.addingTimeInterval(Double(minutes) * 60) }; useWeekly = false }
    public mutating func toggleSound(last: String?, options: [String]) { sound = sound == "Off" ? last.flatMap { options.contains($0) ? $0 : nil } ?? options.first ?? "Off" : "Off" }
    public func changed(from snapshot: GoodnightSnapshot) -> Bool { useWeekly || wake != snapshot.wake }
    public func subline(_ snapshot: GoodnightSnapshot) -> String {
        guard let wake else { return GoodnightCopy.text("choose_wake") }
        guard alarm else { return GoodnightCopy.text("no_alarm") }
        let total = max(0, Int(wake.timeIntervalSince(snapshot.now) / 60))
        return GoodnightCopy.text("in_time", ["hours": String(total / 60), "minutes": String(total % 60)]) + ((changed(from: snapshot) || snapshot.changedForDay) ? GoodnightCopy.text("changed_suffix") : "")
    }
}
public struct GoodnightCommand: Codable, Sendable, Equatable {
    public let action: String?
    public let path: String?
    public let data: JSONValue
    public static func action(_ name: String, _ data: JSONValue = [:]) -> Self { Self(action: name, path: nil, data: data) }
    public static func service(_ path: String, _ data: JSONValue) -> Self { Self(action: nil, path: path, data: data) }
}
public enum GoodnightPlan {
    public static func commands(_ snapshot: GoodnightSnapshot, _ draft: GoodnightDraft, repeatWhileAsleep: Bool = false) -> [GoodnightCommand] {
        guard snapshot.connected, !snapshot.sleeping || repeatWhileAsleep else { return [] }
        var result: [GoodnightCommand] = []
        let needsOverride = draft.wake != nil && (draft.changed(from: snapshot) || draft.alarm && !snapshot.weeklyAlarm(on: draft.wake!) && !snapshot.changedForDay)
        if draft.useWeekly {
            if snapshot.contract == 3 { result.append(.action("set_override", ["at": .null])) }
            else { result.append(.service("services/input_datetime/set_datetime", ["entity_id": "input_datetime.launch_override", "datetime": .string(SleepSchedule.clearedOverride)])) }
        } else if needsOverride, let at = draft.wake {
            if snapshot.contract == 3 { result.append(.action("set_override", ["at": .string(ISO8601DateFormatter().string(from: at))])) }
            else {
                let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = snapshot.calendar.timeZone; f.dateFormat = "yyyy-MM-dd HH:mm:ss"
                result.append(.service("services/input_datetime/set_datetime", ["entity_id": "input_datetime.launch_override", "datetime": .string(f.string(from: at))]))
            }
        }
        let soundChanged = draft.sound != snapshot.sound
        if snapshot.contract == 3 {
            if snapshot.masterOn.map({ $0 != draft.alarm }) ?? draft.alarmTouched { result.append(.action("set", ["key": "alarm_enabled", "value": .bool(draft.alarm)])) }
            if soundChanged { result.append(.action("set", ["key": "sleep_sound", "value": .string(draft.sound)])) }
            var data: [String: JSONValue] = [:]
            if soundChanged { data["sound"] = .string(draft.sound) }
            if draft.scope == "bedroom" { data["scope"] = "bedroom" }
            result.append(.action("goodnight", .object(data)))
        } else {
            var data: [String: JSONValue] = ["alarm": .bool(draft.alarm)]
            if soundChanged { data["sound"] = .string(draft.sound) }
            result.append(.service("services/script/goodnight", .object(data)))
        }
        return result
    }
    public static func execute(_ commands: [GoodnightCommand], contract: Int, pairedScreen: Bool,
        send: @Sendable (GoodnightCommand) async throws -> Void) async throws {
        for command in commands {
            if let action = command.action {
                guard contract == 3 else { throw FlightDayCommandError("unauthorized") }
                guard ["set", "set_override", "goodnight"].contains(action) else { throw FlightDayCommandError("policy_denied") }
                if action == "set" { guard ["alarm_enabled", "sleep_sound"].contains(command.data["key"].string ?? "") else { throw FlightDayCommandError("policy_denied") } }
            } else {
                guard contract == 2, !pairedScreen, ["services/script/goodnight", "services/input_datetime/set_datetime"].contains(command.path ?? "") else { throw FlightDayCommandError("unauthorized") }
                if command.path == "services/input_datetime/set_datetime" { guard command.data["entity_id"].string == "input_datetime.launch_override" else { throw FlightDayCommandError("policy_denied") } }
            }
            try await send(command)
        }
    }
}
public extension HAClient {
    func applyGoodnight(_ snapshot: GoodnightSnapshot, draft: GoodnightDraft, repeatWhileAsleep: Bool = false) async throws {
        let commands = GoodnightPlan.commands(snapshot, draft, repeatWhileAsleep: repeatWhileAsleep)
        try await GoodnightPlan.execute(commands, contract: snapshot.contract, pairedScreen: connection.pairedScreen) { command in
            if let name = command.action {
                let result = try await action(name, data: command.data)
                guard result["result"].string != "denied", result["ok"].bool != false else { throw FlightDayCommandError("policy_denied") }
            } else if let path = command.path { _ = try await send(path, method: "POST", body: command.data) }
        }
    }
}
@MainActor public extension HomeStore {
    func goodnightSnapshot(now: Date = .now) -> GoodnightSnapshot {
        let config = (try? JSONValue.parse(JSONEncoder().encode(RolesStore.current))) ?? .null
        return GoodnightSnapshot(contract: contract, connected: status.isConnected && hasGoodnightScript && (contract != 3 || !flightDayModel["entities"].object.isEmpty), entities: entities, model: flightDayModel, roleConfig: contract == 3 ? flightDayModel["config"] : config, now: now)
    }
}

public extension HAClient {
    /// Siri/widgets/Control Center: remembered house choices, with no wake write unless explicitly supplied.
    func goodnightFromPreferences(wakeTime: DateComponents? = nil) async throws {
        let info = try await clientInfo()
        guard !info.readOnly else { throw FlightDayCommandError("update_required") }
        let values = try await states()
        let model = info.contract == 3 ? try await haCommand(connection, ["type": "flightday/model"]) : .null
        let roleConfig = info.contract == 3 ? model["config"] : (try? JSONValue.parse(JSONEncoder().encode(RolesStore.current))) ?? .null
        let snapshot = GoodnightSnapshot(contract: info.contract, connected: true, entities: Dictionary(values.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new }), model: model, roleConfig: roleConfig)
        var draft = GoodnightDraft(snapshot)
        if let hour = wakeTime?.hour, let minute = wakeTime?.minute {
            guard let at = snapshot.calendar.date(bySettingHour: hour, minute: minute, second: 0, of: snapshot.day) else { throw FlightDayCommandError("invalid_args") }
            draft.wake = at; draft.alarm = true
        }
        try await applyGoodnight(snapshot, draft: draft, repeatWhileAsleep: true)
    }
}

public enum GoodnightConfirmation {
    public static func lines(snapshot: GoodnightSnapshot, draft: GoodnightDraft, thermostat: String?) -> [(String, String)] {
        guard snapshot.connected else { return [] }
        var lines: [(String, String)] = []
        if ["power_both", "power_lights"].contains(snapshot.powerLabelKey ?? "") { lines.append((GoodnightCopy.text("lights"), GoodnightCopy.text("off"))) }
        if ["power_both", "power_tvs"].contains(snapshot.powerLabelKey ?? "") { lines.append((GoodnightCopy.text("tvs"), GoodnightCopy.text("off"))) }
        lines.append((GoodnightCopy.text("sound"), draft.sound))
        lines.append((GoodnightCopy.text("alarm"), draft.alarm ? draft.wake.map { ClockPreferences.time($0) } ?? GoodnightCopy.text("off") : GoodnightCopy.text("off")))
        if let thermostat { lines.append((GoodnightCopy.text("thermostat"), thermostat)) }
        return Array(lines.prefix(5))
    }
}
