import Foundation
import Testing
@testable import FlightDayCore

@Suite struct LocalAlarmStateTests {
    private var calendar: Calendar { var value = Calendar(identifier: .gregorian); value.timeZone = TimeZone(secondsFromGMT: 0)!; return value }
    @Test func foregroundRecoveryIncludesDawnAndJustPassedLiftoff() {
        let schedule = OnboardingDeviceSchedule(minutes: [420, 510, 510], enabled: [true, false, false])
        let at = ISO.parse("2026-11-16T07:00:00Z")!
        #expect(LocalAlarmState.candidate(schedule: schedule, now: at.addingTimeInterval(-30), calendar: calendar) == at)
        #expect(LocalAlarmState.candidate(schedule: schedule, now: at.addingTimeInterval(30), calendar: calendar) == at)
        #expect(LocalAlarmState.candidate(schedule: schedule, now: at.addingTimeInterval(120), calendar: calendar) == nil)
    }
    @Test func dismissingAnAlarmDoesNotDismissItsLaterSnooze() {
        let schedule = OnboardingDeviceSchedule(minutes: [420, 510, 510], enabled: [true, false, false])
        let at = ISO.parse("2026-11-16T07:00:00Z")!, snooze = ISO.parse("2026-11-16T07:10:00Z")!
        #expect(LocalAlarmState.candidate(schedule: schedule, dismissed: at, now: at.addingTimeInterval(30), calendar: calendar) == nil)
        #expect(LocalAlarmState.candidate(schedule: schedule, snooze: snooze, dismissed: at, now: snooze.addingTimeInterval(-30), calendar: calendar) == snooze)
        #expect(LocalAlarmState.candidate(schedule: schedule, snooze: snooze, dismissed: snooze, now: snooze.addingTimeInterval(30), calendar: calendar) == nil)
    }
    @Test func staleOrFutureNotificationOpensAreIgnored() {
        let now = ISO.parse("2026-11-16T07:00:00Z")!
        #expect(LocalAlarmState.currentOpen(now, now: now))
        #expect(!LocalAlarmState.currentOpen(now.addingTimeInterval(-86400), now: now))
        #expect(!LocalAlarmState.currentOpen(now.addingTimeInterval(60), now: now))
    }
}
