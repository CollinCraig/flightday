import Foundation

public enum WakeCommand: Sendable {
    case advance, launchNow, backToBed

    public func payload(by: String) -> JSONValue {
        var variables: [String: JSONValue] = ["by": .string(String(by.prefix(25)))]
        switch self {
        case .advance: variables["minutes"] = 1
        case .launchNow: variables["now"] = true
        case .backToBed: break
        }
        return ["entity_id": .string(self == .backToBed ? "script.back_to_bed" : "script.launch_alarm_advance"),
                "variables": .object(variables)]
    }

    public static func advancedTime(from current: Date, now: Date, launchNow: Bool) -> Date {
        min(current, launchNow ? now.addingTimeInterval(10) : max(now.addingTimeInterval(60), current.addingTimeInterval(-60)))
    }
}

public struct WakeCrew: RawRepresentable, CaseIterable, Identifiable, Sendable, Hashable {
    public let rawValue: String
    public var id: String { rawValue }
    private init(known value: String) { rawValue = value }
    public static let both = WakeCrew(known: "both")
    public static var everyone: WakeCrew { WakeCrew(known: RolesStore.usesV3Model ? "everyone" : "both") }
    public init?(rawValue: String) {
        guard ["both", "everyone"].contains(rawValue)
                || RolesStore.current.people.contains(where: { $0.id == rawValue || $0.legacy_key == rawValue })
                || RolesStore.legacyLabel(rawValue) != nil else { return nil }
        self.rawValue = rawValue
    }
    public static var allCases: [WakeCrew] {
        var values = [everyone]
        for person in RolesStore.current.people {
            let value = WakeCrew(known: person.legacy_key ?? person.id)
            if !values.contains(value) { values.append(value) }
        }
        for key in RolesStore.legacyCrewKeys where !values.contains(where: { $0.rawValue == key }) {
            values.append(WakeCrew(known: key))
        }
        return values
    }
    public var label: String {
        if ["both", "everyone"].contains(rawValue) { return "Everyone" }
        return RolesStore.current.people.first { $0.legacy_key == rawValue || $0.id == rawValue }.map(RolesStore.personName)
            ?? RolesStore.legacyLabel(rawValue) ?? "Person"
    }
}

public struct WakeMorning: Identifiable, Sendable, Equatable {
    public let id: String
    public let crew: String
    public let liftoff: String
    public let up: String
    public let snoozes: Int
    public let outcome: String
    public let backToBed: String?

    public init?(_ value: JSONValue) {
        guard let id = value["id"].string, id.count >= 10,
              let outcome = value["outcome"].string, ["up", "scrubbed", "scrub"].contains(outcome) else { return nil }
        self.id = id
        crew = WakeCrew(rawValue: value["crew"].string ?? "both")?.label ?? "Everyone"
        liftoff = value["liftoff"].string ?? "—"
        up = value["up"].string ?? ""
        snoozes = max(0, value["snoozes"].int ?? 0)
        self.outcome = outcome
        backToBed = value["back_to_bed"].string
    }

    public init?(flightDay value: JSONValue, model: JSONValue) {
        guard let id = value["id"].string, let outcome = value["outcome"].string,
              ["up", "scrubbed", "timeout"].contains(outcome) else { return nil }
        self.id = id; self.outcome = outcome
        crew = value["crew"].array.compactMap(\.string).map { model["people"][$0]["name"].string ?? "Person" }.joined(separator: ", ")
        liftoff = value["liftoff"].date.map { ClockPreferences.time($0) } ?? "—"
        up = value["up"].date.map { ClockPreferences.time($0) } ?? "—"
        snoozes = max(0, value["snoozes"].int ?? 0)
        backToBed = nil
    }

    public static func history(_ rows: [JSONValue], current: String?) -> [WakeMorning] {
        var days: [String: WakeMorning] = [:]
        for text in rows.compactMap({ $0["state"].string ?? $0["s"].string }) + [current].compactMap({ $0 }) {
            guard let json = try? JSONValue.parse(Data(text.utf8)), let morning = WakeMorning(json) else { continue }
            days[String(morning.id.prefix(10))] = morning
        }
        return Array(days.values.sorted { $0.id > $1.id }.prefix(7))
    }

    public static func canReturnToBed(state: String?, upAt: Date?, now: Date = .now, calendar: Calendar = .current) -> Bool {
        state == "up" && upAt.map { $0 <= now && calendar.isDate($0, inSameDayAs: now) } == true
            && calendar.component(.hour, from: now) < 12
    }
}

extension HAEntity {
    public var helperDate: Date? {
        if let timestamp = attributes["timestamp"]?.double, timestamp > 0 { return Date(timeIntervalSince1970: timestamp) }
        if let date = ISO.parse(state) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = ClockPreferences.shared.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: state)
    }
}

extension HAClient {
    public func wakeCommand(_ command: WakeCommand, by: String = "apple") async throws {
        try await send("services/script/turn_on", method: "POST", body: command.payload(by: by))
    }

    public func wakeHistory(now: Date = .now) async throws -> [JSONValue] {
        let start = ISO.string(now.addingTimeInterval(-8 * 86400))
        let data = try await send("history/period/\(start)?filter_entity_id=input_text.launch_last&no_attributes")
        return try JSONValue.parse(data).array.flatMap(\.array)
    }
}

public enum WakeRecovery {
    public static func event(entities: [String: HAEntity], screenID: String, now: Date = .now, calendar: Calendar = .current) -> WallEvent? {
        let context = entities["input_text.launch_context"].flatMap { try? JSONValue.parse(Data($0.state.utf8)) } ?? .null
        var data = context.object
        data["alarm_id"] = .string(entities["input_text.launch_alarm_id"]?.state ?? "")
        data["snoozes"] = .number(Double(entities["counter.launch_snoozes"]?.state ?? "0") ?? 0)
        if let at = entities["input_datetime.launch_at"]?.helperDate { data["launch_at"] = .string(ISO.string(at)) }
        if let deadline = entities["input_datetime.launch_deadline"]?.helperDate {
            data["deadline"] = .string(ISO.string(deadline))
            data["can_snooze"] = .bool(deadline.timeIntervalSince(now) >= 180 && (entities["input_datetime.launch_at"]?.helperDate ?? deadline) < deadline)
            data["final"] = .bool((entities["input_datetime.launch_at"]?.helperDate ?? .distantPast) >= deadline)
        }
        data["deadline_reason"] = .string(entities["input_text.launch_deadline_reason"]?.state ?? "")
        if entities["input_boolean.sleep_mode"]?.isOn == true, entities["input_boolean.back_to_bed"]?.isOn == true,
           entities["input_select.sleep_scope"]?.state == "bedroom" {
            guard RolesStore.current.isBedroomScreen(screenID) else { return nil }
            data["action"] = "back_to_bed"; data["screens"] = .array(RolesStore.current.screens.filter { $0.area == RolesStore.current.roles.bedroom }.map { .string($0.legacy_id ?? $0.id) })
            data["sound"] = .string(entities["input_select.sleep_sound"]?.state ?? "Off")
        } else {
            switch entities["input_select.launch_state"]?.state {
            case "countdown", "ringing": data["action"] = "launch_sequence"
            case "snoozed": data["action"] = "snooze"
            case "up": data["action"] = "up"
            case "scrubbed": data["action"] = "scrub"
            case "idle":
                // HA resets launch_state at noon; a timed late-morning briefing can outlive that reset.
                guard calendar.component(.hour, from: now) >= 12,
                      entities["input_boolean.back_to_bed"]?.isOn != true,
                      let launch = entities["input_datetime.launch_at"]?.helperDate,
                      let up = entities["input_datetime.launch_up_at"]?.helperDate,
                      calendar.isDate(launch, inSameDayAs: now), calendar.isDate(up, inSameDayAs: now), up <= now else { return nil }
                let wake = min(launch, up)
                let duration = BriefingDuration(rawValue: entities["input_select.briefing_hours"]?.state ?? "2") ?? .two
                guard duration.end(wake: wake, calendar: calendar) > now else { return nil }
                data["action"] = "up"; data["launch_at"] = .string(ISO.string(wake))
            default: return nil
            }
        }
        return WallEvent(data: .object(data), base: URL(string: "http://localhost")!)
    }
}
