import Foundation

public struct GoodnightRecord: Sendable, Identifiable, Equatable {
    public let id: String // Local wake date, not the date of the night before.
    public let actual: Date
    public let target: ScheduleTime?
    public let deltaMinutes: Int?
    public var text: String {
        let prefix = "Goodnight \(ClockPreferences.time(actual))"
        guard let target, let deltaMinutes else { return prefix + " · target not recorded" }
        return prefix + " · target \(target.label) · " + (deltaMinutes == 0 ? "on target" : "\(abs(deltaMinutes)) min \(deltaMinutes > 0 ? "late" : "early")")
    }
}

public enum GoodnightHistory {
    static func stamp(_ row: JSONValue) -> Date? { row["last_changed"].date ?? row["last_updated"].date }
    static func value(_ row: JSONValue) -> String? { row["state"].string }
    public static func historicalTime(id: String, at: Date, rows: [JSONValue], current: [String: HAEntity]) -> ScheduleTime? {
        if let last = rows.filter({ $0["entity_id"].string == id && stamp($0).map { $0 <= at } == true }).sorted(by: { stamp($0)! < stamp($1)! }).last {
            // An unavailable state is authoritative too; do not reach through it for an old target.
            return value(last).flatMap(ScheduleTime.init)
        }
        guard let helper = current[id], let changed = helper.lastChanged, changed <= at else { return nil }
        return ScheduleTime(helper.state)
    }
    public static func records(rows: [JSONValue], current: [String: HAEntity], mornings: [WakeMorning], now: Date = .now, calendar: Calendar = ClockPreferences.shared.calendar) -> [GoodnightRecord] {
        let script = rows.filter { $0["entity_id"].string == "script.goodnight" && stamp($0) != nil }.sorted { stamp($0)! < stamp($1)! }
        var previous: String?, starts: [Date] = []
        for row in script {
            let state = value(row)
            if previous == "off", state == "on", let at = stamp(row), at <= now { starts.append(at) }
            previous = state
        }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = calendar.timeZone; formatter.dateFormat = "yyyy-MM-dd"
        let local = DateFormatter(); local.locale = formatter.locale; local.timeZone = calendar.timeZone; local.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var result: [String: GoodnightRecord] = [:]
        for actual in starts {
            // Recorded liftoff wins over the weekly plan (including one-shot/advanced mornings).
            let recorded = mornings.compactMap { morning -> Date? in
                guard let time = ScheduleTime(morning.liftoff) else { return nil }
                return local.date(from: String(morning.id.prefix(10)) + " " + time.wire)
            }.filter { $0 > actual && $0.timeIntervalSince(actual) <= 86400 }.min()
            var wake = recorded
            if wake == nil {
                for offset in 0...1 {
                    guard let day = calendar.date(byAdding: .day, value: offset, to: actual) else { continue }
                    let name = HAClient.weekdays[calendar.component(.weekday, from: day) - 1]
                    guard let time = historicalTime(id: "input_datetime.launch_time_\(name)", at: actual, rows: rows, current: current),
                          let date = calendar.date(bySettingHour: time.hour, minute: time.minute, second: time.second, of: day), date > actual else { continue }
                    wake = date; break
                }
            }
            // With no recorded wake target, retain the action without inventing a comparison.
            let keyDate = wake ?? (calendar.component(.hour, from: actual) >= 12 ? calendar.date(byAdding: .day, value: 1, to: actual)! : actual)
            let id = formatter.string(from: keyDate)
            let name = HAClient.weekdays[calendar.component(.weekday, from: keyDate) - 1]
            let target = wake == nil ? nil : historicalTime(id: "input_datetime.bedtime_\(name)", at: actual, rows: rows, current: current)
            let bed = wake.flatMap { w in target.flatMap { SleepSchedule.bedAt(wake: w, bedtime: $0, calendar: calendar) } }
            result[id] = GoodnightRecord(id: id, actual: actual, target: target, deltaMinutes: bed.map { Int((actual.timeIntervalSince($0) / 60).rounded()) })
        }
        return Array(result.values.sorted { $0.id > $1.id }.prefix(7))
    }
}

extension HAClient {
    public func sleepScheduleHistory(now: Date = .now) async throws -> [JSONValue] {
        let ids = ["script.goodnight", "input_text.launch_last"] + SleepSchedule.days.flatMap { ["input_datetime.bedtime_\($0)", "input_datetime.launch_time_\($0)"] }
        let start = ClockPreferences.shared.calendar.date(byAdding: .day, value: -8, to: now)!
        let data = try await send("history/period/\(ISO.string(start))?filter_entity_id=\(ids.joined(separator: ","))&no_attributes")
        return try JSONValue.parse(data).array.flatMap(\.array)
    }
}
