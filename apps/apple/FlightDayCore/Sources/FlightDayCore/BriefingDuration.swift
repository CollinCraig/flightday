import Foundation

public enum BriefingDuration: String, CaseIterable, Identifiable, Sendable {
    case one = "1", two = "2", three = "3", noon
    public var id: String { rawValue }
    public var label: String { self == .noon ? "Until noon" : "\(rawValue) h" }
    public func end(wake: Date, calendar: Calendar = ClockPreferences.shared.calendar) -> Date {
        if self == .noon { return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: wake) ?? wake }
        return wake.addingTimeInterval(Double(rawValue)! * 3600)
    }
    /// Wake briefings retain their wake-anchored deadline; a manually opened briefing uses the same shared duration.
    public func expiry(wakeDeadline: Date?, openedAt: Date, calendar: Calendar = ClockPreferences.shared.calendar) -> Date {
        wakeDeadline ?? end(wake: openedAt, calendar: calendar)
    }
}
