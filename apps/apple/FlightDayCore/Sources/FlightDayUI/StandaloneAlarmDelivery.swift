import Foundation
import FlightDayCore
#if os(iOS)
import UserNotifications
#endif

/// The existing notification safety net, with seven device-local recurring requests.
@MainActor public enum StandaloneAlarmDelivery {
    public private(set) static var foregroundSoundActive = false
    public static func setForegroundSoundActive(_ value: Bool) { foregroundSoundActive = value }
    private static var allowed: Bool {
        AppModel.shared.config.ha == nil && Keychain.allowsFirstRun && UserDefaults.standard.bool(forKey: LocalProvider.enabledKey) && !DemoHouse.enabled
    }
    public static func schedule(_ schedule: OnboardingDeviceSchedule, isolated: Bool = false) async -> String {
        #if os(iOS)
        if isolated { return "Allow notifications to hear the alarm when Flight Day is closed." }
        guard allowed else { return "Home Assistant is connected." }
        let center = UNUserNotificationCenter.current()
        let weekly = (1...7).map { LocalProvider.alarmPrefix + String($0) }
        center.removePendingNotificationRequests(withIdentifiers: weekly + ["launch-alarm"])
        if LocalProvider.requests(for: schedule).isEmpty { return "Alarm off · wake times are saved on this device." }
        let settings = await center.notificationSettings()
        guard allowed else { await clear(); return "Home Assistant is connected." }
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            return "Notifications are off. Allow them to hear the alarm when Flight Day is closed."
        }
        do {
            for alarm in LocalProvider.requests(for: schedule) {
                guard allowed else { await clear(); return "Home Assistant is connected." }
                let content = FlightDaySound.notificationContent()
                content.title = "Launch time"; content.body = "Good morning. Your day is ready."
                content.interruptionLevel = .timeSensitive
                content.categoryIdentifier = "launch-alarm"
                content.userInfo = ["standalone": true, "url": "flightday://local-alarm"]
                let components = DateComponents(hour: alarm.hour, minute: alarm.minute, weekday: alarm.weekday)
                let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
                try await center.add(UNNotificationRequest(identifier: alarm.identifier, content: content, trigger: trigger))
            }
        } catch {
            center.removePendingNotificationRequests(withIdentifiers: LocalProvider.requests(for: schedule).map(\.identifier))
            return "Couldn't schedule the alarm. Check notifications and try again."
        }
        if settings.authorizationStatus == .provisional || settings.soundSetting != .enabled {
            return "Notifications are quiet. Enable sounds in Settings."
        }
        return "Scheduled on this device · notification sound follows Silent Mode and Focus."
        #else
        return "Keep Flight Day open for the alarm on this device."
        #endif
    }
    public static func clear() async {
        UserDefaults.standard.removeObject(forKey: "flightday.local.snooze.at")
        #if os(iOS)
        let center = UNUserNotificationCenter.current()
        let ids = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(LocalProvider.alarmPrefix) }.map(\.identifier)
        center.removePendingNotificationRequests(withIdentifiers: ids)
        #endif
    }
    public static func dismiss(target: Date) async {
        guard allowed else { return }
        UserDefaults.standard.set(target, forKey: "flightday.local.dismissed")
        #if os(iOS)
        let center = UNUserNotificationCenter.current()
        if let at = UserDefaults.standard.object(forKey: "flightday.local.snooze.at") as? Date, LocalAlarmState.sameAlarm(at, target) {
            UserDefaults.standard.removeObject(forKey: "flightday.local.snooze.at")
            center.removePendingNotificationRequests(withIdentifiers: [LocalProvider.alarmPrefix + "snooze"])
        }
        let ids = await center.deliveredNotifications().filter { $0.request.identifier.hasPrefix(LocalProvider.alarmPrefix) }.map { $0.request.identifier }
        center.removeDeliveredNotifications(withIdentifiers: ids)
        #endif
    }
    public static func snooze() async { _ = await trySnooze() }
    static func trySnooze() async -> Bool {
        #if os(iOS)
        guard allowed else { return false }
        let content = FlightDaySound.notificationContent()
        content.title = "Launch time"; content.body = "Snooze is over. Your day is ready."
        content.categoryIdentifier = "launch-alarm"; content.userInfo = ["standalone": true]
        let at = Date.now.addingTimeInterval(600)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 600, repeats: false)
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: LocalProvider.alarmPrefix + "snooze", content: content, trigger: trigger))
            guard allowed else { await clear(); return false }
            UserDefaults.standard.set(at, forKey: "flightday.local.snooze.at")
            return true
        } catch { return false }
        #else
        return false
        #endif
    }
}
