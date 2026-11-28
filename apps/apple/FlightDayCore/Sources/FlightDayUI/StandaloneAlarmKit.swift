#if os(iOS) && !targetEnvironment(macCatalyst)
import AlarmKit
import AppIntents
import SwiftUI
import FlightDayCore

@available(iOS 26.0, *)
private struct WakeMetadata: AlarmMetadata {}

/// AlarmKit is the durable owner. Reconcile against OS state, not a fragile saved-ID list.
@available(iOS 26.0, *)
@MainActor enum StandaloneAlarmKit {
    static var authorized: Bool { AlarmManager.shared.authorizationState == .authorized }
    static var denied: Bool { AlarmManager.shared.authorizationState == .denied }
    static func request() async { _ = try? await AlarmManager.shared.requestAuthorization() }
    static func clear() throws {
        for alarm in try AlarmManager.shared.alarms where StandaloneAlarmPlan.ownedIDs.contains(alarm.id) {
            try AlarmManager.shared.cancel(id: alarm.id)
        }
    }
    private static var pending: Task<Void, Error>?
    private static func serial(_ operation: @escaping @MainActor () async throws -> Void) async throws {
        let previous = pending
        let next = Task { @MainActor in
            _ = try? await previous?.value
            try await operation()
        }
        pending = next
        try await next.value
    }
    static func sync(_ schedule: OnboardingDeviceSchedule) async throws {
        try await serial { try await reconcile(schedule) }
    }
    private static func reconcile(_ schedule: OnboardingDeviceSchedule) async throws {
        let days: [Locale.Weekday] = [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday]
        let exception = UserDefaults.standard.object(forKey: StandaloneAlarmPlan.exceptionKey) as? Date
        _ = try await StandaloneAlarmPlan.withCoverFallback(initial: StandaloneAlarmPlan.coverWeeks(), isLimit: { error in
            guard let error = error as? AlarmManager.AlarmError else { return false }
            if case .maximumLimitReached = error { return true }; return false
        }) { weeks in
            // Persist candidate before mutation so an interrupted attempt is repaired idempotently.
            if exception != nil { UserDefaults.standard.set(weeks, forKey: StandaloneAlarmPlan.coverKey) }
            let entries = StandaloneAlarmPlan.entries(schedule: schedule, exception: exception, snooze: UserDefaults.standard.object(forKey: "flightday.local.snooze.at") as? Date, exceptionZone: UserDefaults.standard.string(forKey: StandaloneAlarmPlan.exceptionZoneKey), snoozeIsException: UserDefaults.standard.object(forKey: StandaloneAlarmPlan.exceptionDelayKey) as? Date == UserDefaults.standard.object(forKey: "flightday.local.snooze.at") as? Date, coverWeeks: weeks)
            let desired = entries.mapValues { entry -> Alarm.Schedule in
                switch entry {
                case .fixed(let at): return .fixed(at)
                case .weekly(let weekday, let hour, let minute):
                    return .relative(.init(time: .init(hour: hour, minute: minute), repeats: .weekly([days[weekday - 1]])))
                }
            }
            let existing = try AlarmManager.shared.alarms
            let changed = Set(existing.filter { desired[$0.id] != nil && desired[$0.id] != $0.schedule }.map(\.id))
            let wanted = Set(desired.keys)
            if desired.isEmpty { UserDefaults.standard.removeObject(forKey: "flightday.local.snooze.at") }
            let plan = StandaloneAlarmPlan.Reconciliation(existing: Set(existing.map(\.id)), desired: wanted, changed: changed)
            for id in plan.cancel { try AlarmManager.shared.cancel(id: id) }
            for id in plan.create.sorted(by: { $0.uuidString < $1.uuidString }) {
                if let value = desired[id] { try await add(id: id, schedule: value) }
    
            }
        }
        // Clear only after OS reconciliation succeeds, so partial failure is retryable.
        let local = StandaloneAlarmPlan.localException(exception, zone: UserDefaults.standard.string(forKey: StandaloneAlarmPlan.exceptionZoneKey))
        if let local, !Calendar.current.isDateInToday(local) {
            UserDefaults.standard.removeObject(forKey: StandaloneAlarmPlan.exceptionKey)
            UserDefaults.standard.removeObject(forKey: StandaloneAlarmPlan.exceptionZoneKey)
            UserDefaults.standard.removeObject(forKey: StandaloneAlarmPlan.exceptionDelayKey)
            UserDefaults.standard.removeObject(forKey: StandaloneAlarmPlan.coverKey)
        }
    }
    static func add(id: UUID, schedule: Alarm.Schedule) async throws {
        let alert = AlarmPresentation.Alert(title: "Good morning. Your day is ready.",
            stopButton: AlarmButton(text: "I'm up", textColor: .white, systemImageName: "checkmark"),
            secondaryButton: AlarmButton(text: "Snooze 10 minutes", textColor: .white, systemImageName: "zzz"), secondaryButtonBehavior: .custom)
        let attributes = AlarmAttributes(presentation: AlarmPresentation(alert: alert), metadata: WakeMetadata(), tintColor: .orange)
        _ = try await AlarmManager.shared.schedule(id: id, configuration: .alarm(schedule: schedule, attributes: attributes,
            stopIntent: StandaloneWakeStopIntent(), secondaryIntent: StandaloneWakeSnoozeIntent(),
            sound: Bundle.main.url(forResource: "flightday-sting", withExtension: "caf") == nil ? .default : .named(FlightDaySound.filename)))
    }
    static func changeToday(target: Date, delay: TimeInterval?) async throws {
        try await serial { try await replaceToday(target: target, delay: delay) }
    }
    private static func replaceToday(target: Date, delay: TimeInterval?) async throws {
        guard StandaloneAlarmPlan.todayChange(target: target, delay: delay) != nil,
              let schedule = OnboardingDeviceSchedule.load() else { throw WakeActionError.snoozeFailed }
        UserDefaults.standard.set(8, forKey: StandaloneAlarmPlan.coverKey)
        // Journal before mutation; launch/Goodnight can repair a partial write.
        UserDefaults.standard.set(target, forKey: StandaloneAlarmPlan.exceptionKey)
        UserDefaults.standard.set(Calendar.current.timeZone.identifier, forKey: StandaloneAlarmPlan.exceptionZoneKey)
        if let delay {
            let date = target.addingTimeInterval(delay)
            UserDefaults.standard.set(date, forKey: "flightday.local.snooze.at")
            UserDefaults.standard.set(date, forKey: StandaloneAlarmPlan.exceptionDelayKey)
        } else {
            UserDefaults.standard.removeObject(forKey: "flightday.local.snooze.at")
            UserDefaults.standard.removeObject(forKey: StandaloneAlarmPlan.exceptionDelayKey)
        }
        try await reconcile(schedule)
        UserDefaults.standard.set(target, forKey: "flightday.local.dismissed")
    }
    static func stopAlerting() throws {
        for alarm in try AlarmManager.shared.alarms where StandaloneAlarmPlan.ownedIDs.contains(alarm.id) && alarm.state == .alerting {
            try AlarmManager.shared.stop(id: alarm.id)
        }
    }
    static func snooze() async throws {
        try await serial { try await replaceSnooze() }
    }
    private static func replaceSnooze() async throws {
        let at = Date.now.addingTimeInterval(600)
        let id = StandaloneAlarmPlan.id(8)
        if try AlarmManager.shared.alarms.contains(where: { $0.id == id }) { try AlarmManager.shared.cancel(id: id) }
        try await add(id: id, schedule: .fixed(at))
        UserDefaults.standard.set(at, forKey: "flightday.local.snooze.at")
        UserDefaults.standard.removeObject(forKey: StandaloneAlarmPlan.exceptionDelayKey)
        try stopAlerting()
    }
}

@available(iOS 26.0, *)
public struct StandaloneWakeStopIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "I'm up"
    public init() {}
    public func perform() async throws -> some IntentResult {
        await StandaloneAlarmDelivery.dismiss(target: .now)
        UserDefaults.standard.set(true, forKey: "flightday.local.briefing.pending")
        await MainActor.run { NotificationCenter.default.post(name: .flightDayLocalAlarmDismissed, object: nil) }
        await StandaloneAlarmDelivery.restoreRecurrenceIfPossible()
        return .result()
    }
}
@available(iOS 26.0, *)
public struct StandaloneWakeSnoozeIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Snooze 10 minutes"
    public init() {}
    public func perform() async throws -> some IntentResult {
        guard await StandaloneAlarmDelivery.trySnooze() else { throw WakeActionError.snoozeFailed }
        await MainActor.run { NotificationCenter.default.post(name: .flightDayLocalAlarmDismissed, object: nil) }
        await StandaloneAlarmDelivery.restoreRecurrenceIfPossible()
        return .result()
    }
}
private enum WakeActionError: Error { case snoozeFailed }
#endif

#if os(iOS) && !targetEnvironment(macCatalyst)
@available(iOS 26.0, *)
public struct StandaloneAlarmIntentsPackage: AppIntentsPackage {}
#endif
