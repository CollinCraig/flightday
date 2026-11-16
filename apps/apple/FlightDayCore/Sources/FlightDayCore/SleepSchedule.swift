import Foundation

public struct ScheduleTime: Sendable, Hashable, Codable {
    public let hour: Int
    public let minute: Int
    public let second: Int
    public init?(hour: Int, minute: Int, second: Int = 0) {
        guard (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second) else { return nil }
        self.hour = hour; self.minute = minute; self.second = second
    }
    public init?(_ text: String) {
        let values = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(values.count), let h = Int(values[0]), let m = Int(values[1]), values.allSatisfy({ $0.count == 2 }),
              values.count == 2 || Int(values[2]) != nil else { return nil }
        self.init(hour: h, minute: m, second: values.count == 3 ? Int(values[2])! : 0)
    }
    /// A time-only Shortcuts parameter means the hours/minutes chosen in the user's local picker, not its date.
    public init?(clock date: Date, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = parts.hour, let minute = parts.minute else { return nil }
        self.init(hour: hour, minute: minute)
    }
    public var wire: String { String(format: "%02d:%02d:%02d", hour, minute, second) }
    public var label: String { ClockPreferences.parts(hour: hour, minute: minute).text }
    public func shifted(minutes: Int) -> Self {
        let total = ((hour * 60 + minute + minutes) % 1440 + 1440) % 1440
        return Self(hour: total / 60, minute: total % 60, second: second)!
    }
}

public struct ScheduleDay: Sendable, Identifiable, Equatable {
    public let id: String
    public let wake: ScheduleTime?
    public let bedtime: ScheduleTime?
    public let enabled: Bool
    public let ready: Bool
}

public struct ScheduleGroup: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let days: [ScheduleDay]
    public var wake: ScheduleTime? { days.first?.wake }
    public var bedtime: ScheduleTime? { days.first?.bedtime }
    public var enabled: Bool { days.first?.enabled == true }
    public var ready: Bool { !days.isEmpty && days.allSatisfy(\.ready) }
    public func summary(mode: ClockMode? = nil) -> String {
        func clock(_ value: ScheduleTime?) -> String {
            value.map { ClockPreferences.parts(hour: $0.hour, minute: $0.minute, mode: mode).text } ?? "unavailable"
        }
        return "\(name): bed \(clock(bedtime)) the night before · wake \(clock(wake))"
    }
}

public struct ScheduleWrite: Sendable {
    public let domain: String
    public let service: String
    public let entities: [String]
    public let data: [String: JSONValue]
    public func isConfirmed(by helpers: [String: HAEntity]) -> Bool {
        !entities.isEmpty && entities.allSatisfy { id in
            guard let helper = helpers[id], !helper.isUnavailable else { return false }
            if domain == "input_boolean" { return helper.state == (service == "turn_on" ? "on" : "off") }
            if domain == "input_select", let option = data["option"]?.string { return helper.state == option }
            if domain == "input_number", let number = data["value"]?.double { return Double(helper.state).map { abs($0 - number) < 0.00001 } == true }
            if let time = data["time"]?.string { return helper.state == time }
            if let datetime = data["datetime"]?.string { return helper.state == datetime }
            return false
        }
    }
}

public enum ScheduleField: String, Sendable { case wake, bedtime, enabled }

public enum ScheduleDays: String, CaseIterable, Sendable {
    case weekdays, saturday, sunday, everyDay
    case monday, tuesday, wednesday, thursday, friday

    public var days: [String] {
        switch self {
        case .weekdays: Array(SleepSchedule.days.prefix(5))
        case .everyDay: SleepSchedule.days
        default: [rawValue]
        }
    }
    public var label: String {
        switch self {
        case .weekdays: "Mon–Fri"
        case .everyDay: "Every day"
        default: rawValue.capitalized
        }
    }
}

public enum SleepSchedule {
    public static let days = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
    public static let clearedOverride = "2000-01-01 00:00:00"
    public static func read(_ entities: [String: HAEntity], connected: Bool) -> [ScheduleDay] {
        days.map { key in
            let wake = entities["input_datetime.launch_time_\(key)"], bed = entities["input_datetime.bedtime_\(key)"], alarm = entities["input_boolean.launch_alarm_\(key)"]
            return ScheduleDay(id: key, wake: wake.flatMap { ScheduleTime($0.state) }, bedtime: bed.flatMap { ScheduleTime($0.state) }, enabled: alarm?.isOn == true,
                               ready: connected && wake?.isUnavailable == false && bed?.isUnavailable == false && alarm?.isUnavailable == false && wake.flatMap({ ScheduleTime($0.state) }) != nil && bed.flatMap({ ScheduleTime($0.state) }) != nil && ["on", "off"].contains(alarm?.state ?? ""))
        }
    }
    public static func weekdaysDiffer(_ values: [ScheduleDay]) -> Bool {
        guard let first = values.first else { return true }
        return values.prefix(5).contains { $0.wake != first.wake || $0.bedtime != first.bedtime || $0.enabled != first.enabled }
    }
    public static func groups(_ values: [ScheduleDay], custom: Bool) -> [ScheduleGroup] {
        let keys = custom || weekdaysDiffer(values) ? days.map { [$0] } : [Array(days.prefix(5)), ["saturday"], ["sunday"]]
        return keys.map { keys in ScheduleGroup(id: keys.count == 5 ? "weekdays" : keys[0], name: keys.count == 5 ? "Mon–Fri" : keys[0].capitalized, days: keys.compactMap { key in values.first { $0.id == key } }) }
    }
    public static func command(entities: [String: HAEntity], connected: Bool, days targets: [String], field: ScheduleField, time: ScheduleTime? = nil, enabled: Bool? = nil) throws -> ScheduleWrite {
        guard connected else { throw HAError.protocolError("Home Assistant is offline") }
        guard !targets.isEmpty, Set(targets).count == targets.count, targets.allSatisfy(days.contains) else { throw HAError.protocolError("Invalid schedule days") }
        let prefix = field == .wake ? "input_datetime.launch_time_" : field == .bedtime ? "input_datetime.bedtime_" : "input_boolean.launch_alarm_"
        let ids = targets.map { prefix + $0 }
        guard ids.allSatisfy({ id in
            guard let e = entities[id], !e.isUnavailable else { return false }
            return field == .enabled ? ["on", "off"].contains(e.state) : ScheduleTime(e.state) != nil
        }) else { throw HAError.protocolError("Schedule helpers are unavailable") }
        if field == .enabled {
            guard let enabled else { throw HAError.protocolError("Choose whether the alarm is on") }
            return ScheduleWrite(domain: "input_boolean", service: enabled ? "turn_on" : "turn_off", entities: ids, data: [:])
        }
        guard let time else { throw HAError.protocolError("Choose a valid time") }
        return ScheduleWrite(domain: "input_datetime", service: "set_datetime", entities: ids, data: ["time": .string(time.wire)])
    }
    public static func overrideCommand(entities: [String: HAEntity], connected: Bool, time: ScheduleTime?, now: Date = .now, calendar: Calendar = ClockPreferences.shared.calendar) throws -> ScheduleWrite {
        guard connected, let helper = entities["input_datetime.launch_override"], !helper.isUnavailable, helper["has_date"].bool == true else { throw HAError.protocolError("Tomorrow override is unavailable") }
        var text = clearedOverride
        if let time {
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) else { throw HAError.protocolError("Tomorrow is unavailable") }
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = calendar.timeZone; formatter.dateFormat = "yyyy-MM-dd"
            text = formatter.string(from: tomorrow) + " " + time.wire
        }
        return ScheduleWrite(domain: "input_datetime", service: "set_datetime", entities: ["input_datetime.launch_override"], data: ["datetime": .string(text)])
    }
    /// Bedtime is before the named wake, including after-midnight targets and calendar DST transitions.
    public static func bedAt(wake: Date, bedtime: ScheduleTime, calendar: Calendar = ClockPreferences.shared.calendar) -> Date? {
        guard var date = calendar.date(bySettingHour: bedtime.hour, minute: bedtime.minute, second: bedtime.second, of: wake, matchingPolicy: .nextTimePreservingSmallerComponents, repeatedTimePolicy: .first) else { return nil }
        if date >= wake {
            guard let prior = calendar.date(byAdding: .day, value: -1, to: wake), let before = calendar.date(bySettingHour: bedtime.hour, minute: bedtime.minute, second: bedtime.second, of: prior, matchingPolicy: .nextTimePreservingSmallerComponents, repeatedTimePolicy: .first) else { return nil }
            date = before
        }
        return date
    }
    public static func opportunity(wake: Date, bedtime: ScheduleTime, calendar: Calendar = ClockPreferences.shared.calendar) -> String {
        guard let bed = bedAt(wake: wake, bedtime: bedtime, calendar: calendar) else { return "" }
        let minutes = max(0, Int((wake.timeIntervalSince(bed) / 60).rounded()))
        return "\(minutes / 60)h" + (minutes % 60 == 0 ? "" : " \(minutes % 60)m")
    }
}

extension HAClient {
    /// One helper-only write, followed by a read to confirm. Never changes tomorrow's override or starts a routine.
    @discardableResult public func setSleepSchedule(days: ScheduleDays, field: ScheduleField, time: ScheduleTime? = nil, enabled: Bool? = nil) async throws -> ScheduleWrite {
        let before = try await states()
        let entities = Dictionary(before.map { ($0.entityID, $0) }, uniquingKeysWith: { $1 })
        let command = try SleepSchedule.command(entities: entities, connected: true, days: days.days, field: field, time: time, enabled: enabled)
        try await call(command.domain, command.service, entities: command.entities, data: command.data)
        let after: [HAEntity]
        do { after = try await states() }
        catch { throw HAError.protocolError("Schedule request sent, but confirmation could not be read. Check Schedule before retrying.") }
        let confirmed = Dictionary(after.map { ($0.entityID, $0) }, uniquingKeysWith: { $1 })
        guard command.isConfirmed(by: confirmed) else {
            throw HAError.protocolError("Schedule request sent, but the house has not confirmed every day. Check Schedule before retrying.")
        }
        return command
    }
}
