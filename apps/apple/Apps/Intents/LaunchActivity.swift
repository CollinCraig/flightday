#if canImport(ActivityKit) && os(iOS)
import ActivityKit
import Foundation

/// Live Activity for the tracked mission: T-minus on the Lock Screen and in the Dynamic Island, T+ once it flies.
struct LaunchActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var net: Date
        var status: String
        var statusName: String
        var live: Bool
        var precise: Bool
        /// "look SSE" when the launch is visible from home.
        var look: String?
    }
    var launchID: String
    var rocket: String
    var mission: String
    var provider: String
    var pad: String
}

/// Live Activity while the house sleeps: counts down to the launch alarm.
struct WakeActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Liftoff: the scheduled wake time, or the new one after a snooze.
        var wake: Date
        var sound: String
        /// nil while the house sleeps; "countdown" once the launch sequence runs; "snoozed" after Snooze.
        /// Snooze and Scrub buttons show in the last two.
        var phase: String? = nil
    }
}

/// Live Activity for the first part of the morning: weather, the first thing on the calendar, what is due, the next launch.
struct BriefingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var temperature: Int?
        var condition: String
        var symbol: String
        var high: Int?
        var low: Int?
        var rainChance: Int?
        var firstTitle: String?
        var firstAt: Date?
        var dueTitle: String?
        var dueCount: Int
        var launch: String?
        var launchAt: Date?
    }
}
#endif
