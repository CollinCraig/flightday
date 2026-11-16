import Foundation
import Testing
@testable import FlightDayCore

@Suite struct HAW1FinalSimulationTests {
    private func date(_ text: String) -> Date { ISO.parse(text)! }
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian); value.timeZone = TimeZone(secondsFromGMT: 0)!; return value
    }
    private func sample(now: Date, wake: Date, state: String = "idle") -> FakeWakeControlService {
        FakeWakeControlService(wake: wake, state: state, now: { now }, calendar: calendar)
    }
    @Test func runningDelayAddsToLaunchTimeAndPreviewDoesNothing() async throws {
        let now = date("2026-11-15T08:00:00Z"), wake = date("2026-11-15T07:45:00Z")
        let fake = sample(now: now, wake: wake, state: "ringing")
        let preview = try await fake.delay(WakeDelayRequest(target: .minutes(30), by: "iPhone", dryRun: true))
        #expect(preview.wakeAt == date("2026-11-15T08:15:00Z")); #expect(preview.previous == wake)
        #expect(preview.ran.isEmpty); #expect(preview.stateBefore == "ringing")
        #expect(try await fake.nextWake().at == wake)
        let reply = try await fake.delay(WakeDelayRequest(target: .at(try #require(preview.wakeAt)), by: "iPhone", dryRun: false))
        #expect(reply.backToSleep); #expect(reply.ran.contains("bedroom_sleep"))
        let next = try await fake.nextWake()
        #expect(next.state == "scrubbed"); #expect(next.source == "override")
    }
    @Test func minimumIsElevenMinutesNotTen() async throws {
        let now = date("2026-11-15T08:00:00Z")
        let valid = sample(now: now, wake: date("2026-11-15T07:56:00Z"), state: "ringing")
        #expect(try await valid.delay(WakeDelayRequest(target: .minutes(15), by: "Watch", dryRun: true)).ok)
        let early = sample(now: now, wake: date("2026-11-15T07:55:59Z"), state: "ringing")
        #expect(try await early.delay(WakeDelayRequest(target: .minutes(15), by: "Watch", dryRun: true)).code == "too_soon")
    }
    @Test func clockInputStaysOnTheEffectiveWakeDate() async throws {
        let now = date("2026-11-15T08:00:00Z"), wake = date("2026-11-15T09:00:00Z")
        let fake = sample(now: now, wake: wake)
        let later = try await fake.delay(WakeDelayRequest(target: .at("10:45"), by: "iPad", dryRun: true))
        #expect(later.wakeAt == date("2026-11-15T10:45:00Z"))
        let earlier = try await fake.delay(WakeDelayRequest(target: .at("07:00"), by: "iPad", dryRun: true))
        #expect(earlier.code == "invalid_args")
        #expect(try await fake.nextWake().at == wake)
    }
    @Test func aDelayNeverSilentlyRollsIntoAnotherWakeDate() async throws {
        let fake = sample(now: date("2026-11-15T23:00:00Z"), wake: date("2026-11-15T23:55:00Z"))
        let reply = try await fake.delay(WakeDelayRequest(target: .minutes(15), by: "Mac", dryRun: true))
        #expect(reply.code == "invalid_args")
    }
    @Test func maximumIsTwelveHoursFromNow() async throws {
        let now = date("2026-11-15T08:00:00Z")
        let exact = sample(now: now, wake: date("2026-11-15T16:00:00Z"))
        #expect(try await exact.delay(WakeDelayRequest(target: .minutes(240), by: "iPhone", dryRun: true)).ok)
        let late = sample(now: now, wake: date("2026-11-15T16:00:01Z"))
        #expect(try await late.delay(WakeDelayRequest(target: .minutes(240), by: "iPhone", dryRun: true)).code == "too_far")
    }
    @Test func cancelPreviewHasNoActionsAndConfirmedCancelHasNoNextWake() async throws {
        let now = date("2026-11-15T08:00:00Z"), wake = date("2026-11-15T08:10:00Z")
        let fake = sample(now: now, wake: wake, state: "countdown")
        let preview = try await fake.cancel(WakeCancelRequest(by: "Apple TV", dryRun: true))
        #expect(preview.cancelledAt == wake); #expect(preview.ran.isEmpty)
        #expect(try await fake.nextWake().armed)
        let reply = try await fake.cancel(WakeCancelRequest(by: "Apple TV", dryRun: false))
        #expect(reply.backToSleep)
        let next = try await fake.nextWake()
        #expect(!next.armed); #expect(next.at == nil); #expect(next.state == "scrubbed")
    }
}
