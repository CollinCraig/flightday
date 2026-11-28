import Foundation

/// Stable ownership permits recovery from a lost journal without touching other alarm types.
public enum StandaloneAlarmPlan {
    public enum Route: Equatable { case alarmKit, notifications, needsPermission }
    public static func route(available: Bool, authorized: Bool, denied: Bool) -> Route {
        if !available || denied { return .notifications }
        return authorized ? .alarmKit : .needsPermission
    }
    public static func id(_ weekday: Int) -> UUID {
        precondition((1...8).contains(weekday))
        return UUID(uuidString: "F11D0000-0000-4000-8000-00000000000\(weekday)")!
    }
    public enum TodayChange: Equatable { case skip, delay(Date) }
    public static func todayChange(target: Date, delay: TimeInterval?, now: Date = .now, calendar: Calendar = .current) -> TodayChange? {
        guard target > now, calendar.isDate(target, inSameDayAs: now) else { return nil }
        guard let delay else { return .skip }
        let at = target.addingTimeInterval(delay)
        guard delay.isFinite, delay > 0, delay <= 43200, calendar.isDate(target, inSameDayAs: at) else { return nil }
        return .delay(at)
    }
    public static let exceptionKey = "flightday.local.exception.target"
    public static let exceptionDelayKey = "flightday.local.exception.delay"
    public static let exceptionZoneKey = "flightday.local.exception.zone"
    public static let coverKey = "flightday.local.exception.coverWeeks"
    public static let coverSteps = [8, 4, 2, 1]
    public static func coverWeeks(defaults: UserDefaults = .standard) -> Int {
        let saved = defaults.integer(forKey: coverKey)
        return coverSteps.contains(saved) ? saved : 1 // legacy journals retain their actual one-week cover
    }
    public static func coverID(weekday: Int, week: Int) -> UUID {
        precondition((1...7).contains(weekday) && (1...8).contains(week))
        if week == 1 { return id(weekday) }
        return UUID(uuidString: "F11D0000-0000-4000-8001-" + String(format: "%012d", weekday * 100 + week))!
    }
    public static func coverMessage(target: Date, weeks: Int, delayed: Bool, calendar: Calendar = .current) -> String {
        guard weeks > 1 else { return (delayed ? "Today’s wake is delayed. " : "Today’s wake is skipped. ") + exceptionWarning }
        let weekday = calendar.weekdaySymbols[calendar.component(.weekday, from: target) - 1]
        return (delayed ? "Delay today. " : "Skip today. ") + "Your \(weekday) wake stays set for the next \(weeks) weeks. Open Flight Day once after today and before that cover ends to keep it going. If you change time zones, reopen Flight Day to update the wake time."
    }
    public static let exceptionConfirmation = "Skip or delay today. Flight Day will set up to 8 weeks of this weekday’s wakes, subject to alarm space. Check the cover shown after the change. Open Flight Day again after today and within that time to keep weekly wakes going. If you change time zones, reopen Flight Day to update the wake time."
    /// Only the documented capacity error reduces cover; other failures remain visible.
    @MainActor public static func withCoverFallback(initial: Int, isLimit: (Error) -> Bool, apply: (Int) async throws -> Void) async throws -> Int {
        var weeks = coverSteps.contains(initial) ? initial : 1
        while true {
            do { try await apply(weeks); return weeks }
            catch {
                guard isLimit(error), let index = coverSteps.firstIndex(of: weeks), index + 1 < coverSteps.count else { throw error }
                weeks = coverSteps[index + 1]
            }
        }
    }
    public static let exceptionWarning = "Skip or delay today needs Flight Day opened again after today and before next week's wake. Only next week's wake is armed for this weekday until then; later weeks will not ring. If you change time zones, reopen Flight Day to update the wake time."
    /// Keep the exception's civil date when travelling. Legacy journals have no zone metadata.
    public static func localException(_ target: Date?, zone: String?, calendar: Calendar = .current) -> Date? {
        guard let target, let zone, let originalZone = TimeZone(identifier: zone) else { return target }
        var original = calendar; original.timeZone = originalZone
        return calendar.date(from: original.dateComponents([.year, .month, .day, .hour, .minute, .second], from: target))
    }
    /// Ordinary post-ring snoozes measure elapsed time; only a day-delay follows travel.
    public static func pendingSnooze(defaults: UserDefaults = .standard, calendar: Calendar = .current) -> Date? {
        let date = defaults.object(forKey: "flightday.local.snooze.at") as? Date
        guard let date, date == defaults.object(forKey: exceptionDelayKey) as? Date else { return date }
        return localException(date, zone: defaults.string(forKey: exceptionZoneKey), calendar: calendar)
    }
    public static func pendingDismissal(defaults: UserDefaults = .standard, calendar: Calendar = .current) -> Date? {
        let date = defaults.object(forKey: "flightday.local.dismissed") as? Date
        guard let date, date == defaults.object(forKey: exceptionKey) as? Date else { return date }
        return localException(date, zone: defaults.string(forKey: exceptionZoneKey), calendar: calendar)
    }
    /// While today's occurrence is suppressed, keep next week's occurrence armed even if closed.
    /// On a later launch weekly recurrence can resume safely without reintroducing today's wake.
    public static func deferredRecurrence(target: Date?, weekday: Int, hour: Int? = nil, minute: Int? = nil, week: Int = 1, now: Date = .now, calendar: Calendar = .current) -> Date? {
        guard let target, calendar.isDate(target, inSameDayAs: now),
              calendar.component(.weekday, from: target) == weekday else { return nil }
        guard let day = calendar.date(byAdding: .day, value: 7 * week, to: calendar.startOfDay(for: target)) else { return nil }
        // Match the saved wall-clock time anew; adding seven days to a DST-adjusted
        // occurrence could otherwise carry 03:00 forward instead of the saved 02:30.
        return calendar.nextDate(after: day.addingTimeInterval(-1), matching: DateComponents(hour: hour ?? calendar.component(.hour, from: target), minute: minute ?? calendar.component(.minute, from: target)), matchingPolicy: .nextTime, repeatedTimePolicy: .first)
    }
    public enum Entry: Equatable {
        case weekly(weekday: Int, hour: Int, minute: Int)
        case fixed(Date)
    }
    @MainActor public static func entries(schedule: OnboardingDeviceSchedule, exception: Date?, snooze: Date?, exceptionZone: String? = nil, snoozeIsException: Bool = true, coverWeeks: Int = 8, now: Date = .now, calendar: Calendar = .current) -> [UUID: Entry] {
        let exception = localException(exception, zone: exceptionZone, calendar: calendar)
        var result: [UUID: Entry] = [:]
        for request in LocalProvider.requests(for: schedule) {
            if deferredRecurrence(target: exception, weekday: request.weekday, now: now, calendar: calendar) != nil {
                for week in 1...max(1, min(8, coverWeeks)) {
                    if let date = deferredRecurrence(target: exception, weekday: request.weekday, hour: request.hour, minute: request.minute, week: week, now: now, calendar: calendar) {
                        result[coverID(weekday: request.weekday, week: week)] = .fixed(date)
                    }
                }
            } else {
                result[id(request.weekday)] = .weekly(weekday: request.weekday, hour: request.hour, minute: request.minute)
            }
        }
        let delayed = snoozeIsException && exception != nil && calendar.isDate(exception!, inSameDayAs: now)
        let replacement = delayed ? localException(snooze, zone: exceptionZone, calendar: calendar) : snooze
        if !result.isEmpty, let replacement, replacement > now { result[id(8)] = .fixed(replacement) }
        return result
    }
    public static let ownedIDs = Set((1...8).map(id) + (1...7).flatMap { day in (2...8).map { coverID(weekday: day, week: $0) } })
    public struct Reconciliation: Equatable {
        public let cancel: Set<UUID>
        public let create: Set<UUID>
        public init(existing: Set<UUID>, desired: Set<UUID>, changed: Set<UUID>) {
            cancel = existing.intersection(StandaloneAlarmPlan.ownedIDs).subtracting(desired).union(existing.intersection(changed))
            create = desired.subtracting(existing).union(desired.intersection(changed))
        }
    }
}
