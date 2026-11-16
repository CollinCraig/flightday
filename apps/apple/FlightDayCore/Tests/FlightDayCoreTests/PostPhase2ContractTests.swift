import Foundation
import Testing
@testable import FlightDayCore

struct HADeployedWakeContractTests {
    @Test func sensorUsesDeployedLaunchStateAndKeepsDraftCompatibility() throws {
        let final: JSONValue = ["state": "2026-11-16T07:00:00-05:00", "attributes": ["armed": true, "source": "schedule", "launch_state": "up", "state": "obsolete", "up_by": .null, "label": "7:00 AM", "cancelled_today": false]]
        let wake = try NextWakeStatus(json: final)
        #expect(wake.armed); #expect(wake.state == "up"); #expect(wake.at == ISO.parse("2026-11-16T07:00:00-05:00"))
        let draft: JSONValue = ["state": "unknown", "attributes": ["armed": false, "source": "schedule", "state": "idle"]]
        #expect(try NextWakeStatus(json: draft).spoken == "Your wake is off.")
        #expect(throws: (any Error).self) { try NextWakeStatus(json: ["state": "unknown", "attributes": ["armed": true, "source": "schedule", "launch_state": "idle"]]) }
    }
    @Test func finalWarningVocabularyAndResponseEnvelope() throws {
        let delay = try WakeDelayReply(json: ["changed_states": [["entity_id": "input_select.launch_state", "state": "scrubbed"]], "service_response": ["ok": true, "wake_at": "2026-11-15T14:30:00-05:00", "previous": "2026-11-15T14:00:00-05:00", "state_before": "ringing", "ran": ["scrub", "bedroom_sleep", "tv_off", "comfort_hold"], "warnings": ["comfort_not_restored", "tv_off_failed"]]])
        #expect(delay.backToSleep); #expect(delay.warningText == ["Heating hold couldn't be restored; left as is", "The TV couldn't be turned off."])
        let cancel = try WakeCancelReply(json: ["service_response": ["ok": true, "cancelled_wake": "2026-11-15T14:30:00-05:00", "ran": ["scrub", "bedroom_sleep"], "warnings": ["tv_off_failed"], "comfort_hold_until": "2026-11-16T07:00:00-05:00"]])
        #expect(cancel.backToSleep); #expect(cancel.cancelledAt != nil); #expect(cancel.warningText == ["The TV couldn't be turned off."])
    }
    @Test func deployedHumanAndFixedFormatLogLines() throws {
        let since = ISO.parse("2026-11-08T00:00:00-05:00")!, until = ISO.parse("2026-11-15T23:59:59-05:00")!
        let messages = ["delayed to 15:36 (HA-W1 validation)", "Flight Day: wake delayed to 2:30 PM (iPhone)", "Flight Day: today's wake cancelled (Watch)", "final (iPhone)", "up (Mac)"]
        let raw = JSONValue.array(messages.map { ["when": "2026-11-15T18:16:47Z", "entity_id": "input_select.launch_state", "message": .string($0)] })
        let rows = try WakeLogbook.parse(raw, since: since, until: until)
        #expect(rows.count == 5); #expect(Set(rows.map(\.action)) == ["Delayed", "Cancelled", "Final alarm", "Up"])
        #expect(rows.contains { $0.action == "Cancelled" && $0.by == "Watch" })
        #expect(try WakeLogbook.parse([], since: since, until: until).isEmpty)
        #expect(throws: (any Error).self) { try WakeLogbook.parse([["entity_id": "input_select.launch_state", "message": "up"]], since: since, until: until) }
    }
    @Test func finalArgumentShapesRejectControlCharacters() throws {
        #expect(try WakeCancelRequest(by: "Apple TV", dryRun: true).body == ["by": "Apple TV", "scope": "today", "dry_run": true])
        for by in ["iPhone\n", "Watch\t", String(repeating: "x", count: 41)] {
            #expect(throws: (any Error).self) { try WakeDelayRequest(target: .minutes(30), by: by, dryRun: true) }
            #expect(throws: (any Error).self) { try WakeCancelRequest(by: by, dryRun: true) }
        }
        #expect(throws: (any Error).self) { try WakeDelayRequest(target: .at("2026-11-15 14:30:00-05:00"), by: "iPhone", dryRun: true) }
    }
}
struct GoNoGoPresentationTests {
    private func fresh() -> GoNoGo.Input {
        let now = ISO.parse("2026-11-16T08:00:00-05:00")!
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return GoNoGo.Input(now: now, wake: now.addingTimeInterval(-60), calendar: calendar, weatherAsOf: now, forecastAsOf: now, hourly: [.init(time: now, probability: 0, precipitationMM: 0)])
    }
    @Test func fullyCheckedAndDisabledFeaturesHaveNoMainCardNotice() {
        var input = fresh(); input.calendarHasSource = true
        let result = GoNoGo.evaluate(input)
        #expect(result.verdict == .go); #expect(result.notice == nil)
        #expect(result.sourceDetail.contains("house (off)")); #expect(result.sourceDetail.contains("weather alerts (no source)"))
    }
    @Test func missingSourceIsOneCalmLineAndStaleInputsNeverBecomeGo() {
        var input = fresh(); input.calendarHasSource = false
        #expect(GoNoGo.evaluate(input).notice == "Connect your calendar to see your day here")
        input.calendarRequired = true; input.calendarAsOf = input.now.addingTimeInterval(-31 * 60)
        #expect(GoNoGo.evaluate(input).verdict == .incomplete)
        #expect(GoNoGo.evaluate(input).notice == "Calendar couldn't be checked this morning")
        input.weatherAsOf = input.now.addingTimeInterval(-91 * 60)
        #expect(GoNoGo.evaluate(input).notice == "Weather couldn't be checked this morning")
        #expect(GoNoGo.evaluate(input).sourceDetail.contains("Not checked:"))
    }
    @Test(arguments: ["ios", "ipados", "macos", "tvos", "watchos"], [DemoHouse.Scenario.clear, .briefing])
    @MainActor func canonicalDemoBriefingIsFullyCheckedAcrossPrincipals(_ platform: String, _ scenario: DemoHouse.Scenario) throws {
        // The production bundled loader must supply the calendar rows and house-on model.
        // No fabricated events or forced Go verdict; storm-alert keeps its deliberate No-Go.
        let fixture = try DemoFixture.load(selection: .init(scenario: scenario, now: ISO.parse("2026-11-16T06:46:00-05:00"), space: .snapshot), platform: platform)
        let rawModel = fixture.value["model"], model = FlightDayModel(rawModel)
        let config = rawModel["config"], roles = config["roles"]
        let agenda = roles["agenda_calendars"].array.compactMap(\.string), wakeRules = roles["wake_rule_calendars"].array.compactMap(\.string)
        #expect(!agenda.isEmpty); #expect(!wakeRules.isEmpty)
        #expect((fixture.value["principal"].string == "screen") == (platform == "tvos"))
        var base = fresh(); base.now = fixture.clock; base.wake = fixture.clock.addingTimeInterval(-60)
        // Match the feed's authoritative integration/module gate rather than forcing house on.
        base.houseCheckOn = model.integrations.first { $0.id == "house_check" }?.enabled ?? (config["modules"]["house_check"].bool == true)
        base.houseChecksAvailable = !rawModel["checks"].isNull
        base.checks = model.checks.map { .init(status: $0.status, morning: $0.morning, title: $0.title) }
        let input = GoNoGoFeed.demoInput(fixture, base: base, agenda: agenda, wakeRules: wakeRules)
        #expect(input.houseCheckOn); #expect(input.houseChecksAvailable)
        #expect(!input.agendaEvents.isEmpty); #expect(!input.wakeRuleEvents.isEmpty)
        #expect(input.calendarAsOf == fixture.clock); #expect(input.calendarRequired)
        #expect(input.calendarHasSource == true); #expect(input.alertsHaveSource)
        let result = GoNoGo.evaluate(input)
        #expect(result.verdict == .go); #expect(result.compact == "Go")
        #expect(result.notice == nil); #expect(result.detail.isEmpty)
        #expect(result.sourceDetail.contains("calendar")); #expect(result.sourceDetail.contains("house"))
        for copy in [result.text, result.sourceDetail, result.accessibilityLabel] {
            #expect(!copy.localizedCaseInsensitiveContains("not checked"))
            #expect(!copy.localizedCaseInsensitiveContains("connect your"))
        }
    }
}
