import Foundation
import SwiftUI
import Testing
@testable import FlightDayCore
@testable import FlightDayUI

@Suite struct SmartComfortParityTests {
    func helpers() -> [String: HAEntity] {
        var result: [String: HAEntity] = [:]
        for action in ComfortAction.allCases { result[action.script] = HAEntity(entityID: action.script, state: "off") }
        result["sensor.comfort_status"] = HAEntity(entityID: "sensor.comfort_status", state: "manual_off", attributes: ["status_line": "Off · Auto paused", "briefing_line": "Thermostat off since yesterday — Resume Auto", "indoor": ["temp": 74.2, "used": [["room": "thermostat", "weight": 1]], "rooms": [["room": "porch", "in_blend": false, "fresh": false]]]])
        result["input_number.day_temperature"] = HAEntity(entityID: "input_number.day_temperature", state: "73", attributes: ["min": 66, "max": 78, "step": 1])
        return result
    }
    @Test func readsVerbatimStatusAndRealSensorFallbackForMalformedTemplatePlan() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        var values = helpers()
        values["sensor.comfort_status"]?.attributes["plan"] = .string("{'state': 'skipped', 'time': Undefined}")
        values["sensor.comfort_plan"] = HAEntity(entityID: "sensor.comfort_plan", state: "suggested", attributes: ["plan": ["summary": "Cool a little earlier"], "reason": "Fresh forecast"])
        let model = SmartComfort(entities: values, connected: true)
        #expect(model.statusLine == "Off · Auto paused")
        #expect(model.planState == "suggested" && model.planSummary == "Cool a little earlier")
        #expect(model.briefingLine == "Thermostat off since yesterday — Resume Auto")
        #expect(model.indoor["temp"] == 74.2 && model.indoor["used"][0]["weight"] == 1)
        #expect(model.indoor["rooms"][0]["in_blend"] == false)
        #expect(SmartComfort(entities: values, connected: false).available == false)
        #expect(SmartComfort(entities: values, connected: false).planState == "none")
    
        }
    }
    @Test func everyPlanStateAndQuietRules() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        for state in ["active", "suggested", "skipped", "rejected", "failed", "none", "stale"] {
            var values = helpers()
            values["sensor.comfort_status"]?.state = "auto"
            values["sensor.comfort_status"]?.attributes["plan"] = ["state": .string(state), "summary": "Day target 72°"]
            let model = SmartComfort(entities: values, connected: true)
            #expect(!model.planLine.isEmpty && model.planState == state)
            #expect(model.briefingLine == (["active", "suggested"].contains(state) ? "Day target 72°" : "Thermostat off since yesterday — Resume Auto"))
        }
        #expect(SmartComfort.quiet(bedroom: true, sleeping: true, night: false))
        #expect(SmartComfort.quiet(bedroom: true, sleeping: false, night: true))
        #expect(!SmartComfort.quiet(bedroom: false, sleeping: true, night: true))
        #expect(SmartComfort.isNudge(["action": "comfort"]))
        #expect(!SmartComfort.isNudge(["action": "goodnight"]))
    
        }
    }
    @Test func exactScriptRoutesAndFieldsAndNoUnsupportedAutoClimate() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let values = helpers()
        for action in ComfortAction.allCases {
            let command = try #require(SmartComfort.command(action, by: "tv-living", entities: values, connected: true))
            #expect(command.domain == "script" && command.service == "turn_on" && command.entity == action.script)
            #expect(command.data["variables"]?["by"] == "tv-living")
            #expect(SmartComfort.command(action, by: "tv-living", entities: values, connected: false) == nil)
        }
        let keep = try #require(SmartComfort.command(.keepOpen, by: "phone", entities: values, connected: true))
        #expect(keep.data == ["variables": ["by": "phone", "minutes": 60]])
        let off = try #require(SmartComfort.command(.keepOff, by: "phone", entities: values, connected: true))
        #expect(off.data == ["variables": ["by": "phone", "kind": "keep_off"]])
        #expect(SmartComfort.command(.resume, by: "phone", entities: [:], connected: true) == nil)
        #expect(SmartComfort(entities: values, connected: true).advertisedAction("replan", by: "phone", entities: values, connected: true) == nil)
    
        }
    }
    @Test func proposalsAreRecheckedAgainstCurrentRangeOneStepAndPresence() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        var values = helpers()
        values["sensor.comfort_status"]?.attributes["plan"] = ["state": "suggested", "proposals": [["key": "day_temperature", "value": 72], ["key": "day_temperature", "value": 70], ["key": "comfort_auto_shadow", "value": false]]]
        let model = SmartComfort(entities: values, connected: true)
        let command = try #require(model.proposal(key: "day_temperature", value: 72, entities: values, connected: true))
        #expect(command.entities == ["input_number.day_temperature"] && command.data == ["value": 72])
        #expect(model.proposal(key: "day_temperature", value: 70, entities: values, connected: true) == nil)
        #expect(model.proposal(key: "day_temperature", value: 74, entities: values, connected: true) == nil)
        #expect(model.proposal(key: "comfort_auto_shadow", value: false, entities: values, connected: true) == nil)
        values["input_number.day_temperature"]?.state = "75"
        #expect(model.proposal(key: "day_temperature", value: 72, entities: values, connected: true) == nil)
        #expect(SmartComfort.setting(id: "input_boolean.comfort_auto_shadow", value: false, entities: values, connected: true) == nil)
    
        }
    }
    @Test func advertisedPlanActionsAndSettingBoundsFailClosed() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        var values = helpers()
        let id = "script.comfort_plan_dismiss"
        values[id] = HAEntity(entityID: id, state: "off")
        values["sensor.comfort_status"]?.attributes["plan"] = ["state": "suggested", "actions": ["dismiss": .string(id), "replan": "script.turn_everything_on"]]
        let model = SmartComfort(entities: values, connected: true)
        let command = try #require(model.advertisedAction("dismiss", by: "ipad", entities: values, connected: true, fields: ["key": "day_temperature", "value": 72]))
        #expect(command.entity == id && command.data == ["variables": ["by": "ipad", "key": "day_temperature", "value": 72]])
        #expect(model.advertisedAction("replan", by: "ipad", entities: values, connected: true) == nil)
        #expect(model.advertisedAction("dismiss", by: "ipad", entities: [:], connected: true) == nil)
        let number = "input_number.comfort_rh_high"
        values[number] = HAEntity(entityID: number, state: "60", attributes: ["min": 50, "max": 70, "step": 2])
        #expect(SmartComfort.setting(id: number, value: 62, entities: values, connected: true) != nil)
        #expect(SmartComfort.setting(id: number, value: 61, entities: values, connected: true) == nil)
        #expect(SmartComfort.setting(id: number, value: 72, entities: values, connected: true) == nil)
        #expect(SmartComfort.setting(id: number, value: 62, entities: values, connected: false) == nil)
        values["sensor.comfort_plan"] = HAEntity(entityID: "sensor.comfort_plan", state: "active", attributes: ["plan": ["periods": [["period": "day", "target_f": 72, "why": "Humid afternoon"]]]])
        values["sensor.comfort_status"]?.attributes["plan"] = .null
        #expect(SmartComfort(entities: values, connected: true).planItems.first?["text"] == "Day 72° — Humid afternoon")
    
        }
    }
    @Test func roborockMapIDsFeaturesPayloadAndMaintenanceUnits() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let response: JSONValue = ["response": [.init(Roborock.entityID): ["maps": [["flag": 0, "rooms": ["1": "Bedroom", "7": "Bedroom", "4": "Kitchen", "0": "Bad", "oops": "No"]]]]]]
        let rooms = Roborock.readRooms(response)
        #expect(rooms.map(\.id) == [1, 4, 7])
        #expect(rooms.first?.name == "Bedroom · room 1" && rooms.last?.name == "Bedroom · room 7")
        var values = [Roborock.entityID: HAEntity(entityID: Roborock.entityID, state: "docked", attributes: ["supported_features": 30524])]
        for (key, unit, amount) in [("main_brush_time_left", "s", 7200.0), ("side_brush_time_left", "min", 120), ("filter_time_left", "h", -1)] {
            let id = "sensor.test_robot_" + key
            values[id] = HAEntity(entityID: id, state: String(amount), attributes: ["unit_of_measurement": .string(unit)])
        }
        let registry = RoleRegistry(entities: values.keys.map { ["entity_id": .string($0), "device_id": "test_robot"] }, devices: [], areas: [])
        let model = Roborock(entities: values, connected: true, rooms: rooms, registry: registry)
        let command = try #require(model.command("room", room: 7))
        #expect(command.entity == Roborock.entityID && command.service == "send_command")
        #expect(command.data == ["command": "app_segment_clean", "params": [["segments": [7], "repeat": 1]]])
        #expect(model.command("room", room: 2) == nil && model.command("reset") == nil)
        #expect(model.homeLine == nil)
        #expect(model.maintenance[0].hours == 2 && model.maintenance[1].hours == 2 && model.maintenance[2].hours == -1)
        values[Roborock.entityID]?.attributes["supported_features"] = 0
        #expect(Roborock(entities: values, connected: true, rooms: rooms, registry: registry).command("start") == nil)
        values[Roborock.entityID]?.state = "returning"
        #expect(Roborock(entities: values, connected: true, registry: registry).homeLine == "Roborock · Returning to dock…")
        #expect(Roborock(entities: values, connected: false).homeLine == nil)
    
        }
    }
    @Test func countdownUsesLocalDaysAndOnlyTheExactPublicTrainingURL() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "America/New_York")!
        #expect(Training.daysUntilTest(now: ISO.parse("2030-01-04T23:59:00-05:00")!, calendar: calendar) == 20)
        #expect(Training.daysUntilTest(now: ISO.parse("2030-01-23T23:59:59-05:00")!, calendar: calendar) == 1)
        #expect(Training.daysUntilTest(now: ISO.parse("2030-01-24T00:00:00-05:00")!, calendar: calendar) == nil)
        #expect(Training.daysUntilTest(now: ISO.parse("2030-01-25T00:00:00-05:00")!, calendar: calendar) == nil)
        #expect(Training.allows(Training.continueURL))
        for text in ["retired-demo-app://play/today", "morrowdock-public://play/today?token=x", "morrowdock-public://play/today#x", "morrowdock-public://user@play/today", "morrowdock-public://play:123/today", "morrowdock-public://play/resume"] {
            #expect(!Training.allows(URL(string: text)!))
        }
    
        }
    }
}

@Suite struct QueuedScheduleTests {
    @Test func readOnlyCaptureConnectionOverridesNeverProvisionKeychain() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        var original = ConnectionConfig()
        original.haURL = "http://192.0.2.1:8123"; original.haToken = "unit-test-only"
        let env = ["OMARCHY_CAPTURE_READ_ONLY": "1", "OMARCHY_HA_URL": "http://127.0.0.1:1"]
        let capture = original.applyingEnvironment(env)
        #expect(capture.haURL == "http://127.0.0.1:1" && capture.haToken == original.haToken)
        #expect(original.haURL == "http://192.0.2.1:8123")
        #expect(!ConnectionConfig.provisionFromEnvironment(env))
    
        }
    }
    func date(_ raw: String) -> Date { ISO.parse(raw)! }
    func calendar() -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; return c }
    func helpers() -> [String: HAEntity] {
        var result: [String: HAEntity] = [:]
        for day in SleepSchedule.days {
            for (prefix, state) in [("input_datetime.launch_time_", "07:00:00"), ("input_datetime.bedtime_", "23:00:00"), ("input_boolean.launch_alarm_", "on")] {
                let id = prefix + day; result[id] = HAEntity(entityID: id, state: state)
            }
        }
        result["input_datetime.launch_override"] = HAEntity(entityID: "input_datetime.launch_override", state: SleepSchedule.clearedOverride, attributes: ["has_date": true])
        return result
    }
    @Test func groupingSplitsEveryDifferenceWithoutWrites() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        let original = helpers()
        #expect(SleepSchedule.groups(SleepSchedule.read(original, connected: true), custom: false).map(\.days.count) == [5, 1, 1])
        #expect(SleepSchedule.groups(SleepSchedule.read(original, connected: true), custom: true).count == 7)
        for (id, value) in [("input_datetime.launch_time_tuesday", "07:15:00"), ("input_datetime.bedtime_wednesday", "23:15:00"), ("input_boolean.launch_alarm_friday", "off")] {
            var changed = original; changed[id]?.state = value
            #expect(SleepSchedule.groups(SleepSchedule.read(changed, connected: true), custom: false).count == 7)
        }
        #expect(original["input_datetime.bedtime_monday"]?.state == "23:00:00")
    
        }
    }
    @Test func scheduleSummaryNamesTheNightBeforeItsWakeDaysInEveryFormat() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let values = helpers()
        let group = try #require(SleepSchedule.groups(SleepSchedule.read(values, connected: true), custom: false).first)
        #expect(group.summary(mode: .twelve) == "Mon–Fri: bed 11:00 PM the night before · wake 7:00 AM")
        #expect(group.summary(mode: .twentyFour) == "Mon–Fri: bed 23:00 the night before · wake 07:00")
        #expect(group.summary(mode: .both) == "Mon–Fri: bed 23:00 (11:00 PM) the night before · wake 07:00 (7:00 AM)")
        for mode in [ClockMode.twelve, .twentyFour, .both, .system] {
            _ = group.summary(mode: mode)
            let command = try SleepSchedule.command(entities: values, connected: true, days: group.days.map(\.id), field: .bedtime, time: ScheduleTime("23:00"))
            #expect(command.domain == "input_datetime" && command.data == ["time": "23:00:00"])
            #expect(command.entities == ScheduleDays.weekdays.days.map { "input_datetime.bedtime_" + $0 })
        }
    
        }
    }
    @Test func humanSummaryClockConversionIsIdempotentAndPreservesOtherText() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        let value = "🌙 Bed 11:00 PM · wake 07:45 · hold until 7:45 pm"
        #expect(ClockPreferences.inline(value, mode: .twelve) == "🌙 Bed 11:00 PM · wake 7:45 AM · hold until 7:45 PM")
        #expect(ClockPreferences.inline(value, mode: .twentyFour) == "🌙 Bed 23:00 · wake 07:45 · hold until 19:45")
        let both = ClockPreferences.inline(value, mode: .both)
        #expect(both == "🌙 Bed 23:00 (11:00 PM) · wake 07:45 (7:45 AM) · hold until 19:45 (7:45 PM)")
        #expect(ClockPreferences.inline(both, mode: .both) == both)
        #expect(ClockPreferences.inline(both, mode: .twentyFour) == "🌙 Bed 23:00 · wake 07:45 · hold until 19:45")
        #expect(ClockPreferences.inline("00:00 · 12:00 · 23:59:01", mode: .twelve) == "12:00 AM · 12:00 PM · 11:59:01 PM")
        #expect(ClockPreferences.inline("Pay water bill 09:00 − 45 min", mode: .twelve) == "Pay water bill 9:00 AM − 45 min")
        let untouched = "T-01:30 · T+02:45 · T−03:15 · 24:00 · 13:00 PM · 2026-11-14T07:45:00Z · https://example.com/07:45"
        #expect(ClockPreferences.inline(untouched, mode: .both) == untouched)
    
        }
    }
    @Test func groupedPayloadAndPrevalidation() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        var values = helpers()
        let weekdays = Array(SleepSchedule.days.prefix(5))
        let command = try SleepSchedule.command(entities: values, connected: true, days: weekdays, field: .bedtime, time: ScheduleTime("22:45:00"))
        #expect(command.domain == "input_datetime" && command.service == "set_datetime")
        #expect(command.entities == weekdays.map { "input_datetime.bedtime_" + $0 })
        #expect(command.data == ["time": "22:45:00"])
        #expect(!command.isConfirmed(by: values))
        var confirmed = values
        for id in command.entities { confirmed[id]?.state = "22:45:00" }
        #expect(command.isConfirmed(by: confirmed))
        confirmed[command.entities.last!]?.state = "unavailable"
        #expect(!command.isConfirmed(by: confirmed))
        let boolean = try SleepSchedule.command(entities: values, connected: true, days: weekdays, field: .enabled, enabled: false)
        #expect(boolean.service == "turn_off" && boolean.entities.count == 5 && boolean.data.isEmpty)
        #expect(throws: HAError.self) { try SleepSchedule.command(entities: values, connected: false, days: weekdays, field: .bedtime, time: ScheduleTime("23:00")) }
        values["input_datetime.bedtime_friday"] = nil
        #expect(throws: HAError.self) { try SleepSchedule.command(entities: values, connected: true, days: weekdays, field: .bedtime, time: ScheduleTime("23:00")) }
        #expect(throws: HAError.self) { try SleepSchedule.command(entities: values, connected: true, days: ["monday", "monday"], field: .enabled, enabled: true) }
        let offline = SleepSchedule.read(values, connected: false)
        #expect(offline.allSatisfy { !$0.ready })
    
        }
    }
    @Test func overrideHasTomorrowDateOrSentinelAndNeverWeeklyTargets() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let values = helpers()
        let command = try SleepSchedule.overrideCommand(entities: values, connected: true, time: ScheduleTime("07:45"), now: date("2026-11-14T23:30:00-05:00"), calendar: calendar())
        #expect(command.entities == ["input_datetime.launch_override"])
        #expect(command.data == ["datetime": "2026-11-15 07:45:00"])
        #expect(try SleepSchedule.overrideCommand(entities: values, connected: true, time: nil).data == ["datetime": .string(SleepSchedule.clearedOverride)])
        #expect(throws: HAError.self) { try SleepSchedule.overrideCommand(entities: [:], connected: true, time: nil) }
    
        }
    }
    @Test func shortcutSelectionsOnlyWriteTheirWeeklyFieldAndNeverRunGoodnight() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let values = helpers()
        #expect(ScheduleDays.weekdays.days == ["monday", "tuesday", "wednesday", "thursday", "friday"])
        #expect(ScheduleDays.everyDay.days == SleepSchedule.days)
        for selection in ScheduleDays.allCases {
            if selection != .weekdays && selection != .everyDay { #expect(selection.days == [selection.rawValue]) }
            for (field, prefix) in [(ScheduleField.wake, "input_datetime.launch_time_"), (.bedtime, "input_datetime.bedtime_"), (.enabled, "input_boolean.launch_alarm_")] {
                let command = try SleepSchedule.command(entities: values, connected: true, days: selection.days, field: field, time: ScheduleTime("07:45"), enabled: false)
                #expect(command.entities == selection.days.map { prefix + $0 })
                #expect(command.domain == (field == .enabled ? "input_boolean" : "input_datetime"))
                #expect(command.service == (field == .enabled ? "turn_off" : "set_datetime"))
                #expect(command.data == (field == .enabled ? [:] : ["time": "07:45:00"]))
                #expect(!command.entities.contains("input_datetime.launch_override"))
                #expect(!command.entities.contains("input_boolean.launch_alarm_enabled"))
            }
        }
        var missing = values
        missing["input_datetime.bedtime_friday"] = nil
        #expect(throws: HAError.self) { try SleepSchedule.command(entities: missing, connected: true, days: ScheduleDays.weekdays.days, field: .bedtime, time: ScheduleTime("23:00")) }
    
        }
    }
    @Test func shortcutTimeDiscardsDateAndSecondsAndKeepsChosenClockTime() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let c = calendar()
        for raw in ["2026-03-08T07:45:52-04:00", "2026-11-01T07:45:12-05:00"] {
            let time = try #require(ScheduleTime(clock: date(raw), calendar: c))
            #expect(time.wire == "07:45:00")
            let command = try SleepSchedule.command(entities: helpers(), connected: true, days: ScheduleDays.weekdays.days, field: .wake, time: time)
            #expect(command.data["datetime"] == nil && command.data["time"] == "07:45:00")
        }
        #expect(ScheduleTime(clock: date("2026-11-16T00:00:43-05:00"), calendar: c)?.wire == "00:00:00")
    
        }
    }
    @Test func scheduleRequestCarriesOneArrayAndFailureNeverConfirmsOldValues() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let command = try SleepSchedule.command(entities: helpers(), connected: true, days: Array(SleepSchedule.days.prefix(5)), field: .wake, time: ScheduleTime("07:45"))
        var body = command.data
        body["entity_id"] = .array(command.entities.map(JSONValue.string))
        let client = HAClient(HAConnection(baseURL: URL(string: "http://127.0.0.1:1")!, token: "test-only"))
        let request = client.request("services/\(command.domain)/\(command.service)", method: "POST", body: .object(body))
        let payload = try JSONValue.parse(#require(request.httpBody))
        #expect(request.url?.path == "/api/services/input_datetime/set_datetime")
        #expect(payload["entity_id"].array.count == 5 && payload["time"] == "07:45:00")
        #expect(!command.isConfirmed(by: helpers()))
    
        }
    }
    @Test func nightBeforeAfterMidnightAndDSTOpportunity() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        let c = calendar()
        let wake = date("2026-11-16T07:00:00-05:00")
        #expect(SleepSchedule.bedAt(wake: wake, bedtime: ScheduleTime("23:00")!, calendar: c) == date("2026-11-15T23:00:00-05:00"))
        #expect(SleepSchedule.bedAt(wake: wake, bedtime: ScheduleTime("01:00")!, calendar: c) == date("2026-11-16T01:00:00-05:00"))
        #expect(SleepSchedule.opportunity(wake: date("2026-03-08T07:00:00-04:00"), bedtime: ScheduleTime("23:00")!, calendar: c) == "7h")
        #expect(SleepSchedule.opportunity(wake: date("2026-11-01T07:00:00-05:00"), bedtime: ScheduleTime("23:00")!, calendar: c) == "9h")
    
        }
    }
    func row(_ id: String, _ value: String, _ at: String) -> JSONValue { ["entity_id": .string(id), "state": .string(value), "last_changed": .string(at)] }
    @Test func goodnightUsesHistoricalTargetDeduplicatesAndIgnoresSleepOrBedEvents() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let rows = [row("script.goodnight", "off", "2026-11-15T20:00:00-05:00"),
                    row("input_datetime.bedtime_monday", "22:30:00", "2026-11-15T21:00:00-05:00"),
                    row("script.goodnight", "on", "2026-11-15T23:00:00-05:00"),
                    row("script.goodnight", "off", "2026-11-15T23:01:00-05:00"),
                    row("script.goodnight", "on", "2026-11-15T23:05:00-05:00"),
                    row("input_boolean.sleep_mode", "on", "2026-11-15T23:06:00-05:00"),
                    row("script.back_to_bed", "on", "2026-11-16T08:00:00-05:00"),
                    row("input_datetime.bedtime_monday", "23:30:00", "2026-11-16T10:00:00-05:00")]
        let morning = try #require(WakeMorning(["id": "2026-11-16T07:00", "liftoff": "07:00", "outcome": "up"]))
        let records = GoodnightHistory.records(rows: rows, current: helpers(), mornings: [morning], now: date("2026-11-17T12:00:00Z"), calendar: calendar())
        #expect(records.count == 1 && records[0].id == "2026-11-16")
        #expect(records[0].target == ScheduleTime("22:30") && records[0].deltaMinutes == 35)
        #expect(GoodnightHistory.records(rows: [rows[2]], current: helpers(), mornings: [morning]).isEmpty)
    
        }
    }
    @Test func oldNightsNeverBorrowTodaysTarget() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        let at = date("2026-11-15T23:00:00-05:00")
        var current = helpers()
        current["input_datetime.bedtime_monday"]?.lastChanged = at.addingTimeInterval(86400)
        #expect(GoodnightHistory.historicalTime(id: "input_datetime.bedtime_monday", at: at, rows: [], current: current) == nil)
        current["input_datetime.bedtime_monday"]?.lastChanged = at.addingTimeInterval(-3600)
        #expect(GoodnightHistory.historicalTime(id: "input_datetime.bedtime_monday", at: at, rows: [], current: current) == ScheduleTime("23:00"))
        #expect(GoodnightHistory.historicalTime(id: "input_datetime.bedtime_monday", at: at, rows: [row("input_datetime.bedtime_monday", "unavailable", ISO.string(at))], current: current) == nil)
    
        }
    }
    @Test func clockHouseFallbackOverridesBothAndCanonicalWire() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        #expect(ClockOverride.resolve(.house, house: "both", reachable: true) == .both)
        #expect(ClockOverride.resolve(.house, house: "24h", reachable: true) == .twentyFour)
        #expect(ClockOverride.resolve(.house, house: "24h", reachable: false) == .twelve)
        #expect(ClockOverride.resolve(.house, house: "system", reachable: true) == .twelve)
        for override in ClockOverride.allCases where override != .house {
            #expect(ClockOverride.resolve(override, house: "12h", reachable: false).rawValue == override.rawValue)
        }
        let parts = ClockPreferences.parts(hour: 7, minute: 45, mode: .both)
        #expect(parts.primary == "07:45" && parts.secondary == "7:45 AM" && parts.text == "07:45 (7:45 AM)")
        #expect(ClockPreferences.parts(hour: 0, minute: 0, mode: .twelve).primary == "12:00 AM")
        #expect(ClockPreferences.parts(hour: 12, minute: 0, mode: .twelve).primary == "12:00 PM")
        #expect(ClockPreferences.parts(date("2026-11-15T07:45:12-05:00"), mode: .twelve, seconds: true, zone: calendar().timeZone).primary == "7:45:12 AM")
        #expect(ScheduleTime("07:45")?.wire == "07:45:00")
        #expect(ScheduleTime("25:00") == nil && ScheduleTime("07:60") == nil)
    
        }
    }
    @Test func houseClockWritesOnlySelectAndWaitsForAuthoritativeState() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let id = HouseClock.helperID
        var helpers = [id: HAEntity(entityID: id, state: "12h", attributes: ["options": ["12h", "24h", "both"]])]
        for mode in [ClockMode.twelve, .twentyFour, .both] {
            let command = try HouseClock.command(mode, entities: helpers, connected: true)
            #expect(command.domain == "input_select" && command.service == "select_option")
            #expect(command.entities == ["input_select.time_format"] && command.data == ["option": .string(mode.rawValue)])
            if mode != .twelve { #expect(!command.isConfirmed(by: helpers)) }
        }
        let both = try HouseClock.command(.both, entities: helpers, connected: true)
        helpers[id]?.state = "both"
        #expect(both.isConfirmed(by: helpers))
        #expect(throws: HAError.self) { try HouseClock.command(.system, entities: helpers, connected: true) }
        #expect(throws: HAError.self) { try HouseClock.command(.twelve, entities: helpers, connected: false) }
        #expect(throws: HAError.self) { try HouseClock.command(.twelve, entities: [:], connected: true) }
        helpers[id]?.attributes["options"] = ["12h"]
        #expect(throws: HAError.self) { try HouseClock.command(.twentyFour, entities: helpers, connected: true) }
    
        }
    }
    @MainActor @Test func comfortExactHelpersBoundsStepsAndNoThermostatCommand() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        var values: [String: HAEntity] = [:]
        for period in ComfortSchedule.periods {
            let id = "input_number.\(period)_temperature"
            values[id] = HAEntity(entityID: id, state: "73", attributes: ["min": 60, "max": 80, "step": 1])
        }
        values[ComfortSchedule.switchID] = HAEntity(entityID: ComfortSchedule.switchID, state: "on")
        #expect(ComfortSchedule.enabled(false, entities: values)?.service == "turn_off")
        let command = try #require(ComfortSchedule.target(74, period: "wake", entities: values))
        #expect(command.domain == "input_number" && command.entity == "input_number.wake_temperature" && command.data == ["value": 74])
        #expect(ComfortSchedule.target(81, period: "day", entities: values) == nil)
        #expect(ComfortSchedule.target(73.5, period: "night", entities: values) == nil)
        #expect(ComfortSchedule.target(.nan, period: "wake", entities: values) == nil)
        values["input_number.wake_temperature"] = nil
        values["input_number.wake_temperature_2"] = HAEntity(entityID: "input_number.wake_temperature_2", state: "74", attributes: ["min": 50, "max": 90, "step": 1])
        #expect(ComfortSchedule.target(74, period: "wake", entities: values) == nil)
        #expect(HomeStore.internalScripts.contains("script.comfort_apply"))
        values["input_datetime.day_temperature_time"] = HAEntity(entityID: "input_datetime.day_temperature_time", state: "11:00:00")
        let timeCommand = try #require(ComfortSchedule.dayStarts(ScheduleTime("11:45")!, entities: values))
        #expect(timeCommand.entity == "input_datetime.day_temperature_time" && timeCommand.data == ["time": "11:45:00"])
        values["input_number.night_temperature"]?.state = "69"
        values["input_number.wake_temperature"] = HAEntity(entityID: "input_number.wake_temperature", state: "74", attributes: ["min": 50, "max": 90, "step": 1])
        let summary = try #require(ComfortSchedule.summary(entities: values))
        #expect(summary == "Night 69° · Wake 74° · Day 73° from \(ScheduleTime("11:00")!.label)")
        values["input_number.day_temperature"] = nil
        #expect(ComfortSchedule.summary(entities: values) == nil)
    
        }
    }
    func apple(_ rates: [Double], now: Date, dry: Bool = false) -> JSONValue {
        ["source": "apple", "as_of": .string(ISO.string(now)), "summary": dry ? .null : .string("Rain starting ~\(ISO.string(now.addingTimeInterval(60))) · light"),
         "attribution_url": "https://weatherkit.apple.com/legal-attribution.html",
         "minutes": .array(rates.enumerated().map { ["t": .string(ISO.string(now.addingTimeInterval(Double($0.offset) * 60))), "intensity_mm_h": .number($0.element), "chance": 0.8] })]
    }
    @Test func appleRainConvertsRateLocalizesIntervalsExpiresAndCreditsDry() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let now = date("2026-11-14T09:00:00Z")
        let rain = try AppleRainAdapter.parse(apple([0, 0.4, 4, 16, 16.1], now: now), now: now)
        #expect(rain.points.map(\.wet) == [false, true, true, true, true])
        #expect(rain.points.map(\.intensity) == [nil, "light", "moderate", "moderate", "heavy"])
        #expect(rain.message?.hasPrefix("Rain starting ~") == true && rain.points[1].probability == 80)
        #expect(!rain.usable(now: now.addingTimeInterval(301)))
        let dry = try AppleRainAdapter.parse(apple([0, 0], now: now, dry: true), now: now)
        #expect(dry.message == "No rain in the next hour" && dry.attributionURL != nil)
        var invalid = apple([0, 0], now: now).object
        invalid["attribution_url"] = "http://example.com/"
        #expect(throws: HAError.self) { try AppleRainAdapter.parse(.object(invalid), now: now) }
        #expect(throws: HAError.self) { try AppleRainAdapter.parse(apple([0, 0], now: now.addingTimeInterval(-901)), now: now) }
    
        }
    }
    @Test func appleReplaysNeverExtendFirstDeliveryAndGapsFailClosed() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let now = date("2026-11-14T09:00:00Z")
        let document = apple(Array(repeating: 0, count: 60), now: now, dry: true)
        var tracker = RainDeliveryTracker()
        let first = try tracker.accept(document, now: now)
        let replay = try tracker.accept(document, now: now.addingTimeInterval(240))
        #expect(first.expiresAt == replay.expiresAt)
        #expect(throws: HAError.self) { try tracker.accept(document, now: now.addingTimeInterval(301)) }
        var gapped = document.object
        var minutes = document["minutes"].array; minutes.remove(at: 2); gapped["minutes"] = .array(minutes)
        #expect(throws: HAError.self) { try AppleRainAdapter.parse(.object(gapped), now: now) }
        var invalid = document.object; minutes = document["minutes"].array
        var point = minutes[0].object; point["chance"] = 1.1; minutes[0] = .object(point); invalid["minutes"] = .array(minutes)
        #expect(throws: HAError.self) { try AppleRainAdapter.parse(.object(invalid), now: now) }
    
        }
    }
    private actor Fallback: RainNowcastProviding {
        var calls = 0
        func forecast(home: GeoPoint, now: Date) -> RainNowcast { calls += 1; return RainNowcast(fetchedAt: now, source: "mock fallback", resolutionMinutes: 15, points: []) }
    }
    @Test func dryAppleDoesNotFallbackButUnavailableAndErrorsDo() async throws {
        try await RolesStore.$scopedSource.withValue(syntheticParityRoles) { () async throws -> Void in

        let now = date("2026-11-14T09:00:00Z"), document = apple([0, 0], now: date("2026-11-14T09:00:00Z"), dry: true)
        let fallback = Fallback(), home = GeoPoint(latitude: 29, longitude: -81)
        #expect(try await HouseRainNowcast(fetch: { document }, fallback: fallback).forecast(home: home, now: now).source == "Apple Weather")
        #expect(await fallback.calls == 0)
        #expect(try await HouseRainNowcast(fetch: { ["source": "apple", "unavailable": true] }, fallback: fallback).forecast(home: home, now: now).source == "mock fallback")
        _ = try await HouseRainNowcast(fetch: { throw HAError.http(503) }, fallback: fallback).forecast(home: home, now: now)
        #expect(await fallback.calls == 2)
    
        }
    }
    @Test func hubSummaryWinsOverMinuteInterpretationAndLocalizesOnlyISOClocks() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let now = date("2026-11-14T09:00:00Z")
        var value = apple(Array(repeating: 0, count: 60), now: now).object
        let text = "Rain for the next 17 min, ending ~2026-11-14T09:17:00Z"
        value["summary"] = .string(text)
        var tracker = RainDeliveryTracker()
        let model = try tracker.accept(.object(value), now: now)
        #expect(model.points.allSatisfy { !$0.wet })
        #expect(model.authoritativeSummary == text && model.summary(now: now) == AppleRainAdapter.localizedSummary(text))
        let zone = TimeZone(secondsFromGMT: 0)!
        #expect(AppleRainAdapter.localizedSummary(text, mode: .twelve, zone: zone) == "Rain for the next 17 min, ending ~9:17 AM")
        #expect(AppleRainAdapter.localizedSummary(text, mode: .twentyFour, zone: zone) == "Rain for the next 17 min, ending ~09:17")
        #expect(AppleRainAdapter.localizedSummary(text, mode: .both, zone: zone) == "Rain for the next 17 min, ending ~09:17 (9:17 AM)")
        value["summary"] = .null
        #expect(try AppleRainAdapter.parse(.object(value), now: now).summary(now: now) == "No rain in the next hour")
        value["summary"] = ""
        #expect(try AppleRainAdapter.parse(.object(value), now: now).summary(now: now) == nil)
    
        }
    }
    @Test func summaryAndMinuteTypesAreValidatedBeforeFallback() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let now = date("2026-11-14T09:00:00Z")
        var value = apple([0, 1], now: now).object
        value["summary"] = 42
        #expect(throws: HAError.self) { try AppleRainAdapter.parse(.object(value), now: now) }
        value = apple([0, 1], now: now).object
        var points = value["minutes"]!.array
        var point = points[0].object; point["chance"] = "0.8"; points[0] = .object(point); value["minutes"] = .array(points)
        #expect(throws: HAError.self) { try AppleRainAdapter.parse(.object(value), now: now) }
    
        }
    }
}

@Suite struct HouseWeatherParityTests {
    let now = ISO.parse("2026-11-14T09:00:00Z")!
    func parent(_ id: String, temperature: Double) -> HAEntity {
        HAEntity(entityID: id, state: "sunny", attributes: ["temperature": .number(temperature), "temperature_unit": "°F", "apparent_temperature": .number(temperature + 1), "supported_features": 3], lastUpdated: now)
    }
    func base() -> Weather { Weather(temperature: 10, unit: "°C", condition: "Cloudy", symbol: "cloud", high: 20, low: 5, isDay: true, sunrise: nil, sunset: nil, source: "Open-Meteo", hours: [.init(time: now.addingTimeInterval(1800), temperature: 12, rainChance: 20, symbol: "cloud")]) }
    @Test func sourceOrderUsesActualAvailabilityFreshnessAndUnits() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let accu = parent(HouseWeather.entities[0], temperature: 68)
        let apple = parent(HouseWeather.entities[1], temperature: 77)
        var values = [accu.id: accu, apple.id: apple]
        let first = try #require(HouseWeather.select(entities: values, supplement: base(), now: now))
        #expect(first.currentSource == "AccuWeather" && first.temperature == 20 && first.feelsLikeLabel == "RealFeel")
        values[accu.id]?.state = "unavailable"
        let second = try #require(HouseWeather.select(entities: values, supplement: base(), now: now))
        #expect(second.currentSource == "Apple Weather" && second.temperature == 25 && second.feelsLikeLabel == "Feels like" && second.usesAppleWeather)
        values[apple.id]?.lastUpdated = now.addingTimeInterval(-5401)
        let third = try #require(HouseWeather.select(entities: values, supplement: base(), now: now))
        #expect(third.source == "Open-Meteo" && !third.usesAppleWeather)
        values[apple.id]?.lastUpdated = now.addingTimeInterval(301)
        #expect(HouseWeather.select(entities: values, supplement: nil, now: now) == nil)
    
        }
    }
    @Test func independentSectionsUseAppleThenOpenMeteoAndRetainAttribution() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let accu = parent(HouseWeather.entities[0], temperature: 68), apple = parent(HouseWeather.entities[1], temperature: 77)
        var values = [accu.id: accu, apple.id: apple]
        values[accu.id]?.attributes["apparent_temperature"] = .null
        let rows: JSONValue = [["datetime": "2026-11-14T09:30:00Z", "temperature": 86, "condition": "rainy", "precipitation_probability": 60]]
        let key = HouseWeather.cacheKey(entity: apple.id, kind: "hourly")
        var caches = [key: HAWeatherForecast(origin: "home", observedAt: now, rows: rows, unit: "°F")]
        let model = try #require(HouseWeather.select(entities: values, supplement: base(), forecasts: caches, now: now))
        #expect(model.currentSource == "AccuWeather" && model.hourlySource == "Apple Weather" && model.dailySource == "Open-Meteo")
        #expect(model.hours.first?.temperature == 30 && model.high == 20 && model.usesAppleWeather)
        #expect(model.feelsLikeLabel == "Feels like" && model.feelsLikeSource == "Apple Weather")
        #expect(model.source.contains("hourly: Apple Weather") && model.source.contains("high/low: Open-Meteo"))
        caches[key]?.available = false
        let failed = try #require(HouseWeather.select(entities: values, supplement: base(), forecasts: caches, now: now))
        #expect(failed.hours.first?.temperature == 12 && failed.hourlySource == "Open-Meteo")
        #expect(failed.usesAppleWeather) // Apple feels-like still requires attribution with no Apple rain feed.
    
        }
    }
    @Test func subscriptionsAndCacheKeysNeverCrossEntitiesOrTypes() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let accu = parent(HouseWeather.entities[0], temperature: 68), apple = parent(HouseWeather.entities[1], temperature: 77)
        #expect(HouseWeather.subscriptions(for: accu).map(\.id) == [1000, 1001])
        #expect(HouseWeather.subscriptions(for: apple).map(\.id) == [1002, 1003])
        #expect(HouseWeather.subscription(1002)?.entity == apple.id && HouseWeather.subscription(1003)?.kind == "hourly")
        #expect(HouseWeather.subscription(9) == nil)
        let keys = HouseWeather.entities.flatMap { id in ["hourly", "daily"].map { HouseWeather.cacheKey(entity: id, kind: $0) } }
        #expect(Set(keys).count == 4)
        var unavailable = apple; unavailable.state = "unavailable"
        #expect(HouseWeather.subscriptions(for: unavailable).isEmpty)
    
        }
    }
    @Test func cachedUnitChangesDoNotBorrowForecastsOrRenewReplays() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let apple = parent(HouseWeather.entities[1], temperature: 77)
        let rows: JSONValue = [["datetime": "2026-11-14T09:30:00Z", "temperature": 20, "condition": "sunny"]]
        let cache = HAWeatherForecast(origin: "home", observedAt: now.addingTimeInterval(-21601), rows: rows, unit: "°C")
        #expect(cache.observing(rows, at: now, unit: "°C").observedAt == cache.observedAt)
        #expect(!cache.observing(rows, at: now, unit: "°C").isFresh(now: now))
        #expect(cache.observing(rows, at: now, unit: "°F").observedAt == now)
        let key = HouseWeather.cacheKey(entity: apple.id, kind: "hourly")
        let invalid = HAWeatherForecast(origin: "home", observedAt: now, rows: rows, unit: "K")
        let selected = try #require(HouseWeather.select(entities: [apple.id: apple], supplement: base(), forecasts: [key: invalid], now: now))
        #expect(selected.hourlySource == "Open-Meteo" && selected.hours.first?.temperature == 12)
        let old = base()
        #expect(try JSONDecoder().decode(Weather.self, from: JSONEncoder().encode(old)) == old)
    
        }
    }
}

@Suite struct RevisionTwoTests {
    private func calendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    private func date(_ text: String) -> Date { ISO.parse(text)! }
    @Test func tomorrowOverrideNeverWritesWeekday() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        let calls = WakeSchedule.calls(time: DateComponents(hour: 8, minute: 15), enabled: true, day: date("2026-11-15T00:00:00Z"), calendar: calendar())
        #expect(calls.count == 2)
        #expect(calls[0].entity == "input_datetime.launch_override")
        #expect(calls[0].data["datetime"] == "2026-11-15 08:15:00")
        #expect(!calls.contains { $0.entity.contains("launch_time") || $0.entity == "input_boolean.launch_alarm_sunday" })
        #expect(calls[1].entity == "input_boolean.launch_alarm_enabled" && calls[1].service == "turn_on")
        #expect(WakeSchedule.calls(time: nil, enabled: false).map(\.entity) == ["input_boolean.launch_alarm_enabled"])
    
        }
    }
    @Test func sharedResolverShowsOverrideAndPreservesWeeklyTime() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        var entities = Dictionary(uniqueKeysWithValues: [
            HAEntity(entityID: "input_datetime.launch_time_sunday", state: "09:00:00"),
            HAEntity(entityID: "input_boolean.launch_alarm_sunday", state: "on"),
            HAEntity(entityID: "input_boolean.launch_alarm_enabled", state: "on"),
            HAEntity(entityID: "input_datetime.launch_override", state: "2026-11-15T08:15:00Z")
        ].map { ($0.entityID, $0) })
        let now = date("2026-11-14T21:00:00Z")
        let alarm = WakeSchedule.next(entities: entities, now: now, calendar: calendar())
        #expect(alarm.hour == 8 && alarm.minute == 15 && alarm.enabled)
        #expect(alarm.date == date("2026-11-15T08:15:00Z"))
        #expect(entities["input_datetime.launch_time_sunday"]?.state == "09:00:00")
        entities["input_datetime.launch_override"] = HAEntity(entityID: "input_datetime.launch_override", state: "2026-11-08T08:15:00Z")
        #expect(WakeSchedule.next(entities: entities, now: now, calendar: calendar()).hour == 9)
    
        }
    }
    @MainActor @Test func briefingDefaultAndEverySharedOption() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        #expect(HomeStore().briefingDuration == .two)
        let wake = date("2026-11-14T09:00:00Z")
        #expect(BriefingDuration.one.end(wake: wake) == wake.addingTimeInterval(3600))
        #expect(BriefingDuration.two.end(wake: wake) == wake.addingTimeInterval(7200))
        #expect(BriefingDuration.three.end(wake: wake) == wake.addingTimeInterval(10800))
        #expect(BriefingDuration.noon.end(wake: wake, calendar: calendar()) == date("2026-11-14T12:00:00Z"))
        #expect(BriefingDuration.allCases.map(\.rawValue) == ["1", "2", "3", "noon"])
    
        }
    }
    @Test func everyBriefingUsesSharedDurationWithoutRestartingWakeDeadline() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        let opened = date("2026-11-14T10:00:00Z")
        #expect(BriefingDuration.two.expiry(wakeDeadline: nil, openedAt: opened) == opened.addingTimeInterval(7200))
        #expect(BriefingDuration.one.expiry(wakeDeadline: nil, openedAt: opened) == opened.addingTimeInterval(3600))
        #expect(BriefingDuration.three.expiry(wakeDeadline: nil, openedAt: opened) == opened.addingTimeInterval(10800))
        #expect(BriefingDuration.noon.expiry(wakeDeadline: nil, openedAt: opened, calendar: calendar()) == date("2026-11-14T12:00:00Z"))
        let originalDeadline = date("2026-11-14T11:00:00Z")
        #expect(BriefingDuration.three.expiry(wakeDeadline: originalDeadline, openedAt: opened) == originalDeadline)
        #expect(BriefingDuration.two.expiry(wakeDeadline: originalDeadline, openedAt: opened.addingTimeInterval(7200)) == originalDeadline)
    
        }
    }
    @Test func wireVocabularyMigratesLegacyAndRespectsExplicitHiding() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let legacy = ScreenPrefs.normalizedTiles(["launch", "weather", "scenes", "orbit", "wire", "manifest"])
        #expect(legacy.first == "now")
        #expect(Set(legacy) == Set(ScreenPrefs.allTiles))
        var canonical = ScreenPrefs(homeTiles: ["now", "weather", "sleep"])
        canonical.toggleTile("weather")
        canonical.toggleTile("now")
        let roundTrip = try JSONDecoder().decode(ScreenPrefs.self, from: JSONEncoder().encode(canonical))
        #expect(roundTrip.homeTiles == ["now", "sleep"])
        #expect(!legacy.contains("launch") && !legacy.contains("scenes") && !legacy.contains("orbit"))
    
        }
    }
    @Test func tomorrowAgendaAtTwentyAndAfterLastEvent() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        let morning = date("2026-11-14T09:00:00Z")
        let event = AgendaEvent(id: "today", title: "Today", start: morning, end: morning.addingTimeInterval(3600), source: "test")
        let tomorrow = AgendaEvent(id: "tomorrow", title: "Tomorrow", start: morning.addingTimeInterval(86400), end: morning.addingTimeInterval(90000), source: "test")
        #expect(!ParityRules.tomorrowLeads([event], now: morning, calendar: calendar()))
        #expect(ParityRules.tomorrowLeads([event], now: morning.addingTimeInterval(3600), calendar: calendar()))
        #expect(ParityRules.agenda([event, tomorrow], now: date("2026-11-14T21:00:00Z"), calendar: calendar()).map(\.id) == ["tomorrow"])
    
        }
    }
    @Test func flightDirectorWindowAndRoomPrivacy() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        let now = date("2026-11-14T09:00:00Z")
        let launch = Launch(id: "flight", name: "Launch", rocket: "Vehicle", mission: "Mission", provider: "Provider", net: now, status: "Go")
        #expect(ParityRules.flightDirector(launch, now: now.addingTimeInterval(-3600)))
        #expect(ParityRules.flightDirector(launch, now: now.addingTimeInterval(1200)))
        #expect(!ParityRules.flightDirector(launch, now: now.addingTimeInterval(1201)))
        #expect(ParityRules.roomName("Bathroom Bathroom Sonos") == "Bathroom Sonos")
        #expect(ParityRules.roomName("Living Room Living Room Sonos") == "Living Room Sonos")
        #expect(ParityRules.roomName("Bedroom TV Bedroom TV (Cast)") == "Bedroom TV (Cast)")
        #expect(ParityRules.roomLabel("Bedroom (2) Bedroom Apple TV") == "Bedroom")
    
        }
    }
    @Test func appliancePayloadsAreBoundedAndExplicit() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let thermostat = HAEntity(entityID: "climate.thermostat", state: "heat", attributes: ["hvac_modes": ["off", "heat", "cool", "heat_cool"], "temperature": 70, "min_temp": 45, "max_temp": 95])
        let command = try #require(HouseCommand.temperature(72, entity: thermostat))
        #expect(command.domain == "climate" && command.service == "set_temperature" && command.data["temperature"] == 72)
        #expect(HouseCommand.temperature(96, entity: thermostat) == nil)
        #expect(HouseCommand.temperature(.nan, entity: thermostat) == nil)
        #expect(HouseCommand.mode("auto", entity: thermostat) == nil)
        #expect(HouseCommand.mode("heat_cool", entity: thermostat) == nil)
        #expect(HouseCommand.temperature(72, entity: HAEntity(entityID: "climate.thermostat", state: "off", attributes: ["min_temp": 45, "max_temp": 95])) == nil)
        #expect(HouseCommand.mode("cool", entity: thermostat)?.data["hvac_mode"] == "cool")
        let vacuum = HAEntity(entityID: "vacuum.test_robot", state: "docked")
        #expect(HouseCommand.vacuum("return_to_base", entity: vacuum)?.service == "return_to_base")
        #expect(HouseCommand.vacuum("launch_alarm", entity: vacuum) == nil)
    
        }
    }
    @Test func climatePreferencesOnlyWriteSharedHelpers() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let preference = ClimatePreference.night
        let entities = [preference.enabledID: HAEntity(entityID: preference.enabledID, state: "off"),
                        preference.temperatureID: HAEntity(entityID: preference.temperatureID, state: "70", attributes: ["min": 50, "max": 90])]
        let enabled = try #require(preference.enabled(true, entities: entities))
        #expect(enabled.domain == "input_boolean" && enabled.service == "turn_on")
        let target = try #require(preference.target(71, entities: entities))
        #expect(target.entity == "input_number.night_temperature" && target.data["value"] == 71)
        #expect(preference.target(91, entities: entities) == nil)
        #expect(preference.target(.nan, entities: entities) == nil)
        #expect(ClimatePreference.wake.target(70, entities: entities) == nil)
        #expect(ClimatePreference.wake.enabledID == "input_boolean.wake_climate_enabled")
    
        }
    }
    @Test func lightRequestsUseReportedWarmestColor() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let light = HAEntity(entityID: "light.kitchen", state: "off", attributes: ["min_color_temp_kelvin": 2700, "max_color_temp_kelvin": 6500])
        #expect(HouseCommand.warmLight(light, brightness: 80)?.data == ["color_temp_kelvin": 2700, "brightness_pct": 80])
        let legacy = HAEntity(entityID: "light.legacy", state: "on", attributes: ["max_mireds": 500])
        #expect(HouseCommand.warmLight(legacy)?.data["color_temp_kelvin"] == 2000)
        #expect(HouseCommand.warmLight(HAEntity(entityID: "light.dimmer", state: "off"))?.data.isEmpty == true)
    
        }
    }
    @Test func accuWeatherPrefersRealHAAndKeepsForecastSourceHonest() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let entity = HAEntity(entityID: "weather.test_primary", state: "sunny", attributes: ["attribution": "Data provided by AccuWeather", "temperature": 54, "apparent_temperature": 53.4, "temperature_unit": "°F"], lastUpdated: .now)
        let weather = try #require(AccuWeather.weather(entities: [entity.id: entity], supplement: nil))
        #expect(weather.temperature == 54 && weather.feelsLike == 53.4)
        #expect(weather.source == "AccuWeather" && weather.high == nil && weather.feelsLikeLabel == "RealFeel")
        #expect(AccuWeather.weather(entities: [:], supplement: nil) == nil)
        #expect(AccuWeather.locationURL(home: GeoPoint(latitude: 29, longitude: -81))?.host == "www.accuweather.com")
        #expect(AccuWeather.locationURL(home: nil)?.absoluteString == "https://www.accuweather.com/")
        #expect(AccuWeather.locationURL(home: GeoPoint(latitude: 91, longitude: -81))?.absoluteString == "https://www.accuweather.com/")
    
        }
    }
    private func rain(_ amounts: [Double], now: Date) -> JSONValue {
        ["minutely_15": ["time": .array(amounts.indices.map { .number(now.addingTimeInterval(Double($0 + 1) * 900).timeIntervalSince1970) }), "precipitation": .array(amounts.map(JSONValue.number))]]
    }
    @Test func rainThresholdAndIntensity() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let now = date("2026-11-14T09:00:00Z")
        #expect(try RainNowcast.parse(rain([0, 0.09, 0], now: now), now: now).message == nil)
        for (amount, intensity) in [(0.1, "light"), (0.99, "light"), (1.0, "moderate"), (4.0, "moderate"), (4.1, "heavy")] {
            #expect(try RainNowcast.parse(rain([0, amount, 0], now: now), now: now).message?.hasSuffix(intensity) == true)
        }
    
        }
    }
    @Test func rainingNowEndingAndUnknownEnd() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let now = date("2026-11-14T09:00:00Z")
        #expect(try RainNowcast.parse(rain([0.2, 0.4, 0], now: now), now: now).message?.contains("next 30 min, ending") == true)
        #expect(try RainNowcast.parse(rain([0.2, 0.4], now: now), now: now).message == nil)
        #expect(throws: HAError.self) { try RainNowcast.parse(.null, now: now) }
    
        }
    }
    @Test func ascentHonorsUnavailableAndLabelsEstimates() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        #expect(LaunchTrajectory(["available": false]) == nil)
        let points: JSONValue = [["latitude": 28, "longitude": -80, "altitude_km": 0], ["latitude": 29, "longitude": -79, "altitude_km": 200]]
        let trajectory = try #require(LaunchTrajectory(["available": true, "estimated": true, "points": points]))
        #expect(trajectory.points.count == 2 && trajectory.estimated)
        #expect(trajectory.points.last?.altitudeKm == 200)
        #expect(LaunchTrajectory(["points": [["latitude": 91, "longitude": -80, "altitude_km": 10]]]) == nil)
    
        }
    }
    @Test func nativeReadabilityFloorAndNightBand() {
        RolesStore.$scopedSource.withValue(syntheticParityRoles) {

        let body = Theme.tokyoNight.fg.resolve(in: EnvironmentValues())
        func luminance(_ red: Double, _ green: Double, _ blue: Double) -> Double {
            func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
        let background = luminance(18.0 / 255, 21.0 / 255, 32.0 / 255)
        #expect((luminance(Double(body.red), Double(body.green), Double(body.blue)) + 0.05) / (background + 0.05) >= 4.5)
        let night = ONight.value(false).resolve(in: EnvironmentValues())
        let contrast = (luminance(Double(night.red), Double(night.green), Double(night.blue)) + 0.05) / 0.05
        #expect(contrast >= 4.5 && contrast < 5)
    
        }
    }
    @Test func pullRequestsUseDeployedUsageContractAndDeduplicate() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let document: JSONValue = ["hosts": [
            ["host": "mini", "providers": [], "t3": ["prs": [
                ["url": "https://github.com/example/project/pull/42", "state": "open"],
                ["url": "javascript:bad", "state": "open"]]]],
            ["host": "laptop", "providers": [], "t3": ["prs": [["url": "https://github.com/example/project/pull/42", "state": "open"]]]]
        ]]
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        let report = try decoder.decode(UsageReport.self, from: document.data)
        let rows = HubBuild.pullRequests(report)
        #if FLIGHTDAY_HOUSE
        #expect(rows.count == 1)
        #expect(rows.first?.name == "project #42" && rows.first?.label == "Open")
        #expect(rows.first?.detail == "example · from mini")
        #else
        #expect(rows.isEmpty)
        #endif
        let empty = try decoder.decode(UsageReport.self, from: Data("{\"host\":\"mini\",\"providers\":[]}".utf8))
        #expect(HubBuild.pullRequests(empty).isEmpty)
    
        }
    }
    @Test func lateBriefingRecoversAfterNoonWithoutExtendingItsDeadline() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        var entities = Dictionary(uniqueKeysWithValues: [
            HAEntity(entityID: "input_select.launch_state", state: "idle"),
            HAEntity(entityID: "input_datetime.launch_at", state: "2026-11-14T11:30:00Z"),
            HAEntity(entityID: "input_datetime.launch_up_at", state: "2026-11-14T11:20:00Z"),
            HAEntity(entityID: "input_select.briefing_hours", state: "2")
        ].map { ($0.entityID, $0) })
        let noon = date("2026-11-14T12:30:00Z")
        let recovered = try #require(WakeRecovery.event(entities: entities, screenID: "tv-bedroom", now: noon, calendar: calendar()))
        #expect(recovered.action == .up && recovered.launchAt == date("2026-11-14T11:20:00Z"))
        #expect(WakeRecovery.event(entities: entities, screenID: "tv-bedroom", now: date("2026-11-14T13:21:00Z"), calendar: calendar()) == nil)
        entities["input_select.briefing_hours"] = HAEntity(entityID: "input_select.briefing_hours", state: "noon")
        #expect(WakeRecovery.event(entities: entities, screenID: "tv-bedroom", now: noon, calendar: calendar()) == nil)
    
        }
    }
    @Test func optionalHAWeatherFreshnessSectionsUnitsAndReplayAge() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let now = date("2026-11-14T09:00:00Z")
        let supplement = Weather(temperature: 10, unit: "°C", condition: "Rain", symbol: "cloud.rain", high: 100, low: 80, isDay: true, sunrise: nil, sunset: nil, source: "Open-Meteo", hours: [
            .init(time: now.addingTimeInterval(-900), temperature: 12, rainChance: 100, symbol: "cloud.rain"),
            .init(time: now.addingTimeInterval(900), temperature: 11, rainChance: 0, symbol: "sun.max")])
        var parent = HAEntity(entityID: "weather.test_primary", state: "sunny", attributes: ["temperature": 68, "temperature_unit": "°F", "apparent_temperature": 68, "supported_features": 3], lastUpdated: now)
        let sensor = HAEntity(entityID: "sensor.test_feels_like", state: "86", attributes: ["unit_of_measurement": "°F"], lastUpdated: now)
        let hourly: JSONValue = [["datetime": "2026-11-14T09:30:00Z", "temperature": 86, "condition": "sunny", "precipitation_probability": 55], ["datetime": "2026-11-14T08:00:00Z", "temperature": 100]]
        let daily: JSONValue = [["datetime": "2026-11-14T12:00:00Z", "temperature": 77, "templow": 59]]
        let forecasts = ["hourly": HAWeatherForecast(origin: "home", observedAt: now, rows: hourly), "daily": HAWeatherForecast(origin: "home", observedAt: now, rows: daily)]
        let entities = [parent.id: parent, sensor.id: sensor]
        let weather = try #require(AccuWeather.weather(entities: entities, supplement: supplement, forecasts: forecasts, now: now, calendar: calendar()))
        #expect(weather.temperature == 20 && weather.feelsLike == 30 && weather.high == 25 && weather.low == 15)
        #expect(weather.hours.count == 1 && weather.hours[0].temperature == 30 && weather.hours[0].rainChance == 55)
        #expect(weather.feelsLikeLabel == "RealFeel" && weather.source == "AccuWeather")
        #expect(!weather.summary.hasPrefix("Rain"))
        for timestamp: Date? in [nil, now.addingTimeInterval(-5401), now.addingTimeInterval(301)] {
            parent.lastUpdated = timestamp
            #expect(AccuWeather.weather(entities: [parent.id: parent], supplement: supplement, forecasts: forecasts, now: now) == nil)
        }
        let cache = HAWeatherForecast(origin: "home", observedAt: now.addingTimeInterval(-21601), rows: hourly)
        #expect(cache.observing(hourly, at: now).observedAt == cache.observedAt)
        #expect(!cache.observing(hourly, at: now).isFresh(now: now))
        let restored = try JSONDecoder().decode(HAWeatherForecast.self, from: JSONEncoder().encode(cache))
        #expect(restored.observedAt == cache.observedAt)
        let fallback = try #require(AccuWeather.weather(entities: entities, supplement: supplement, forecasts: ["hourly": cache], now: now))
        #expect(fallback.hours.count == 1 && fallback.hours.first?.temperature == 11 && fallback.high == 100 && fallback.source.contains("Open-Meteo"))
        #expect(!fallback.summary.contains("Rain likely"))
        var unsupported = forecasts["hourly"]!; unsupported.available = false
        #expect(!unsupported.isFresh(now: now))
        #expect(unsupported.observing(hourly, at: now.addingTimeInterval(300)).observedAt == now)
        var staleSensor = sensor; staleSensor.lastUpdated = now.addingTimeInterval(-5401)
        #expect(AccuWeather.weather(entities: [entities[parent.id]!.id: entities[parent.id]!, sensor.id: staleSensor], supplement: supplement, now: now)?.feelsLike == 20)
    
        }
    }
    @Test func rainNormalizesIntervalEndsRetainsProbabilityAndHandlesGaps() throws {
        try RolesStore.$scopedSource.withValue(syntheticParityRoles) { () throws -> Void in

        let now = date("2026-11-14T09:00:00Z")
        let document: JSONValue = ["minutely_15": ["time": rain([0, 0.2, 0], now: now)["minutely_15"]["time"], "precipitation": [0, 0.2, 0], "precipitation_probability": [99, 80, 20]]]
        let forecast = try RainNowcast.parse(document, now: now)
        #expect(forecast.points[0].start == now && forecast.points[0].probability == 99)
        #expect(!forecast.points[0].wet && forecast.points[1].start == now.addingTimeInterval(900))
        #expect(forecast.summary(now: now.addingTimeInterval(1800)) == nil)
        let gap: JSONValue = ["minutely_15": ["time": .array([now.addingTimeInterval(900).timeIntervalSince1970, now.addingTimeInterval(1800).timeIntervalSince1970, now.addingTimeInterval(2700).timeIntervalSince1970].map(JSONValue.number)), "precipitation": [0.2, .null, 0]]]
        let uncertain = try RainNowcast.parse(gap, now: now)
        #expect(uncertain.message == nil)
        let minute = RainNowcast(fetchedAt: now, source: "test", resolutionMinutes: 1, points: [
            .init(start: now, end: now.addingTimeInterval(60), wet: true),
            .init(start: now.addingTimeInterval(60), end: now.addingTimeInterval(120), wet: false)])
        #expect(minute.message?.contains("next 1 min, ending") == true)
        #expect(!RainNowcast.canShow(bedroom: true, sleeping: false, now: date("2026-11-14T19:00:00Z"), sunrise: date("2026-11-14T06:00:00Z"), sunset: date("2026-11-14T18:00:00Z"), calendar: calendar()))
        #expect(RainNowcast.canShow(bedroom: false, sleeping: true, now: now, sunrise: nil, sunset: nil))
    
        }
    }
    private actor RainTransport {
        var probes: [Bool] = []
        let document: JSONValue
        init(_ document: JSONValue) { self.document = document }
        func fetch(_ url: URL) throws -> JSONValue {
            let probability = url.absoluteString.contains("precipitation_probability")
            probes.append(probability)
            if probability { throw HAError.http(400) }
            return document
        }
    }
    @Test func unsupportedRainProbabilityIsRememberedForTheProviderSession() async throws {
        try await RolesStore.$scopedSource.withValue(syntheticParityRoles) { () async throws -> Void in

        let now = date("2026-11-14T09:00:00Z")
        let transport = RainTransport(rain([0, 0.2, 0], now: now))
        let provider = OpenMeteoRainNowcast(fetch: { url in try await transport.fetch(url) })
        _ = try await provider.forecast(home: GeoPoint(latitude: 0, longitude: 0), now: now)
        _ = try await provider.forecast(home: GeoPoint(latitude: 0, longitude: 0), now: now)
        #expect(await transport.probes == [true, false, false])
    
        }
    }
}
