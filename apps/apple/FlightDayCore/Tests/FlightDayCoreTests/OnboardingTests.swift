import Foundation
import Testing
@testable import FlightDayCore

@Suite @MainActor struct OnboardingTests {
    private func flow(_ device: FlightDayOnboarding.Device = .phone) -> FlightDayOnboarding {
        FlightDayOnboarding(device: device, defaults: UserDefaults(suiteName: "onboarding-test-" + UUID().uuidString)!)
    }
    @Test func normalizesManualAddress() {
        #expect(OnboardingAddress.normalize("homeassistant.local")?.absoluteString == "http://homeassistant.local:8123")
        #expect(OnboardingAddress.normalize("https://ha.example")?.port == nil)
        #expect(OnboardingAddress.normalize("http://user:secret@ha.example") == nil)
        #expect(OnboardingAddress.normalize("file:///tmp/house") == nil)
    }
    @Test func firstPhoneSkipsScreenAndSkipStillWritesDefaults() async throws {
        let client = OnboardingRecordedClient(), f = flow()
        await f.connect(client, clientID: "test")
        #expect(f.step == .integration)
        f.continueIntegration(); #expect(f.step == .integrations)
        f.modules["comfort_schedule"] = true
        await f.acceptSuggestions(skip: true)
        #expect(f.step == .wake)
        let writes = await client.requests.filter { $0["type"].string == "flightday/config/update" }
        #expect(writes.count == 1)
        #expect(writes[0]["patch"]["modules"]["comfort_schedule"].bool == false)
        #expect(writes[0]["accepted"].array.contains("thermostat"))
        #expect(writes[0]["mark_setup_complete"].bool == true)
        #expect(await client.setupComplete)
        await f.saveWake(skip: false); #expect(f.step == .done)
        let actions = await client.requests.filter { $0["type"].string == "flightday/action" }
        #expect(actions.count == 21)
        #expect(actions.allSatisfy { !($0["data"]["key"].string ?? "").hasPrefix("bedtime_") })
    }
    @Test func looksRightConfirmsAskingAndChangedRolesAsUser() async {
        let client = OnboardingRecordedClient(), f = flow()
        await f.connect(client, clientID: "test")
        f.changedRoles.insert("weather")
        await f.acceptSuggestions(skip: false)
        let sources = await client.provenance
        #expect(sources["thermostat"] == "user")
        #expect(sources["weather"] == "user")
        #expect(await client.setupComplete)
        let request = await client.requests.last
        #expect(request?["accepted"].array.contains("thermostat") == false)
    }
    @Test func fakeChecksAcceptedAgainstCurrentSuggestionAndCannotPromoteScreens() async throws {
        let client = OnboardingRecordedClient()
        _ = try await client.command(["type": "flightday/config/update", "base_revision": 1, "patch": ["roles": ["thermostat": "climate.different"]], "accepted": ["thermostat"], "mark_setup_complete": true])
        #expect(await client.provenance["thermostat"] == "user")
        let screen = OnboardingRecordedClient(scenario: "screen")
        await #expect(throws: FlightDayCommandError.self) { try await screen.command(["type": "flightday/config/update", "base_revision": 1, "patch": [:], "mark_setup_complete": true]) }
        #expect(await screen.setupComplete == false)
    }
    @Test func bareMinimumNeedsNoDeviceRolesAndFinishesS6InOneTap() async {
        let client = OnboardingRecordedClient(scenario: "bare-minimum"), f = flow()
        await f.connect(client, clientID: "bare-minimum-test")
        #expect(f.picks["sleep_speaker"] == .null)
        #expect(f.picks["wake_lights"] == [])
        #expect(f.picks["thermostat"] == .null)
        #expect(f.picks["sleep_sound_on"] == "screens")
        f.continueIntegration(); #expect(f.step == .integrations)
        await f.acceptSuggestions(skip: false); #expect(f.step == .wake)
        #expect(await client.setupComplete)
        #expect(await client.requests.filter { $0["type"].string == "flightday/config/update" }.count == 1)
        await f.saveWake(skip: false); #expect(f.step == .done)
    }
    @Test func standaloneSkipsHAAndKeepsWakeTimesEditable() async {
        let f = flow(); f.continueWithoutHomeAssistant()
        #expect(f.step == .wake); #expect(f.canEditWake); #expect(!f.installed)
        await f.saveWake(skip: false)
        #expect(f.step == .done); #expect(f.savedWake)
    }
    @Test func deviceScheduleSkipsDisabledWeekendAndKeepsAnExactDate() throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let saturday = ISO.parse("2026-11-14T12:00:00Z")!
        let schedule = OnboardingDeviceSchedule(minutes: [420, 510, 510], enabled: [true, false, false])
        #expect(schedule.next(after: saturday, calendar: calendar) == ISO.parse("2026-11-16T07:00:00Z"))
        #expect(schedule.alarm(after: saturday, calendar: calendar).date == ISO.parse("2026-11-16T07:00:00Z"))
        #expect(OnboardingDeviceSchedule(minutes: [420, 510, 510], enabled: [false, false, false]).next(after: saturday, calendar: calendar) == nil)
    }
    @Test func secondPhoneFastPath() async {
        let client = OnboardingRecordedClient(scenario: "second"), f = flow()
        await f.connect(client, clientID: "test"); #expect(f.step == .done)
        #expect(await client.requests.allSatisfy { $0["type"].string != "flightday/roles/suggest" })
    }
    @Test func tabletBedroomIsDarkAndNeverPreviewsThroughHA() async {
        let client = OnboardingRecordedClient(), f = flow(.tablet)
        await f.connect(client, clientID: "test"); f.continueIntegration()
        #expect(f.step == .screen)
        f.chooseArea("bedroom"); #expect(f.night == "dark"); #expect(f.screenAlarm)
        await f.preview()
        #expect(await client.requests.allSatisfy { $0["action"].string != "test_alarm" })
        await f.saveScreen(); #expect(f.step == .integrations)
    }
    @Test func nonAdminSeesReadOnlyStepsWithoutHouseWrites() async {
        let client = OnboardingRecordedClient(scenario: "non-admin"), f = flow()
        await f.connect(client, clientID: "test"); f.continueIntegration()
        #expect(f.step == .integrations); #expect(!f.admin)
        await f.acceptSuggestions(skip: false); await f.saveWake(skip: false)
        #expect(f.step == .done)
        #expect(await client.requests.allSatisfy { !["flightday/roles/suggest", "flightday/config/update", "flightday/action"].contains($0["type"].string ?? "") })
    }
    @Test func missingIntegrationCanSkipToTierOne() async {
        let f = flow(); await f.connect(OnboardingRecordedClient(scenario: "missing"), clientID: "test")
        #expect(!f.installed); f.skipIntegration(); #expect(f.step == .wake)
        #expect(f.coreOnDevice)
        await f.saveWake(skip: false); #expect(f.step == .done)
    }
    @Test func previewTargetsOnlyRegisteredScreen() async {
        let client = OnboardingRecordedClient(), f = flow()
        await f.connect(client, clientID: "test"); await f.preview()
        let last = await client.requests.last
        #expect(last?["data"]["screens"] == ["scr_test01"])
        #expect(last?["data"]["seconds"].int == 60)
    }
}
