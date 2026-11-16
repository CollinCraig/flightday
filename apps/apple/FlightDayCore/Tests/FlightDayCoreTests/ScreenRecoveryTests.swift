import Foundation
import Testing
import FlightDayUI
@testable import FlightDayCore

@Suite @MainActor struct ScreenRecoveryTests {
    private let base = URL(string: "http://192.0.2.41:8123")!
    private func client(_ recording: OnboardingRecordedClient) -> FlightDayV3Client {
        FlightDayV3Client(HAConnection(baseURL: base, token: "sample-10", mode: .v3, pairedScreen: true), wire: OnboardingRecoveryWire(recording: recording), rest: { _, _, _ in throw FlightDayCommandError("offline_recording") })
    }
    private func flow(defaults: UserDefaults? = nil) -> FlightDayOnboarding {
        FlightDayOnboarding(device: .tv, defaults: defaults ?? UserDefaults(suiteName: "screen-recovery-test-" + UUID().uuidString)!)
    }
    @Test func removalReturnsToS1ThroughV3WithoutAffectingAnotherUser() async throws {
        let first = OnboardingRecordedClient(scenario: "tv-second"), other = OnboardingRecordedClient(scenario: "tv-second", screenID: "scr_test02")
        let f = flow(); await f.connect(client(first), clientID: "unused", pairedScreen: true)
        #expect(f.step == .screen); #expect(f.error == nil)
        let a = try await first.command(["type": "auth/current_user"]), b = try await other.command(["type": "auth/current_user"])
        #expect(a["id"] != b["id"]); #expect(a["is_admin"] == false); #expect(b["local_only"] == true)
        await first.removeScreen(); await f.refreshHouseSetup()
        #expect(f.screenRecovery == .removed); #expect(f.step == .welcome)
        #expect(f.error == "This screen was removed from Flight Day")
        #expect(f.model.isNull); #expect(f.entities.isEmpty)
        #expect(try await other.info().principal == .screen)
        #expect(try await other.command(["type": "auth/current_user"])["id"] == b["id"])
    }
    @Test func repairRunsPairingAgainAndKeepsLocalSettingsAndScreenID() async {
        let defaults = UserDefaults(suiteName: "screen-repair-test-" + UUID().uuidString)!
        defaults.set("night-theme", forKey: "retained-screen-theme")
        let recording = OnboardingRecordedClient(scenario: "tv-second"), v3 = client(recording), f = flow(defaults: defaults)
        await f.connect(v3, clientID: "unused", pairedScreen: true)
        f.wake = [405, 480, 525]; f.night = "dark"; f.screenAlarm = true
        await recording.requireRepair(); await f.refreshHouseSetup()
        #expect(f.screenRecovery == .repairNeeded); #expect(f.step == .signIn)
        #expect(f.error == "Pair this screen again")
        #expect(f.wake == [405, 480, 525]); #expect(f.night == "dark"); #expect(f.screenAlarm)
        #expect(defaults.string(forKey: "retained-screen-theme") == "night-theme")
        await recording.completeRepair(); await f.connect(v3, clientID: "unused", pairedScreen: true)
        #expect(f.screenRecovery == nil); #expect(f.screenID == "scr_test01"); #expect(f.metadata?.principal == .screen)
        #expect(await recording.requests.allSatisfy { $0["type"] != "flightday/screen/register" && $0["type"] != "flightday/config/update" })
    }
    @Test func initialRepairAndModelRepairBothOpenS3b() async {
        for scenario in ["repair", "model-repair"] {
            let f = flow(); await f.connect(client(OnboardingRecordedClient(scenario: scenario)), clientID: "unused", pairedScreen: true)
            #expect(f.screenRecovery == .repairNeeded); #expect(f.step == .signIn)
            #expect(f.error == "Pair this screen again")
        }
    }
    @Test func recoveryOverridesConfiguredLaunchWithoutResettingOrdinaryInstalls() {
        for recovery in [ScreenRecovery.removed, .repairNeeded] {
            #expect(PlatformSetupPolicy.television(localConnection: true, syncedConnection: true, readableSyncedConnection: true, localIdentity: true, started: true, completed: true, standalone: false, recovery: recovery) == .welcome)
        }
        #expect(PlatformSetupPolicy.television(localConnection: true, syncedConnection: true, readableSyncedConnection: true, localIdentity: true, started: true, completed: true, standalone: false) == .dashboard)
        #expect(ScreenRecovery.detect(HAError.unauthorized, pairedScreen: true) == .removed)
        #expect(ScreenRecovery.detect(HAError.unauthorized, pairedScreen: false) == nil)
        #expect(ScreenRecovery.detect(FlightDayCommandError("repair_needed"), pairedScreen: false) == .repairNeeded)
        #expect(ScreenRecovery.detect(FlightDayCommandError("policy_denied"), pairedScreen: true) == nil)
        #expect(ScreenRecovery.detect(URLError(.notConnectedToInternet), pairedScreen: true) == nil)
    }
    @Test func screenCapHasExactCopyAndDoesNotAutoRetry() async {
        let recording = OnboardingRecordedPairing(screenCount: 32)
        let s = TelevisionPairingSession { base in FlightDayPairing(base: base, responseFetch: { try await recording.response($0) }) }
        await s.begin(base: base)
        #expect(s.state == .tooManyScreens); #expect(s.code == nil); #expect(s.connection == nil)
        #expect(TelevisionPairingSession.limitMessage == "This house has the most screens Flight Day supports · remove one in Settings")
        await s.tick(now: .now.addingTimeInterval(600))
        #expect(await recording.starts == 1)
    }
    @Test func pairedLightsComeOnlyFromTheModelIncludingAnEmptyOrMissingList() {
        let states = [
            HAEntity(entityID: "light.test_ceiling", state: "on"),
            HAEntity(entityID: "switch.test_lamp", state: "off", attributes: ["device_class": "outlet"]),
            HAEntity(entityID: "switch.test_heater_outlet", state: "on", attributes: ["device_class": "outlet"]),
            HAEntity(entityID: "switch.test_lock_led", state: "on", attributes: ["device_class": "outlet"])
        ]
        let entities = Dictionary(uniqueKeysWithValues: states.map { ($0.entityID, $0) })
        let model: JSONValue = ["lists": ["lights": ["switch.test_lamp", "light.test_ceiling"]]]
        #expect(PairedScreenLights.read(model: model, entities: entities).map(\.entityID) == ["switch.test_lamp", "light.test_ceiling"])
        #expect(PairedScreenLights.read(model: ["lists": ["lights": []]], entities: entities).isEmpty)
        #expect(PairedScreenLights.read(model: .null, entities: entities).isEmpty)
        #expect(PairedScreenLights.read(model: model, entities: entities, hidden: ["switch.test_lamp"]).map(\.entityID) == ["light.test_ceiling"])
    }
}

private struct OnboardingRecoveryWire: FlightDayWire {
    let recording: OnboardingRecordedClient
    func command(_ payload: JSONValue) async throws -> JSONValue { try await recording.command(payload) }
    func subscribe(_ payload: JSONValue) async throws -> AsyncThrowingStream<JSONValue, Error> {
        guard payload["type"] == "flightday/subscribe" else { throw FlightDayCommandError("unauthorized") }
        return AsyncThrowingStream { $0.finish() }
    }
    func close() async { }
}
