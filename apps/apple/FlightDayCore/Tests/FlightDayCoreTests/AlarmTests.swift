import Foundation
import Testing
@testable import FlightDayCore
@testable import FlightDayUI

/// Launch alarm Snooze / Scrub / I'm up against the wake v2 `omarchy_wall` events (panel project `docs/launch-alarm.md`,
/// live scripts `script.launch_alarm_snooze`, `_scrub`, `_up`), and what each kind of screen does with them.
@Suite struct AlarmEventTests {
    let base = URL(string: "http://ha.local:8123")!

    /// The payload `script.launch_alarm_snooze` sends (fields as deployed on 14 Nov 2026).
    @Test func parsesV2Snooze() throws {
        let e = try #require(WallEvent(data: [
            "v": 2, "alarm_id": "a1", "test": false, "screens": ["tv-bedroom", "panel"], "crew": "both",
            "launch_at": "2026-11-15T09:11:00-05:00", "deadline": "2026-11-15T09:40:00-05:00", "snoozes": 1,
            "can_snooze": true, "action": "snooze", "until": "2026-11-15T09:10:00-05:00", "final": false, "by": "panel",
        ], base: base))
        #expect(e.action == .snooze(until: ISO.parse("2026-11-15T09:10:00-05:00")!))
        #expect(e.launchAt == ISO.parse("2026-11-15T09:11:00-05:00"))
        #expect(e.canSnooze == true && e.final == false && e.test == false)
        #expect(e.screens == ["tv-bedroom", "panel"])
        #expect(e.targets("panel") && !e.targets("apple-living-room"))
    }

    @Test func parsesOtherActions() throws {
        #expect(try #require(WallEvent(data: ["action": "scrub"], base: base)).action == .scrub)
        #expect(try #require(WallEvent(data: ["action": "up", "up_at": "x"], base: base)).action == .up)
        #expect(try #require(WallEvent(data: ["action": "snooze_denied"], base: base)).action == .snoozeDenied)
        #expect(try #require(WallEvent(data: ["action": "back_to_bed", "sound": "Storm", "screens": ["tv-bedroom"]], base: base)).action == .backToBed(sound: "Storm"))
        // Template text booleans, epoch seconds, and v1 events without targets (every screen).
        let denied = try #require(WallEvent(data: ["action": "snooze_denied", "can_snooze": "False"], base: base))
        #expect(denied.canSnooze == false)
        let v1 = try #require(WallEvent(data: ["action": "snooze", "until": 1_800_000_000], base: base))
        #expect(v1.action == .snooze(until: Date(timeIntervalSince1970: 1_800_000_000)) && v1.targets("anything"))
        guard case .snooze(let until) = try #require(WallEvent(data: ["action": "snooze"], base: base)).action else { Issue.record("not a snooze"); return }
        #expect(abs(until.timeIntervalSinceNow - 600) < 5)
    }

    @Test func wallScreenStates() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let liftoff = now.addingTimeInterval(300)
        var seq = WallEvent(.launchSequence(at: liftoff)); seq.screens = ["tv-bedroom", "apple-bed"]
        // A screen the alarm is not for ignores it (and every control after it).
        let living = NightState.awake.applying(seq, now: now, screenID: "apple-living")
        #expect(living == .awake)
        #expect(living.applying(WallEvent(.snooze(until: now)), now: now) == .awake)
        #expect(living.applying(WallEvent(.scrub), now: now) == .awake)

        var s = NightState.night(sound: "Rain", soundURL: nil, volume: 20).applying(seq, now: now, screenID: "apple-bed")
        #expect(s == .alarm(at: liftoff))
        // Snooze stops the sequence (and the sleep sound with it) and shows "Snoozed".
        let until = now.addingTimeInterval(600)
        s = s.applying(WallEvent(.snooze(until: until)), now: now)
        #expect(s == .snoozed(until: until))
        // The house's countdown after the snooze, then this screen's own fallback for the same liftoff: no restart.
        let second = until.addingTimeInterval(60)
        s = s.applying(WallEvent(.launchSequence(at: second)), now: until)
        s = s.applying(WallEvent(.launchSequence(at: second.addingTimeInterval(2))), now: until.addingTimeInterval(5))
        #expect(s == .alarm(at: second))
        // "wake" never ends the count or the briefing early.
        #expect(s.applying(WallEvent(.wake), now: second.addingTimeInterval(-300)) == s)
        #expect(s.applying(WallEvent(.wake), now: second.addingTimeInterval(10)) == s)
        // Scrub: back to night with the house's sound. I'm up: straight to the briefing.
        #expect(s.applying(WallEvent(.scrub), now: second, sleepSound: "Thunderstorm") == .night(sound: "Thunderstorm", soundURL: nil, volume: nil))
        #expect(s.applying(WallEvent(.up), now: until) == .alarm(at: until.addingTimeInterval(-7)))
        #expect(NightState.snoozed(until: until).applying(WallEvent(.up), now: now) == .alarm(at: now.addingTimeInterval(-7)))
        // Denied snooze changes nothing; "wake" outside an alarm wakes.
        #expect(s.applying(WallEvent(.snoozeDenied), now: now) == s)
        #expect(NightState.blackout.applying(WallEvent(.wake), now: now) == .awake)
        // Back to bed only for the screens it names.
        var bed = WallEvent(.backToBed(sound: "Storm")); bed.screens = ["tv-bedroom"]
        #expect(NightState.awake.applying(bed, screenID: "apple-living") == .awake)
        #expect(NightState.awake.applying(bed, screenID: "tv-bedroom") == .night(sound: "Storm", soundURL: nil, volume: nil))
    }

    @MainActor @Test func handheldSheet() {
        let r = Router()
        let now = Date.now
        let at = now.addingTimeInterval(60)
        // A control heard while no alarm is up opens nothing; an alarm for other screens opens nothing either.
        r.apply(WallEvent(.snooze(until: at)), screenID: "phone")
        #expect(r.sheet == nil && r.snoozedUntil == nil)
        var other = WallEvent(.launchSequence(at: at)); other.screens = ["tv-bedroom"]
        r.apply(other, screenID: "phone")
        #expect(r.sheet == nil)
        r.apply(WallEvent(.launchSequence(at: at)), screenID: "phone")
        #expect(r.sheet == .sequence && r.alarmAt == at)
        r.apply(WallEvent(.snooze(until: at.addingTimeInterval(600))), screenID: "phone")
        #expect(r.sheet == .sequence && r.alarmAt == nil && r.snoozedUntil == at.addingTimeInterval(600))
        r.apply(WallEvent(.up), screenID: "phone", now: now)
        #expect(r.snoozedUntil == nil && r.alarmAt == now.addingTimeInterval(-7))
        r.apply(WallEvent(.scrub), screenID: "phone")
        #expect(r.sheet == nil && r.alarmAt == nil)
        // A preview of the sequence is not closed by a scrub from elsewhere.
        r.sheet = .sequence
        r.apply(WallEvent(.scrub), screenID: "phone")
        #expect(r.sheet == .sequence)
    }
}
