import Foundation
import FlightDayCore
#if os(iOS) || os(watchOS)
import UserNotifications
#endif

public enum ScreenAlarmNotifications {
    /// No permission prompt on an incoming event. Setup owns notification authorization.
    public static func handle(_ event: WallEvent, screenID: String) async {
        #if os(iOS) || os(watchOS)
        guard event.contract == 3 else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["launch-alarm", "launch-alarm-snoozed"])
        let identifier = "flightday-screen-alarm"
        switch event.action {
        case .launchSequence(let at):
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            guard event.targets(screenID), event.playsAudio(on: screenID),
                  ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1" else { return }
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional else { return }
            let content = FlightDaySound.notificationContent()
            content.title = "Launch time"; content.body = "Good morning. Your day is ready."
            content.interruptionLevel = .timeSensitive
            content.categoryIdentifier = "launch-alarm"
            content.userInfo = ["url": "omarchywall://sequence"]
            let remaining = DemoHouse.enabled ? at.timeIntervalSince(DemoHouse.now) : at.timeIntervalSinceNow
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, remaining), repeats: false)
            try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
        case .snooze, .scrub, .up, .goodnight, .wakeDelayed, .wakeCancelled:
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
        default: break
        }
        #endif
    }
}
