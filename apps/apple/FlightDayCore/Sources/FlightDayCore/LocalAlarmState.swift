import Foundation

/// Bounded recovery around liftoff; old notifications never replay an alarm days later.
public enum LocalAlarmState {
    public static func showsBriefing(preview: Bool, snoozed: Bool = false, target: Date, now: Date = .now) -> Bool {
        !preview && !snoozed && target <= now
    }
    public static func currentOpen(_ at: Date, now: Date = .now) -> Bool {
        at.timeIntervalSince(now) <= 5 && now.timeIntervalSince(at) <= 300
    }
    public static func sameAlarm(_ a: Date, _ b: Date, calendar: Calendar = .current) -> Bool {
        calendar.isDate(a, equalTo: b, toGranularity: .minute)
    }
    public static func candidate(schedule: OnboardingDeviceSchedule, snooze: Date? = nil, dismissed: Date? = nil,
                                 now: Date = .now, calendar: Calendar = .current) -> Date? {
        let scheduled = schedule.next(after: now.addingTimeInterval(-61), calendar: calendar)
        return [scheduled, snooze].compactMap { $0 }.filter { at in
            abs(at.timeIntervalSince(now)) <= 60 && !(dismissed.map { sameAlarm($0, at, calendar: calendar) } ?? false)
        }.min()
    }
}
