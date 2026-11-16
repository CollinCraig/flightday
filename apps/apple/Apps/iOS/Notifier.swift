import Foundation
import UserNotifications
import UIKit
import FlightDayCore
import FlightDayUI

/// Local notifications: the on-device launch alarm, and "go outside" alerts for launches visible from home (SPEC v1.7).
actor Notifier {
    static let shared = Notifier()
    private let center = UNUserNotificationCenter.current()

    private func authorized(ask: Bool) async -> Bool {
        let s = await center.notificationSettings().authorizationStatus
        if s == .authorized || s == .provisional { return true }
        guard ask, s == .notDetermined else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// The alarm notification carries **Snooze 10 min**, **I'm up** and **Scrub**, usable from the Lock Screen without unlocking.
    static let alarmCategory = "launch-alarm"
    nonisolated static func registerCategories() {
        let snooze = UNNotificationAction(identifier: "snooze", title: "Snooze", options: [], icon: UNNotificationActionIcon(systemImageName: "zzz"))
        let up = UNNotificationAction(identifier: "up", title: "I'm up", options: [], icon: UNNotificationActionIcon(systemImageName: "sun.max"))
        let scrub = UNNotificationAction(identifier: "scrub", title: "Scrub (back to night)", options: [.destructive], icon: UNNotificationActionIcon(systemImageName: "xmark"))
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: alarmCategory, actions: [snooze, up, scrub], intentIdentifiers: [], options: [])
        ])
    }

    func scheduleAlarm(_ alarm: AlarmState, askPermission: Bool = true) async {
        center.removePendingNotificationRequests(withIdentifiers: ["launch-alarm"])
        guard alarm.enabled, await authorized(ask: askPermission) else { return }
        let content = FlightDaySound.notificationContent()
        content.title = "Launch time"
        content.body = "T-0 — good morning. Open for the launch sequence and today's briefing."
        content.interruptionLevel = .timeSensitive
        content.categoryIdentifier = Self.alarmCategory
        content.userInfo = ["url": "omarchywall://sequence"]
        let components = alarm.date.map { Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: $0) } ?? alarm.components
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: "launch-alarm", content: content, trigger: trigger))
    }

    /// After Snooze: one notification at the new liftoff, with the same Snooze / Scrub actions.
    func scheduleSnoozed(launchAt: Date) async {
        center.removePendingNotificationRequests(withIdentifiers: ["launch-alarm-snoozed"])
        center.removeDeliveredNotifications(withIdentifiers: ["launch-alarm", "launch-alarm-snoozed"])
        guard launchAt > .now, await authorized(ask: false) else { return }
        let content = FlightDaySound.notificationContent()
        content.title = "Launch time"
        content.body = "Snooze is over — T-0. Open for the briefing."
        content.interruptionLevel = .timeSensitive
        content.categoryIdentifier = Self.alarmCategory
        content.userInfo = ["url": "omarchywall://sequence"]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, launchAt.timeIntervalSinceNow), repeats: false)
        try? await center.add(UNNotificationRequest(identifier: "launch-alarm-snoozed", content: content, trigger: trigger))
    }

    /// After Scrub (or wake): no snoozed alarm left, and the alarm notification is cleared from the Lock Screen.
    func clearAlarm(cancelSnoozed: Bool) {
        if cancelSnoozed { center.removePendingNotificationRequests(withIdentifiers: ["launch-alarm-snoozed"]) }
        center.removeDeliveredNotifications(withIdentifiers: ["launch-alarm", "launch-alarm-snoozed"])
    }

    func scheduleVisibilityAlerts(model: AppModel, askPermission: Bool) async {
        let plan: [(String, String, String, Date)] = await MainActor.run {
            model.space.upcoming.filter { $0.precise && $0.net.timeIntervalSinceNow < 3 * 86400 }.flatMap { l -> [(String, String, String, Date)] in
                guard let v = model.visibility(of: l) else { return [] }
                let name = "\(l.rocket) · \(l.mission)"
                return [("vis30-\(l.id)", name, "Launch in 30 minutes — visible from home. Head outside soon.", l.net.addingTimeInterval(-30 * 60)),
                        ("vis5-\(l.id)", name, "T-5 minutes. Look \(v.compass); it clears the horizon about \(v.clearsHorizonAt) seconds after liftoff.", l.net.addingTimeInterval(-5 * 60))]
            }
        }
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("vis") }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        guard !plan.isEmpty, await authorized(ask: askPermission) else { return }
        for (id, title, body, at) in plan where at > .now {
            let content = FlightDaySound.notificationContent()
            content.title = title
            content.body = body
            content.interruptionLevel = .timeSensitive
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: at)
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
        }
    }
}

/// Handles the alarm notification's actions (the app may be woken in the background for them) and taps.
final class NotificationHandler: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NotificationHandler()

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.notification.request.content.userInfo["standalone"] as? Bool == true {
            let allowed = await MainActor.run { AppModel.shared.config.ha == nil && Keychain.allowsFirstRun && UserDefaults.standard.bool(forKey: LocalProvider.enabledKey) && !DemoHouse.enabled }
            guard allowed else { return } // A stale device alarm must never become a house action.
            switch response.actionIdentifier {
            case "snooze":
                await StandaloneAlarmDelivery.dismiss(target: response.notification.date)
                await StandaloneAlarmDelivery.snooze()
                await MainActor.run { NotificationCenter.default.post(name: .flightDayLocalAlarmDismissed, object: nil) }
            case "up", "scrub":
                await StandaloneAlarmDelivery.dismiss(target: response.notification.date)
                await MainActor.run { NotificationCenter.default.post(name: .flightDayLocalAlarmDismissed, object: nil) }
            default:
                await MainActor.run {
                    UserDefaults.standard.set(Date.now, forKey: "flightday.local.pending.open")
                    NotificationCenter.default.post(name: .flightDayLocalAlarmOpened, object: nil)
                }
            }
            center.removeDeliveredNotifications(withIdentifiers: [response.notification.request.identifier])
            return
        }
        switch response.actionIdentifier {
        case "snooze": await AppModel.shared.home.snoozeAlarm()
        case "scrub": await AppModel.shared.home.scrubAlarm()
        case "up": await AppModel.shared.home.alarmUp()
        case UNNotificationDefaultActionIdentifier:
            if let s = response.notification.request.content.userInfo["url"] as? String, let url = URL(string: s) {
                await MainActor.run { UIApplication.shared.open(url) }
            }
        default: break
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        if notification.request.content.userInfo["standalone"] as? Bool == true {
            let deliveredAt = notification.date
            let shouldOpen = await MainActor.run {
                guard AppModel.shared.config.ha == nil, Keychain.allowsFirstRun, UserDefaults.standard.bool(forKey: LocalProvider.enabledKey), !DemoHouse.enabled else { return false }
                if let dismissed = UserDefaults.standard.object(forKey: "flightday.local.dismissed") as? Date, LocalAlarmState.sameAlarm(dismissed, deliveredAt) { return false }
                UserDefaults.standard.set(Date.now, forKey: "flightday.local.pending.open")
                NotificationCenter.default.post(name: .flightDayLocalAlarmOpened, object: nil)
                return true
            }
            guard shouldOpen else { return [] }
            try? await Task.sleep(for: .milliseconds(250))
            let audible = await MainActor.run { StandaloneAlarmDelivery.foregroundSoundActive }
            return audible ? [] : [.banner, .sound, .list]
        }
        return [.banner, .sound, .list]
    }
}
