import Foundation
#if os(iOS) || os(watchOS) || os(macOS)
import UserNotifications
#endif

/// The brand cue belongs to alarms and notifications, never application startup.
public enum FlightDaySound {
    public static let filename = "flightday-sting.caf"
    static var resourceBundle: Bundle { .module }
    static var cueURL: URL? { Bundle.module.url(forResource: "flightday-sting", withExtension: "caf") }
    #if os(iOS) || os(watchOS) || os(macOS)
    public static func notificationContent(bundle: Bundle = .main) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        // The OS also falls back to its default alert if a named sound cannot be decoded.
        #if os(watchOS)
        content.sound = .default
        #else
        content.sound = bundle.url(forResource: "flightday-sting", withExtension: "caf") == nil
            ? .default : UNNotificationSound(named: UNNotificationSoundName(rawValue: filename))
        #endif
        return content
    }
    #endif
}

/// One opening cue at T-0. A late-opened briefing must not replay the cue.
struct AlarmOpeningCue {
    private(set) var played = false
    mutating func take(seconds: Double, allowed: Bool) -> Bool {
        guard allowed, !played, seconds >= 0, seconds < 1 else { return false }
        played = true
        return true
    }
}
