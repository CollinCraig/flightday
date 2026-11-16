import Foundation
import Testing
@testable import FlightDayCore
#if canImport(AppKit)
import AppKit
#endif

@Suite struct IntegrationTests {
    private let now = DemoTimeResolver.parse("2026-11-16T06:41")!
    private func model(_ scenario: DemoHouse.Scenario = .clear, platform: String = "ios") throws -> JSONValue {
        try DemoHouse.resolved(selection: .init(scenario: scenario, now: now), platform: platform).value["model"]
    }
    @Test func semanticIconsMatchCanonicalVocabularyAndUnknownIconsStayAbsent() throws {
        let apple = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let choices = [apple.appendingPathComponent("../omarchy-wall/design/contracts/icons.v1.json"), apple.appendingPathComponent("../../design/contracts/icons.v1.json")]
        let url = try #require(choices.first { FileManager.default.fileExists(atPath: $0.path) })
        let raw = try JSONValue.parse(Data(contentsOf: url))
        #expect(FlightDayIcons.symbols == raw["icons"].object.compactMapValues { $0["sf"].string })
        #expect(FlightDayIcons.symbols.count == 48)
        #expect(FlightDayIcons.symbol(for: "vacuum") == "fan.floor")
        #expect(FlightDayIcons.symbol(for: "air-filter") == "air.purifier")
        #expect(FlightDayIcons.symbol(for: "mdi:recycle") == FlightDayIcons.symbol(for: "recycle"))
        for icon in [nil, "", "not-in-vocabulary", "../recycle", "mdi:mdi:recycle", "recycle\n"] as [String?] { #expect(FlightDayIcons.symbol(for: icon) == nil) }
    }
    @Test @MainActor func allSemanticSymbolsResolveOnTheNativeMacHost() {
        #if canImport(AppKit)
        for symbol in FlightDayIcons.symbols.values { #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil) }
        #endif
    }
    @Test func privateChecksNeverUseCrewMembershipOrAppearOnPairedScreens() throws {
        var raw = try model().object
        raw["people"] = ["sam": ["user_id": "fixture-sam"], "riley": ["user_id": "fixture-riley"]]
        raw["checks"] = [
            ["source": "house_check", "key": "public", "title": "Public", "status": "attention"],
            ["source": "house_check", "key": "sam", "title": "Private", "status": "problem", "person": "sam", "icon": "lock"],
            ["source": "house_check", "key": "riley", "title": "Other person", "status": "problem", "person": "riley"]]
        let value = FlightDayModel(.object(raw))
        #expect(value.personID(haUserID: "fixture-sam", pairedScreen: false) == "sam")
        #expect(value.personID(haUserID: "fixture-sam", pairedScreen: true) == nil)
        #expect(value.visibleChecks(personID: "sam", pairedScreen: false).map(\.key) == ["sam", "public"])
        #expect(value.visibleChecks(personID: "sam", pairedScreen: true).map(\.key) == ["public"])
        #expect(value.visibleChecks(personID: nil, pairedScreen: false).map(\.key) == ["public"])
        #expect(value.visibleChecks(personID: "sam", pairedScreen: false).first?.icon == "lock")
    }
    @Test(arguments: ["climate", "lock", "cover", "alarm_control_panel", "script", "automation"])
    func checkActionsCannotEscapeTheAllowedDomains(_ domain: String) {
        let action: JSONValue = ["label": "Run", "domain": .string(domain), "service": "turn_on", "target": ["entity_id": .string(domain + ".sample")]]
        #expect(FlightDayCheckAction(action) == nil)
    }
    @Test func checkActionsRejectVendorVacuumCommandsAndCrossDomainTargets() {
        #expect(FlightDayCheckAction(["label": "Clean", "domain": "vacuum", "service": "send_command", "target": ["entity_id": "vacuum.sample"]]) == nil)
        #expect(FlightDayCheckAction(["label": "Off", "domain": "switch", "service": "turn_off", "target": ["entity_id": "climate.sample"]]) == nil)
        let value = FlightDayCheckAction(["label": "Off", "domain": "switch", "service": "turn_off", "target": ["entity_id": "switch.sample"], "data": ["by": "forged", "target": ["entity_id": "lock.sample"]]])
        #expect(value?.entityID == "switch.sample" && value?.data.object.isEmpty == true)
    }
    @Test func zeroRoleHomeKeepsCoreAvailableAndNamesOptionalRequirements() throws {
        let raw = try model(.alarmClock)
        for id in ["launch_alarm", "goodnight", "weather", "space", "countdowns", "house_check"] { #expect(FlightDayIntegrationPolicy.missingRequirement(id, model: raw) == nil) }
        #expect(FlightDayIntegrationPolicy.missingRequirement("vacuum", model: raw) == "Add a vacuum")
        #expect(FlightDayIntegrationPolicy.missingRequirement("comfort_schedule", model: raw) == "Choose a thermostat")
    }
    @Test func canonicalExtensionCallsAreTheSourceOfDemoLinesAndChecks() throws {
        let fixture = try DemoHouse.resolved(selection: .init(now: now)).value
        #expect(fixture["extensions"]["calls"].array.count == 4)
        let value = FlightDayModel(fixture["model"])
        #expect(value.lines.map(\.key) == ["recycling"])
        #expect(Set(value.checks.map(\.key)) == ["porch_lights_late", "filter_due"])
        #expect(value.integrations.contains { $0.id == "x_bin_day" && $0.kind == "external" })
    }
    @Test func disabledIntegrationsHideTheirContentWithoutDeletingIt() throws {
        var raw = try model().object
        raw["integrations"] = .array(raw["integrations"]!.array.map { item in var row = item.object; row["enabled"] = false; return .object(row) })
        let stored = JSONValue.object(raw), projected = FlightDayExtensions.project(stored, now: now, personID: nil, screen: false)
        #expect(!stored["lines"].array.isEmpty && !stored["checks"].array.isEmpty)
        #expect(projected["lines"].array.isEmpty && projected["checks"].array.isEmpty)
    }
    @Test func demoPostReplaceClearAndPrivateProjectionFollowTheServiceContract() throws {
        let line: JSONValue = ["source": "x_bin_day", "key": "sample", "text": "Private sample", "show": ["home"], "until": .string(ISO.string(now.addingTimeInterval(3600))), "person": "sam", "icon": "mdi:recycle"]
        var raw = try FlightDayExtensions.apply("post_line", data: line, to: model(), now: now, provider: "user")
        raw = try FlightDayExtensions.apply("post_line", data: line, to: raw, now: now, provider: "user")
        #expect(raw["lines"].array.filter { $0["key"].string == "sample" }.count == 1)
        #expect(FlightDayExtensions.project(raw, now: now, personID: "sam", screen: false)["lines"].array.contains { $0["key"].string == "sample" })
        #expect(!FlightDayExtensions.project(raw, now: now, personID: "sam", screen: true)["lines"].array.contains { $0["key"].string == "sample" })
        raw = try FlightDayExtensions.apply("clear_line", data: ["source": "x_bin_day", "key": "sample"], to: raw, now: now, provider: "user")
        #expect(!raw["lines"].array.contains { $0["key"].string == "sample" })
    }
    @Test func replayRejectsUnknownSourcesExpiredLinesAndUnsafeCheckActions() throws {
        let raw = try model()
        #expect(throws: FlightDayCommandError.self) { try FlightDayExtensions.apply("post_line", data: ["source": "x_unknown", "key": "sample", "text": "Sample", "show": ["home"], "until": .string(ISO.string(now.addingTimeInterval(60)))], to: raw, now: now, provider: "user") }
        #expect(throws: FlightDayCommandError.self) { try FlightDayExtensions.apply("post_line", data: ["source": "x_bin_day", "key": "sample", "text": "Sample", "show": ["home"], "until": .string(ISO.string(now))], to: raw, now: now, provider: "user") }
        #expect(throws: FlightDayCommandError.self) { try FlightDayExtensions.apply("report_check", data: ["source": "house_check", "key": "bad", "title": "Bad", "status": "problem", "action": ["label": "Heat", "domain": "climate", "service": "set_hvac_mode", "target": ["entity_id": "climate.sample"]]], to: raw, now: now, provider: "user") }
    }
    @Test func confirmedDemoCheckActionClearsItsCondition() async throws {
        let transport = DemoTransport(selection: .init(now: now))
        _ = try await transport.command(["type": "call_service", "domain": "switch", "service": "turn_off", "target": ["entity_id": "switch.porch_string_lights"], "service_data": [:]])
        let raw = try await transport.command(["type": "flightday/model"])
        #expect(!raw["checks"].array.contains { $0["key"].string == "porch_lights_late" })
    }
}
