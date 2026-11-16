import Foundation
import Testing
@testable import FlightDayCore

@Suite struct HouseCheckTests {
    func fixture(_ state: String) throws -> HAEntity {
        let url = try #require(Bundle.module.url(forResource: state, withExtension: "json", subdirectory: "Fixtures/HouseCheck"))
        return try #require(HAEntity(json: JSONValue.parse(Data(contentsOf: url))))
    }
    func model(_ sensor: HAEntity, helpers: [String: HAEntity] = [:]) -> HouseCheck {
        HouseCheck(entities: helpers.merging([sensor.entityID: sensor]) { _, new in new }, connected: true)
    }
    @Test(arguments: ["ok", "all_clear", "raw", "stale", "none", "failed"])
    func receiverStates(_ state: String) throws {
        let check = model(try fixture(state))
        #expect(check.available)
        #expect(check.state.rawValue == state)
        #expect(check.items.count == (["ok", "raw"].contains(state) ? 1 : 0))
        #expect(!check.errorsChecked)
        #expect((check.briefingLine != nil) == ["ok", "raw"].contains(state))
        #expect((check.countLine != nil) == (state == "ok"))
        if state == "failed" { #expect(check.statusLine == "House check unavailable") }
        if state == "raw" { #expect(check.items.first?.text == "Roborock vacuum — sensor overdue 16 h") }
    }
    @Test func resolvedBulletsDisappear() throws {
        var sensor = try fixture("ok")
        var bullets = sensor["bullets"].array
        var value = bullets[0].object
        value["still_true"] = false
        bullets[0] = .object(value)
        sensor.attributes["bullets"] = .array(bullets)
        sensor.attributes["findings"] = []
        let check = model(sensor)
        #expect(check.items.isEmpty)
        #expect(check.state == .failed)
        #expect(check.briefingLine == nil)
        #expect(check.countLine == nil)
    }
    @Test func absentDisconnectedAndMalformedNeverInventClear() throws {
        #expect(!HouseCheck(entities: [:], connected: true).available)
        let sensor = try fixture("ok")
        #expect(!HouseCheck(entities: [sensor.entityID: sensor], connected: false).available)
        var broken = sensor
        broken.attributes["bullets"] = []
        broken.attributes["findings"] = []
        #expect(model(broken).state == .failed)
    }
    @Test func missingStillTrueNeverDisplaysSummary() throws {
        var sensor = try fixture("ok")
        var bullet = sensor["bullets"].array[0].object
        bullet.removeValue(forKey: "still_true")
        sensor.attributes["bullets"] = [.object(bullet)]
        let check = model(sensor)
        #expect(check.state == .raw)
        #expect(check.countLine == nil)
    }
    @Test func dismissedStringPairsAndUndoPreserveOtherEntries() throws {
        var sensor = try fixture("none")
        sensor.attributes["dismissed"] = ["battery:sensor.porch:4102444800", "backup:sensor.backup:4102444800"]
        let helper = HAEntity(entityID: HouseCheck.dismissedID, state: "battery:sensor.porch:4102444800,backup:sensor.backup:4102444800")
        let check = model(sensor, helpers: [helper.entityID: helper])
        #expect(check.dismissed.count == 2)
        let calls = try #require(check.commands(.undo("battery:sensor.porch"), entities: [helper.entityID: helper], devices: [], connected: true, by: "test"))
        #expect(calls[0].data["value"] == "backup:sensor.backup:4102444800")
    }
    @Test func summaryCreditUsesSingularAndPlural() {
        #expect(HouseCheck.summaryCredit(checks: 1) == "AI summary of 1 check")
        #expect(HouseCheck.summaryCredit(checks: 2) == "AI summary of 2 checks")
        #expect(HouseCheck.summaryCredit(checks: 0) == "AI summary of 0 checks")
    }
    @Test func quietBedroomOnly() {
        #expect(HouseCheck.quiet(bedroom: true, sleeping: true))
        #expect(!HouseCheck.quiet(bedroom: false, sleeping: true))
        #expect(!HouseCheck.quiet(bedroom: true, sleeping: false))
    }
    @Test func dismissIsOnlyDismissScriptWithRealFindingAndDays() throws {
        let sensor = try fixture("ok")
        let script = HAEntity(entityID: HouseCheck.dismissScript, state: "off")
        let values = [sensor.entityID: sensor, script.entityID: script]
        let check = model(sensor)
        let calls = try #require(check.commands(.dismiss(check.items[0].id), entities: values, devices: [], connected: true, by: "test-screen"))
        #expect(calls.count == 1)
        #expect(calls[0].domain == "script")
        #expect(calls[0].entity == HouseCheck.dismissScript)
        #expect(calls[0].data["variables"]?["days"] == 7)
        #expect(calls[0].data["variables"]?["by"] == "test-screen")
        #expect(check.commands(.dismiss(check.items[0].id), entities: [:], devices: [], connected: true, by: "test-screen") == nil)
    }
    @Test func offsiteBackupUsesThirtyDays() throws {
        var sensor = try fixture("raw")
        sensor.attributes["findings"] = [["fid": "backup_offsite_missed:input_datetime.ha_offsite_backup_last_success", "category": "backup_offsite_missed", "label": "Offsite backup", "entity_ids": ["input_datetime.ha_offsite_backup_last_success"]]]
        let check = model(sensor)
        let helper = HAEntity(entityID: HouseCheck.dismissScript, state: "off")
        let calls = try #require(check.commands(.dismiss(check.items[0].id), entities: [helper.entityID: helper], devices: [], connected: true, by: "test"))
        #expect(calls[0].data["variables"]?["days"] == 30)
    }
    @Test func thresholdAndIgnoreHaveHonestStandby() throws {
        let check = model(try fixture("none"))
        #expect(check.batteryControl(entities: [:], connected: true) == nil)
        #expect(!check.canEditIgnore(entities: [:], connected: true))
        let helper = HAEntity(entityID: HouseCheck.thresholdID, state: "20", attributes: ["min": 5, "max": 50, "step": 1])
        let entities = [helper.entityID: helper]
        #expect(check.batteryControl(entities: entities, connected: true)?.value == 20)
        #expect(check.commands(.threshold(51), entities: entities, devices: [], connected: true, by: "test") == nil)
        #expect(check.commands(.threshold(21), entities: entities, devices: [], connected: true, by: "test")?.count == 1)
    }
    @Test func prefsAuthenticatedTriggerAndHonestResponses() throws {
        let request = try #require(HouseCheck.checkRequest(base: URL(string: "http://localhost:8787")!, token: "sample-7"))
        #expect(request.url?.path == "/v1/house/check")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == ["Bearer", "sample-7"].joined(separator: " "))
        #expect(HouseCheck.checkRequest(base: URL(string: "http://localhost:8787")!, token: "") == nil)
        #expect(HouseCheck.requestResult(code: 202) == .queued)
        #expect(HouseCheck.requestResult(code: 409) == .pending)
        #expect(HouseCheck.requestResult(code: 503) == .unavailable)
        #expect(HouseCheck.requestResult(code: 500) == .uncertain)
        #expect(HouseCheck.requestResult(code: 429, body: ["next_allowed": "2026-11-15T05:00:00Z"]).message.hasPrefix("Next check available at "))
    }
}
