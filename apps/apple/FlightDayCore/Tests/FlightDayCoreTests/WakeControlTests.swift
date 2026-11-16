import Foundation
import Testing
@testable import FlightDayCore

@Suite struct WakeControlTests {
    var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }
    func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
    func values() -> [String: HAEntity] {
        var v: [String: HAEntity] = [:]
        func add(_ id: String, _ value: String, _ attrs: [String: JSONValue] = [:]) { v[id] = HAEntity(entityID: id, state: value, attributes: attrs) }
        add("input_boolean.launch_alarm_enabled", "on")
        add("input_datetime.launch_override", SleepSchedule.clearedOverride, ["has_date": true])
        for day in HAClient.weekdays { add("input_datetime.launch_time_\(day)", "10:30:00"); add("input_boolean.launch_alarm_\(day)", "on") }
        return v
    }
    @Test func effectiveScheduleAndOverrideImmediately() {
        var v = values(); let now = date("2026-11-15T09:00:00Z")
        #expect(WakeControl.next(v, now: now, calendar: calendar).date == date("2026-11-15T10:30:00Z"))
        v["input_datetime.launch_override"]?.state = "2026-11-15 10:45:00"
        let wake = WakeControl.next(v, now: now, calendar: calendar)
        #expect(wake.overridden); #expect(wake.date == date("2026-11-15T10:45:00Z"))
    }
    @Test func masterOffAndDisabledDay() {
        var v = values(); let now = date("2026-11-15T09:00:00Z")
        v["input_boolean.launch_alarm_enabled"]?.state = "off"
        #expect(WakeControl.next(v, now: now, calendar: calendar).state == .off)
        v["input_boolean.launch_alarm_enabled"]?.state = "on"; v["input_boolean.launch_alarm_sunday"]?.state = "off"
        #expect(WakeControl.next(v, now: now, calendar: calendar).date == date("2026-11-16T10:30:00Z"))
        #expect(WakeControl.next([:], now: now, calendar: calendar).state == .unavailable)
    }
    @Test func midnightAndStaleOverride() {
        var v = values(); v["input_datetime.launch_override"]?.state = "2026-11-14 11:00:00"
        #expect(WakeControl.next(v, now: date("2026-11-15T23:55:00Z"), calendar: calendar).date == date("2026-11-16T10:30:00Z"))
    }
    @Test func delayAlwaysUsesEffectiveWakeIncludingWhileRunning() throws {
        let now = date("2026-11-15T23:50:00Z"), wake = date("2026-11-15T23:55:00Z")
        #expect(try WakeControl.delayed(minutes: 15, wake: wake, running: false, now: now) == date("2026-11-16T00:10:00Z"))
        #expect(try WakeControl.delayed(minutes: 30, wake: wake, running: true, now: now) == date("2026-11-16T00:25:00Z"))
        #expect(try WakeControl.delayed(minutes: 60, wake: wake, running: true, now: now) == date("2026-11-16T00:55:00Z"))
    }
    @Test func pickedAndOverridePreserveCrossMidnightDate() throws {
        let now = date("2026-11-15T23:55:00Z")
        let next = try WakeControl.picked(ScheduleTime("00:15:00")!, after: now, calendar: calendar)
        let command = try WakeControl.overrideWrite(at: next, entities: values(), now: now, calendar: calendar)
        #expect(command.data["datetime"]?.string == "2026-11-16 00:15:00")
        #expect(command.entities == ["input_datetime.launch_override"])
    }
    @Test func defaultTomorrowThenSavedThenPreviousOverrideNeverInvented() {
        var v = values(); let now = date("2026-11-15T09:00:00Z")
        let saved = ScheduleTime("11:45:00")!
        #expect(WakeControl.defaultTime(v, lastUsed: saved, now: now, calendar: calendar) == ScheduleTime("10:30:00"))
        v.removeValue(forKey: "input_datetime.launch_time_monday")
        #expect(WakeControl.defaultTime(v, lastUsed: saved, now: now, calendar: calendar) == saved)
        v["input_datetime.launch_override"]?.state = "2026-11-14 09:45:00"
        #expect(WakeControl.defaultTime(v, now: now, calendar: calendar) == ScheduleTime("09:45:00"))
        #expect(WakeControl.defaultTime([:], now: now, calendar: calendar) == nil)
    }
    @Test func fakeRunningDelayAndHistoryWindow() async throws {
        let now = date("2026-11-15T09:00:00Z")
        let fake = FakeWakeControlService(rows: [WakeRun(id: "old", at: now.addingTimeInterval(-8*86400), action: "Up", by: "Sam"), WakeRun(id: "new", at: now, action: "Delayed", by: "Riley")])
        _ = try await fake.delay(WakeDelayRequest(target: .minutes(15), by: "iPhone", dryRun: true))
        let requests = await fake.requests; #expect(requests.count == 1)
        let rows = try await fake.history(since: now.addingTimeInterval(-7*86400), until: now); #expect(rows.map(\.id) == ["new"])
    }
}
