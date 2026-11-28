import Foundation
import FlightDayCore
#if os(iOS)
import UserNotifications
#endif

/// Select exactly one OS delivery path; never silently downgrade a scheduling error.
@MainActor public enum StandaloneAlarmDelivery {
    public private(set) static var foregroundSoundActive = false
    public static var systemOwnsSound: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) { return allowed && StandaloneAlarmKit.authorized }
        #endif
        return false
    }
    public static func setForegroundSoundActive(_ value: Bool) { foregroundSoundActive = value }
    private static var allowed: Bool {
        allowed(config: AppModel.shared.config, allowsFirstRun: Keychain.allowsFirstRun,
                localEnabled: UserDefaults.standard.bool(forKey: LocalProvider.enabledKey), demoEnabled: DemoHouse.enabled)
    }
    static func allowed(config: ConnectionConfig, allowsFirstRun: Bool, localEnabled: Bool, demoEnabled: Bool) -> Bool {
        config.ha == nil && allowsFirstRun && localEnabled && !demoEnabled
    }
    public static func requestAuthorization() async {
        #if os(iOS)
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            await StandaloneAlarmKit.request()
            if !StandaloneAlarmKit.denied { return }
        }
        #endif
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        #endif
    }
    public static func schedule(_ schedule: OnboardingDeviceSchedule, isolated: Bool = false) async -> String {
        #if os(iOS)
        if isolated { return "Allow alarms to hear the alarm when Flight Day is closed." }
        guard allowed else { return "Home Assistant is connected." }
        let center = UNUserNotificationCenter.current()
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            if StandaloneAlarmPlan.route(available: true, authorized: StandaloneAlarmKit.authorized, denied: StandaloneAlarmKit.denied) == .alarmKit {
                let ids = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(LocalProvider.alarmPrefix) || $0.identifier.hasPrefix("launch-alarm") }.map(\.identifier)
                center.removePendingNotificationRequests(withIdentifiers: ids)
                do {
                    try await StandaloneAlarmKit.sync(schedule)
                    guard allowed else { await clear(); return "Home Assistant is connected." }
                    if UserDefaults.standard.object(forKey: StandaloneAlarmPlan.exceptionKey) != nil {
                        return exceptionMessage()
                    }
                    return LocalProvider.requests(for: schedule).isEmpty ? "Alarm off · wake times are saved on this device." : "Alarm scheduled on this device · rings through Silent Mode and Focus." + (Bundle.main.url(forResource: "flightday-sting", withExtension: "caf") == nil ? " Uses the system alarm sound." : "")
                } catch { return "Couldn't schedule the alarm. Open Flight Day and try again." }
            }
            do { try StandaloneAlarmKit.clear() }
            catch { return "Couldn't clear the previous alarm. Open Flight Day and try again." }
            if !StandaloneAlarmKit.denied { return "Allow alarms so Flight Day can wake you through Silent Mode and Focus." }
        }
        #endif
        let weekly = (1...7).map { LocalProvider.alarmPrefix + String($0) }
        center.removePendingNotificationRequests(withIdentifiers: weekly + ["launch-alarm", "launch-alarm-snoozed"])
        if LocalProvider.requests(for: schedule).isEmpty {
            UserDefaults.standard.removeObject(forKey: "flightday.local.snooze.at")
            center.removePendingNotificationRequests(withIdentifiers: [LocalProvider.alarmPrefix + "snooze"])
            return "Alarm off · wake times are saved on this device."
        }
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
        return "Notification fallback scheduled · sound follows Silent Mode and Focus. Alarm access can be changed in Settings."
        #else
        return "Keep Flight Day open for the alarm on this device."
        #endif
    }
    static func exceptionMessage() -> String {
        let defaults = UserDefaults.standard
        guard let target = StandaloneAlarmPlan.localException(defaults.object(forKey: StandaloneAlarmPlan.exceptionKey) as? Date, zone: defaults.string(forKey: StandaloneAlarmPlan.exceptionZoneKey)) else { return StandaloneAlarmPlan.exceptionWarning }
        return StandaloneAlarmPlan.coverMessage(target: target, weeks: StandaloneAlarmPlan.coverWeeks(), delayed: defaults.object(forKey: StandaloneAlarmPlan.exceptionDelayKey) != nil)
    }
    /// Day-only exceptions never edit the saved weekly groups.
    public static func changeToday(target: Date, delay: TimeInterval? = nil) async -> String? {
        guard allowed, StandaloneAlarmPlan.todayChange(target: target, delay: delay) != nil else { return "Choose a future wake today. Delays must stay within today." }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *), StandaloneAlarmKit.authorized {
            do {
                try await StandaloneAlarmKit.changeToday(target: target, delay: delay)
                guard allowed else { await clear(); return "Home Assistant is connected." }
                return nil
            } catch { return "Couldn't change today's alarm. Check your wake time before closing Flight Day." }
        }
        #endif
        return "Today's changes need alarm access on iOS 26 or later. You can edit your saved wake times instead."
    }
    public static func clear() async {
        UserDefaults.standard.removeObject(forKey: "flightday.local.snooze.at")
        #if os(iOS)
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) { try? StandaloneAlarmKit.clear() }
        #endif
        let center = UNUserNotificationCenter.current()
        let ids = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(LocalProvider.alarmPrefix) }.map(\.identifier)
        center.removePendingNotificationRequests(withIdentifiers: ids)
        #endif
    }
    public static func dismiss(target: Date) async {
        guard allowed else { return }
        UserDefaults.standard.set(target, forKey: "flightday.local.dismissed")
        #if os(iOS)
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *), StandaloneAlarmKit.authorized { try? StandaloneAlarmKit.stopAlerting() }
        #endif
        let center = UNUserNotificationCenter.current()
        if let at = StandaloneAlarmPlan.pendingSnooze(), LocalAlarmState.sameAlarm(at, target) {
            UserDefaults.standard.removeObject(forKey: "flightday.local.snooze.at")
            center.removePendingNotificationRequests(withIdentifiers: [LocalProvider.alarmPrefix + "snooze"])
        }
        let ids = await center.deliveredNotifications().filter { $0.request.identifier.hasPrefix(LocalProvider.alarmPrefix) }.map { $0.request.identifier }
        center.removeDeliveredNotifications(withIdentifiers: ids)
        #endif
    }
    static func restoreRecurrenceIfPossible() async {
        guard allowed, let schedule = OnboardingDeviceSchedule.load() else { return }
        _ = await self.schedule(schedule)
    }
    public static func snooze() async { _ = await trySnooze() }
    static func trySnooze() async -> Bool {
        #if os(iOS)
        guard allowed else { return false }
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            if StandaloneAlarmKit.authorized {
                do {
                    try await StandaloneAlarmKit.snooze()
                    guard allowed else { await clear(); return false }
                    return true
                } catch { return false }
            }
            if !StandaloneAlarmKit.denied { return false }
        }
        #endif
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
