import Foundation
import Testing
@testable import FlightDayCore
@testable import FlightDayUI

@Suite struct WakeParityTests {
    let base = URL(string: "http://127.0.0.1:1")!

    @Test func deployedCommandPayloads() throws {
        let client = HAClient(HAConnection(baseURL: base, token: "test-only"))
        let advance = WakeCommand.advance.payload(by: "apple-tv")
        #expect(advance == ["entity_id": "script.launch_alarm_advance", "variables": ["minutes": 1, "by": "apple-tv"]])
        let launch = WakeCommand.launchNow.payload(by: "iphone-ipad")
        #expect(launch["variables"]["now"] == true)
        #expect(launch["variables"]["minutes"].isNull)
        let bed = WakeCommand.backToBed.payload(by: "apple-watch")
        #expect(bed == ["entity_id": "script.back_to_bed", "variables": ["by": "apple-watch"]])
        let request = client.request("services/script/turn_on", method: "POST", body: advance)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/services/script/turn_on")
        #expect(try JSONValue.parse(#require(request.httpBody)) == advance)
        #expect(WakeCommand.advance.payload(by: String(repeating: "a", count: 40))["variables"]["by"].string?.count == 25)
    }

    @Test func advanceBoundsAndTenSecondCount() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(WakeCommand.advancedTime(from: now.addingTimeInterval(600), now: now, launchNow: false) == now.addingTimeInterval(540))
        #expect(WakeCommand.advancedTime(from: now.addingTimeInterval(80), now: now, launchNow: false) == now.addingTimeInterval(60))
        #expect(WakeCommand.advancedTime(from: now.addingTimeInterval(40), now: now, launchNow: false) == now.addingTimeInterval(40))
        #expect(WakeCommand.advancedTime(from: now.addingTimeInterval(600), now: now, launchNow: true) == now.addingTimeInterval(10))
        #expect(WakeCommand.advancedTime(from: now.addingTimeInterval(5), now: now, launchNow: true) == now.addingTimeInterval(5))
    }

    @MainActor @Test func advancedEventRetimesWithoutDuplicateSuppression() throws {
        let now = Date.now
        let at = now.addingTimeInterval(12)
        var event = try #require(WallEvent(data: ["action": "launch_sequence", "alarm_id": "morning-1", "advanced": true,
                                                 "launch_at": .string(ISO.string(now.addingTimeInterval(10))),
                                                 "deadline": .string(ISO.string(now.addingTimeInterval(900))),
                                                 "deadline_reason": "Monday setting", "snoozes": 2,
                                                 "crew": "partner", "screens": ["tv-bedroom"]], base: base))
        #expect(event.advanced && event.alarmID == "morning-1" && event.snoozes == 2 && event.crew == "partner")
        let updated = try #require(event.launchAt)
        #expect(NightState.alarm(at: at).applying(event, screenID: "tv-bedroom") == .alarm(at: updated))
        let router = Router()
        router.alarmAt = at; router.sheet = .sequence
        router.apply(event, screenID: "tv-bedroom")
        #expect(router.alarmAt == updated && router.sheet == .sequence)
        event.screens = ["other"]
        #expect(NightState.alarm(at: at).applying(event, screenID: "tv-bedroom") == .alarm(at: at))
    }

    @Test func backToBedOnlySameMorningBeforeNoon() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let up = try #require(ISO.parse("2026-11-14T08:00:00-05:00"))
        let noon = try #require(ISO.parse("2026-11-14T12:00:00-05:00"))
        #expect(WakeMorning.canReturnToBed(state: "up", upAt: up, now: noon.addingTimeInterval(-1), calendar: calendar))
        #expect(!WakeMorning.canReturnToBed(state: "up", upAt: up, now: noon, calendar: calendar))
        #expect(!WakeMorning.canReturnToBed(state: "up", upAt: up.addingTimeInterval(-86400), now: up, calendar: calendar))
        #expect(!WakeMorning.canReturnToBed(state: "countdown", upAt: up, now: up, calendar: calendar))
        #expect(!WakeMorning.canReturnToBed(state: "up", upAt: nil, now: up, calendar: calendar))
    }

    @Test func scopedBedEventAndHelperRecovery() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let event = try #require(WallEvent(data: ["action": "back_to_bed", "v": 2, "alarm_id": "morning-1", "screens": ["tv-bedroom"], "sound": "Thunderstorm"], base: base))
        #expect(NightState.awake.applying(event, screenID: "tv-bedroom") == .night(sound: "Thunderstorm", soundURL: nil, volume: nil))
        #expect(NightState.awake.applying(event, screenID: "phone") == .awake)
        var entities = Dictionary(uniqueKeysWithValues: [
            HAEntity(entityID: "input_boolean.back_to_bed", state: "on"),
            HAEntity(entityID: "input_boolean.sleep_mode", state: "on"),
            HAEntity(entityID: "input_select.sleep_scope", state: "bedroom"),
            HAEntity(entityID: "input_select.sleep_sound", state: "Thunderstorm")
        ].map { ($0.entityID, $0) })
        #expect(WakeRecovery.event(entities: entities, screenID: "phone") == nil)
        #expect(WakeRecovery.event(entities: entities, screenID: "tv-bedroom")?.action == .backToBed(sound: "Thunderstorm"))
        entities["input_boolean.sleep_mode"] = HAEntity(entityID: "input_boolean.sleep_mode", state: "off")
        #expect(WakeRecovery.event(entities: entities, screenID: "tv-bedroom") == nil)
        entities["input_select.launch_state"] = HAEntity(entityID: "input_select.launch_state", state: "up")
        #expect(WakeRecovery.event(entities: entities, screenID: "tv-bedroom")?.action == .up)
    
        }
    }

    @Test func sevenMorningsDeduplicateAndKeepBackToBedUpdate() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        let rows: [JSONValue] = (1...10).map { day in
            let record: JSONValue = ["id": .string(String(format: "2026-11-%02dT07:00", day)), "crew": "partner", "liftoff": "07:00", "up": "07:05", "snoozes": 1, "outcome": "up"]
            return ["state": .string(String(decoding: record.data, as: UTF8.self))]
        }
        let current: JSONValue = ["id": "2026-11-10T07:00", "crew": "partner", "liftoff": "07:00", "up": "07:05", "snoozes": 1, "outcome": "up", "back_to_bed": "08:15"]
        let history = WakeMorning.history(rows + [["state": "unavailable"], ["s": "not json"]], current: String(decoding: current.data, as: UTF8.self))
        #expect(history.count == 7)
        #expect(history.first?.backToBed == "08:15")
        #expect(history.first?.crew == "Riley")
        #expect(history.last?.id == "2026-11-04T07:00")
        #expect(WakeMorning.history([], current: "") == [])
    
        }
    }

    @Test func recoveryKeepsAbsoluteSnoozeAndTargets() throws {
        let at = Date(timeIntervalSince1970: 1_800_000_600)
        let context: JSONValue = ["screens": ["tv-bedroom"], "crew": "both", "test": false]
        let entities = Dictionary(uniqueKeysWithValues: [
            HAEntity(entityID: "input_select.launch_state", state: "snoozed"),
            HAEntity(entityID: "input_text.launch_context", state: String(decoding: context.data, as: UTF8.self)),
            HAEntity(entityID: "input_datetime.launch_at", state: "unknown", attributes: ["timestamp": .number(at.timeIntervalSince1970)]),
            HAEntity(entityID: "input_datetime.launch_deadline", state: "unknown", attributes: ["timestamp": .number(at.addingTimeInterval(1200).timeIntervalSince1970)])
        ].map { ($0.entityID, $0) })
        let event = try #require(WakeRecovery.event(entities: entities, screenID: "tv-bedroom", now: at.addingTimeInterval(-600)))
        #expect(event.action == .snooze(until: at.addingTimeInterval(-60)))
        #expect(event.canSnooze == true && !event.targets("phone"))
    }

    @Test func bedroomPreferenceIsExplicitAndBackwardCompatible() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let original = try JSONDecoder().decode(ScreenPrefs.self, from: Data("{}".utf8))
        #expect(original.wakeRoom == nil)
        var bedroom = original
        bedroom.wakeRoom = "bedroom"
        #expect(bedroom.wakeScreenID == "tv-bedroom")
        #expect(bedroom.changes(from: original)["wakeRoom"] == nil)
        #expect(try JSONDecoder().decode(ScreenPrefs.self, from: JSONEncoder().encode(bedroom)).wakeRoom == "bedroom")
        let crew = try #require(WakeCrew(rawValue: "partner"))
        #expect(crew.label == "Riley" && crew.rawValue == "partner")
    
        }
    }

    @MainActor @Test func failedHouseCommandsDoNotInventSnoozeOrAdvance() async {
        let home = HomeStore()
        let at = Date.now.addingTimeInterval(600)
        home.start(HAConnection(baseURL: base, token: "test-only"))
        defer { home.stop() }
        home.wallEvent = WallEvent(.launchSequence(at: at))
        #expect(await home.snoozeAlarm() == false)
        #expect(home.wallEvent?.action == .launchSequence(at: at))
        #expect(await home.advanceAlarm() == false)
        #expect(home.wallEvent?.action == .launchSequence(at: at))
    }
}
