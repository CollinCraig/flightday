import Foundation

/// Device-only handoff from onboarding to the existing local alarm safety net.
/// FE-A12 extends delivery; no HA connection, house roles or shared credentials live here.
public struct OnboardingDeviceSchedule: Codable, Sendable, Equatable {
    public var minutes: [Int]
    public var enabled: [Bool]
    public init(minutes: [Int], enabled: [Bool]) { self.minutes = minutes; self.enabled = enabled }
    public static let key = "flightday.device.schedule.v1"
    public static func load(defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: key), let value = try? JSONDecoder().decode(Self.self, from: data), value.valid else { return nil }
        return value
    }
    private var valid: Bool { minutes.count == 3 && enabled.count == 3 && minutes.allSatisfy { (0..<1440).contains($0) } }
    public func save(defaults: UserDefaults = .standard) -> Bool {
        guard valid, let data = try? JSONEncoder().encode(self) else { return false }
        defaults.set(data, forKey: Self.key); return true
    }
    public func next(after now: Date = .now, calendar: Calendar = .current) -> Date? {
        guard valid else { return nil }
        for offset in 0...7 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            let weekday = calendar.component(.weekday, from: date)
            let group = weekday == 1 ? 2 : weekday == 7 ? 1 : 0
            if enabled[group], let result = calendar.date(bySettingHour: minutes[group] / 60, minute: minutes[group] % 60, second: 0, of: date), result > now { return result }
        }
        return nil
    }
    public func alarm(after now: Date = .now, calendar: Calendar = .current) -> AlarmState {
        guard let date = next(after: now, calendar: calendar) else { return AlarmState(enabled: false) }
        return AlarmState(hour: calendar.component(.hour, from: date), minute: calendar.component(.minute, from: date), enabled: true, date: date)
    }
}
