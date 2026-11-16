import Foundation
import Observation

public enum ClockMode: String, Codable, Sendable, CaseIterable {
    case system, twelve = "12h", twentyFour = "24h", both
}

public enum HouseClock {
    public static let helperID = "input_select.time_format"
    public static func command(_ mode: ClockMode, entities: [String: HAEntity], connected: Bool) throws -> ScheduleWrite {
        guard connected, mode != .system, let helper = entities[helperID], !helper.isUnavailable,
              ["12h", "24h", "both"].contains(helper.state), helper["options"].array.compactMap(\.string).contains(mode.rawValue) else {
            throw HAError.protocolError("House time format is unavailable")
        }
        return ScheduleWrite(domain: "input_select", service: "select_option", entities: [helperID], data: ["option": .string(mode.rawValue)])
    }
}

public enum ClockOverride: String, Codable, Sendable, CaseIterable, Identifiable {
    case house, system, twelve = "12h", twentyFour = "24h", both
    public var id: String { rawValue }
    public var label: String {
        switch self { case .house: "Follow house (default)"; case .system: "System"; case .twelve: "12-hour"; case .twentyFour: "24-hour"; case .both: "Both" }
    }
    public static func resolve(_ override: Self, house: String?, reachable: Bool) -> ClockMode {
        if override != .house { return ClockMode(rawValue: override.rawValue) ?? .twelve }
        guard reachable, let house, ["12h", "24h", "both"].contains(house) else { return .twelve }
        return ClockMode(rawValue: house) ?? .twelve
    }
}

public struct ClockParts: Sendable, Equatable {
    public let primary: String
    public let secondary: String?
    public var text: String { primary + (secondary.map { " (\($0))" } ?? "") }
}

/// App-group storage is local to this device, shared with its widgets; no wallhub schema field.
/// Observation is driven by a locked revision; Foundation UserDefaults supplies cross-process values.
@Observable public final class ClockPreferences: @unchecked Sendable {
    public static let shared = ClockPreferences()
    private let lock = NSRecursiveLock()
    private var revision = 0
    @ObservationIgnored private var changeHandler: (@Sendable () -> Void)?
    private init() {}
    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    public var deviceOverride: ClockOverride { locked { _ = revision; return ClockOverride(rawValue: SharedContainer.defaults.string(forKey: "clock.override.v1") ?? "house") ?? .house } }
    public var mode: ClockMode {
        locked {
            _ = revision
            let defaults = SharedContainer.defaults
            return ClockOverride.resolve(deviceOverride, house: defaults.string(forKey: "clock.house.format.v1"),
                                         reachable: defaults.bool(forKey: "clock.house.online.v1"))
        }
    }
    public var timeZone: TimeZone {
        locked {
            _ = revision
            return TimeZone(identifier: SharedContainer.defaults.string(forKey: "clock.house.zone.v1") ?? "America/New_York") ?? TimeZone(identifier: "America/New_York")!
        }
    }
    public var calendar: Calendar { var value = Calendar(identifier: .gregorian); value.timeZone = timeZone; return value }
    public func installChangeHandler(_ handler: @escaping @Sendable () -> Void) { locked { changeHandler = handler } }
    public func setOverride(_ value: ClockOverride) {
        let callback: (@Sendable () -> Void)? = locked {
            guard deviceOverride != value else { return nil }
            SharedContainer.defaults.set(value.rawValue, forKey: "clock.override.v1"); revision += 1
            return changeHandler
        }
        callback?()
    }
    public func observeHouse(_ value: String?, reachable: Bool, now: Date = .now) {
        let callback: (@Sendable () -> Void)? = locked {
            let old = mode
            let defaults = SharedContainer.defaults
            defaults.set(value, forKey: "clock.house.format.v1")
            defaults.set(reachable, forKey: "clock.house.online.v1")
            defaults.set(now.timeIntervalSince1970, forKey: "clock.house.seen.v1")
            if old != mode { revision += 1; return changeHandler }
            return nil
        }
        callback?()
    }
    public func observeTimeZone(_ identifier: String?) {
        guard let identifier, TimeZone(identifier: identifier) != nil else { return }
        let callback: (@Sendable () -> Void)? = locked {
            guard timeZone.identifier != identifier else { return nil }
            SharedContainer.defaults.set(identifier, forKey: "clock.house.zone.v1"); revision += 1; return changeHandler
        }
        callback?()
    }
    public static func parts(_ date: Date, mode: ClockMode? = nil, seconds: Bool = false, zone: TimeZone? = nil) -> ClockParts {
        let mode = mode ?? shared.mode
        let formatter = DateFormatter()
        formatter.timeZone = zone ?? shared.timeZone
        if mode == .system {
            formatter.locale = .autoupdatingCurrent; formatter.timeStyle = seconds ? .medium : .short
            return ClockParts(primary: formatter.string(from: date), secondary: nil)
        }
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = seconds ? "h:mm:ss a" : "h:mm a"
        let twelve = formatter.string(from: date)
        formatter.dateFormat = seconds ? "HH:mm:ss" : "HH:mm"
        let twentyFour = formatter.string(from: date)
        return ClockParts(primary: mode == .twelve ? twelve : twentyFour, secondary: mode == .both ? twelve : nil)
    }
    public static func parts(hour: Int, minute: Int, mode: ClockMode? = nil) -> ClockParts {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute))!
        return parts(date, mode: mode, zone: calendar.timeZone)
    }
    public static func time(_ date: Date, seconds: Bool = false) -> String { parts(date, seconds: seconds).text }
    public static func helperTime(_ raw: String) -> String {
        guard let time = ScheduleTime(raw) else { return raw }
        return parts(hour: time.hour, minute: time.minute).text
    }
    /// Display-only conversion for clock-bearing human summaries. Never use on payloads or elapsed timers.
    public static func inline(_ text: String, mode: ClockMode? = nil) -> String {
        let pattern = #"(?<![\p{L}\p{N}_:/])(\d{1,2}):([0-5]\d)(?::([0-5]\d))?(?:[ \t]*([AP]M))?(?:[ \t]*\(\d{1,2}:[0-5]\d(?::[0-5]\d)?[ \t]+[AP]M\))?(?![\p{L}\p{N}_:/])"#
        let regex = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var result = text
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result), let source = Range(match.range, in: text) else { continue }
            let prefix = text[..<source.lowerBound]
            if prefix.hasSuffix("T-") || prefix.hasSuffix("T+") || prefix.hasSuffix("T−") { continue }
            func group(_ n: Int) -> String? { Range(match.range(at: n), in: text).map { String(text[$0]) } }
            guard var hour = group(1).flatMap(Int.init), let minute = group(2).flatMap(Int.init) else { continue }
            if let period = group(4) {
                guard (1...12).contains(hour) else { continue }
                hour = hour % 12 + (period.uppercased() == "PM" ? 12 : 0)
            }
            guard (0...23).contains(hour) else { continue }
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            guard let date = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute, second: group(3).flatMap(Int.init) ?? 0)) else { continue }
            result.replaceSubrange(range, with: parts(date, mode: mode, seconds: group(3) != nil, zone: calendar.timeZone).text)
        }
        return result
    }
}

/// Finite refresh for widgets/intent dialogs while the main app is suspended. Concurrent widgets share one GET.
public actor HouseClockRefresh {
    public static let shared = HouseClockRefresh()
    private var running: Task<Void, Never>?
    public func refresh() async {
        guard ClockPreferences.shared.deviceOverride == .house else { return }
        if let running { await running.value; return }
        let defaults = SharedContainer.defaults
        let age = Date.now.timeIntervalSince1970 - defaults.double(forKey: "clock.house.seen.v1")
        if defaults.bool(forKey: "clock.house.online.v1"), (0..<60).contains(age) { return }
        let task = Task {
            do {
                let client = try HAClient.fromKeychain()
                let helper = try await client.state(HouseClock.helperID)
                ClockPreferences.shared.observeHouse(helper?.state, reachable: helper?.isUnavailable == false)
            } catch { ClockPreferences.shared.observeHouse(nil, reachable: false) }
        }
        running = task
        await task.value
        running = nil
    }
}
