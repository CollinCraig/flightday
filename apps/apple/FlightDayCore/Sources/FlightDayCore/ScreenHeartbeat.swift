import Foundation

/// Input is recorded only from actual UI gestures while active. Navigation and deep links are not input evidence.
public struct ScreenHeartbeat: Sendable {
    public private(set) var foreground: Bool?
    private var lastInput: Date?
    public init() {}
    public mutating func setForeground(_ active: Bool) {
        if foreground != active { lastInput = nil }
        foreground = active
    }
    public mutating func input(at date: Date = .now) { if foreground == true { lastInput = date } }
    public func payload(state: String, appVersion: String, now: Date = .now) -> JSONValue {
        var result: [String: JSONValue] = ["type": "flightday/screen/heartbeat", "state": .string(state), "app_version": .string(appVersion), "contract": 3]
        if let foreground {
            result["foreground"] = .bool(foreground)
            if foreground, let lastInput, lastInput <= now { result["last_input_s"] = .number(min(86400, floor(now.timeIntervalSince(lastInput)))) }
            else { result["last_input_s"] = .null }
        }
        return .object(result)
    }
}
