import Foundation
import Observation

/// One device, no household transport. Calendar and Space remain their existing app services.
@MainActor @Observable public final class LocalProvider {
    public struct AlarmRequest: Equatable, Sendable {
        public let identifier: String
        public let weekday: Int
        public let hour: Int
        public let minute: Int
    }
    public struct Place: Codable, Equatable, Sendable {
        public var name: String
        public var point: GeoPoint
        public init(name: String, point: GeoPoint) { self.name = name; self.point = point }
    }
    public static let enabledKey = "flightday.standalone.enabled"
    public static let alarmPrefix = "flightday.local."
    public private(set) var schedule: OnboardingDeviceSchedule
    public private(set) var place: Place?
    public private(set) var weather: Weather?
    public private(set) var weatherAt: Date?
    public private(set) var error: String?
    public private(set) var alarmDelivery = "Allow alarms to hear the alarm when Flight Day is closed."
    private let defaults: UserDefaults
    private let weatherFetch: @Sendable (GeoPoint) async throws -> Weather
    public init(defaults: UserDefaults = .standard, weatherFetch: @escaping @Sendable (GeoPoint) async throws -> Weather = { point in
        try await SpaceAPI.weather(at: point, cacheKey: "local-weather-\(point.latitude)-\(point.longitude)")
    }) {
        self.defaults = defaults; self.weatherFetch = weatherFetch
        schedule = OnboardingDeviceSchedule.load(defaults: defaults) ?? OnboardingDeviceSchedule(minutes: [420, 510, 510], enabled: [false, false, false])
        if let data = defaults.data(forKey: "flightday.local.place"), let value = try? JSONDecoder().decode(Place.self, from: data), Self.valid(value.point) { place = value }
    }
    public static func mayActivate(optedIn: Bool, hasConnection: Bool, connectionItemAbsent: Bool, demo: Bool) -> Bool {
        optedIn && !hasConnection && connectionItemAbsent && !demo
    }
    public static func valid(_ point: GeoPoint) -> Bool {
        point.latitude.isFinite && point.longitude.isFinite && (-90...90).contains(point.latitude) && (-180...180).contains(point.longitude)
    }
    @discardableResult public func save(_ value: OnboardingDeviceSchedule) -> Bool {
        guard value.save(defaults: defaults) else { error = "Couldn't save these wake times"; return false }
        if value != schedule {
            defaults.removeObject(forKey: "flightday.local.snooze.at")
            defaults.removeObject(forKey: "flightday.local.dismissed")
            defaults.removeObject(forKey: StandaloneAlarmPlan.exceptionKey)
            defaults.removeObject(forKey: StandaloneAlarmPlan.exceptionZoneKey)
            defaults.removeObject(forKey: StandaloneAlarmPlan.exceptionDelayKey)
            defaults.removeObject(forKey: StandaloneAlarmPlan.coverKey)
        }
        schedule = value; error = nil
        NotificationCenter.default.post(name: .flightDayLocalScheduleChanged, object: nil)
        return true
    }
    public func setPlace(_ value: Place) async {
        guard Self.valid(value.point), let data = try? JSONEncoder().encode(value) else { error = "Choose a city for weather"; return }
        place = value; defaults.set(data, forKey: "flightday.local.place")
        weather = nil; weatherAt = nil
        await refreshWeather()
    }
    public func refreshWeather() async {
        guard let place else { return }
        do {
            let result = try await weatherFetch(place.point)
            guard self.place == place else { return }
            guard result.temperature.isFinite else { error = "Weather couldn't update. Try again."; return }
            weather = result; weatherAt = .now; error = nil
        } catch {
            guard self.place == place else { return }
            self.error = "Weather couldn't update. Try again."
        }
    }
    public func setAlarmDelivery(_ text: String) { alarmDelivery = text }
    /// Seven repeating requests survive app termination and follow the device's local timezone.
    public static func requests(for schedule: OnboardingDeviceSchedule) -> [AlarmRequest] {
        guard schedule.minutes.count == 3, schedule.enabled.count == 3,
              schedule.minutes.allSatisfy({ (0..<1440).contains($0) }) else { return [] }
        return (1...7).compactMap { weekday in
            let group = weekday == 1 ? 2 : weekday == 7 ? 1 : 0
            guard schedule.enabled[group] else { return nil }
            return AlarmRequest(identifier: alarmPrefix + String(weekday), weekday: weekday, hour: schedule.minutes[group] / 60, minute: schedule.minutes[group] % 60)
        }
    }
}

public extension Notification.Name {
    static let flightDayLocalScheduleChanged = Notification.Name("flightday.local.schedule.changed")
    static let flightDayLocalAlarmOpened = Notification.Name("flightday.local.alarm.opened")
    static let flightDayLocalAlarmDismissed = Notification.Name("flightday.local.alarm.dismissed")
}
