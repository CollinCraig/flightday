import Foundation
import Testing
@testable import FlightDayCore

@Suite @MainActor struct OnboardingPlatformTests {
    private let base = URL(string: "http://192.0.2.41:8123")!
    private let now = ISO.parse("2026-11-14T12:00:00Z")!
    private func flow(_ device: FlightDayOnboarding.Device) -> FlightDayOnboarding {
        FlightDayOnboarding(device: device, defaults: UserDefaults(suiteName: "platform-onboarding-test-" + UUID().uuidString)!)
    }
    private func session(_ fake: OnboardingRecordedPairing) -> TelevisionPairingSession {
        TelevisionPairingSession { base in FlightDayPairing(base: base, responseFetch: { try await fake.response($0) }) }
    }
    @Test func configuredAndLockedInstallsBypassSetup() {
        #expect(!PlatformSetupPolicy.needsSetup(hasConnection: true, keychainAllowsFirstRun: false, standalone: false, demo: false))
        #expect(!PlatformSetupPolicy.needsSetup(hasConnection: false, keychainAllowsFirstRun: false, standalone: false, demo: false))
        #expect(!PlatformSetupPolicy.needsSetup(hasConnection: false, keychainAllowsFirstRun: true, standalone: true, demo: false))
        #expect(PlatformSetupPolicy.needsSetup(hasConnection: false, keychainAllowsFirstRun: true, standalone: false, demo: false))
        #expect(PlatformSetupPolicy.television(localConnection: true, syncedConnection: true, readableSyncedConnection: true, localIdentity: true, started: true, completed: true, standalone: false) == .dashboard)
        #expect(PlatformSetupPolicy.television(localConnection: false, syncedConnection: true, readableSyncedConnection: true, localIdentity: true, started: false, completed: false, standalone: false) == .dashboard)
        #expect(PlatformSetupPolicy.television(localConnection: false, syncedConnection: true, readableSyncedConnection: false, localIdentity: false, started: false, completed: false, standalone: false) == .dashboard)
    }
    @Test func freshTVOffersPhoneHandoffButResumesItsUnfinishedSetup() {
        #expect(PlatformSetupPolicy.television(localConnection: false, syncedConnection: true, readableSyncedConnection: true, localIdentity: false, started: false, completed: false, standalone: false) == .handoff)
        #expect(PlatformSetupPolicy.television(localConnection: false, syncedConnection: true, readableSyncedConnection: true, localIdentity: true, started: true, completed: false, standalone: false) == .handoff)
        #expect(PlatformSetupPolicy.television(localConnection: false, syncedConnection: false, readableSyncedConnection: false, localIdentity: false, started: false, completed: false, standalone: false) == .welcome)
    }
    @Test func macUsesSharedAdminSetupAndSecondMacFastPath() async {
        let client = OnboardingRecordedClient(), f = flow(.mac)
        await f.connect(client, clientID: "synthetic-mac")
        #expect(f.error == nil); #expect(f.step == .integration)
        f.continueIntegration(); #expect(f.step == .integrations)
        await f.acceptSuggestions(skip: false); #expect(f.step == .wake)
        await f.saveWake(skip: false); #expect(f.step == .done)
        let registration = await client.requests.first { $0["type"] == "flightday/screen/register" }
        #expect(registration?["kind"] == "computer"); #expect(registration?["platform"] == "macos")
        let second = flow(.mac); await second.connect(OnboardingRecordedClient(scenario: "second"), clientID: "second-mac")
        #expect(second.step == .done); #expect(second.error == nil)
    }
    @Test func tvHandoffRegistersATVThenAsksItsRoom() async throws {
        let client = OnboardingRecordedClient(scenario: "handoff"), f = flow(.tv)
        await f.connect(client, clientID: "synthetic-tv")
        #expect(f.error == nil); #expect(f.step == .screen)
        let registration = await client.requests.first { $0["type"] == "flightday/screen/register" }
        #expect(registration?["kind"] == "tv"); #expect(registration?["platform"] == "tvos")
        f.chooseArea("bedroom"); #expect(f.night == "dark"); #expect(f.screenAlarm)
        await f.saveScreen(); #expect(f.step == .done)
        let model = try await client.command(["type": "flightday/model"])
        let screen = model["config"]["screens"][0]
        #expect(screen["area"] == "bedroom"); #expect(screen["tv"].isNull)
        _ = try Roles.decode(model["config"].data)
        #expect(await client.requests.allSatisfy { $0["type"] != "flightday/roles/suggest" })
    }
    @Test func pairedTVDoesNotRegisterOrWriteHouseSetup() async {
        let client = OnboardingRecordedClient(scenario: "tv-second"), f = flow(.tv)
        await f.connect(client, clientID: "never-used")
        #expect(f.metadata?.principal == .screen); #expect(!f.admin)
        #expect(f.step == .screen); #expect(f.error == nil)
        await f.saveScreen(); #expect(f.step == .done)
        await f.saveWake(skip: false)
        let requests = await client.requests
        #expect(requests.allSatisfy { !["flightday/screen/register", "flightday/roles/suggest", "flightday/config/update"].contains($0["type"].string ?? "") })
        let actions = requests.filter { $0["type"] == "flightday/action" }
        #expect(actions.count == 2)
        #expect(actions.map { $0["data"]["key"] } == ["screen_scr_test01_night", "screen_scr_test01_alarm"])
    }
    @Test func pairedRecordingRejectsOtherScreensAndHouseWidePreview() async {
        let client = OnboardingRecordedClient(scenario: "tv-second")
        await #expect(throws: FlightDayCommandError.self) {
            try await client.command(["type": "flightday/action", "action": "set", "data": ["key": "screen_scr_other01_night", "value": "dark"]])
        }
        await #expect(throws: FlightDayCommandError.self) {
            try await client.command(["type": "flightday/action", "action": "test_alarm", "data": ["seconds": 60, "screens": ["scr_other01"]]])
        }
    }
    @Test func firstHouseTVWaitsForAdminAndIsNeverPromoted() async {
        let client = OnboardingRecordedClient(scenario: "tv-wait"), f = flow(.tv)
        await f.connect(client, clientID: "never-used"); await f.saveScreen()
        #expect(f.step == .integration); #expect(f.waitingForHouseSetup)
        await f.refreshHouseSetup(); #expect(f.waitingForHouseSetup)
        await f.acceptSuggestions(skip: false); #expect(f.waitingForHouseSetup)
        #expect(await client.setupComplete == false)
        await client.finishHouseSetup(); await f.refreshHouseSetup()
        #expect(f.step == .done); #expect(!f.waitingForHouseSetup)
        #expect(f.metadata?.principal == .screen); #expect(!f.admin)
        #expect(await client.requests.allSatisfy { !["flightday/screen/register", "flightday/config/update", "flightday/roles/suggest"].contains($0["type"].string ?? "") })
    }
    @Test func pairingBackoffWaitsForExactRetryAfter() async {
        let fake = OnboardingRecordedPairing(crowded: true, now: now), s = session(fake)
        await s.begin(base: base, now: now)
        #expect(s.state == .backoff); #expect(s.retrySeconds(now: now) == 17)
        await s.tick(now: now.addingTimeInterval(16)); #expect(await fake.starts == 1)
        await fake.advance(to: now.addingTimeInterval(17)); await s.tick(now: now.addingTimeInterval(17))
        #expect(await fake.starts == 2); #expect(s.state == .waiting); #expect(s.retryAt == nil)
    }
    @Test func pairingUsesSecretAndAcceptsTokenExactlyOnce() async {
        let fake = OnboardingRecordedPairing(now: now), s = session(fake)
        await s.begin(base: base, now: now)
        #expect(s.code?.approvalURL.absoluteString == "http://192.0.2.41:8123/flightday/pair?code=7K3QM2")
        await s.tick(now: now); #expect(s.state == .waiting)
        await fake.approve(); await fake.advance(to: now.addingTimeInterval(3)); await s.tick(now: now.addingTimeInterval(3))
        #expect(s.state == .approved); #expect(s.connection?.pairedScreen == true); #expect(s.connection?.mode == .v3)
        #expect(s.code == nil); #expect(s.screen["id"] == "scr_test01")
        #expect(s.approvalURL?.absoluteString == "http://192.0.2.41:8123/flightday/pair?code=7K3QM2")
        await s.tick(now: now.addingTimeInterval(6)); await s.tick(now: now.addingTimeInterval(9))
        #expect(await fake.delivered == 1); #expect(await fake.polls == 2)
    }
    @Test func expiredPairingRenewsAndDenialNeverSavesAConnection() async {
        let fake = OnboardingRecordedPairing(now: now), s = session(fake)
        await s.begin(base: base, now: now)
        let old = s.code
        await fake.advance(to: now.addingTimeInterval(600)); await s.tick(now: now.addingTimeInterval(600))
        #expect(s.renewed); #expect(s.code?.display != old?.display); #expect(await fake.starts == 2)
        #expect(s.approvalURL == s.code?.approvalURL); #expect(s.approvalURL != old?.approvalURL)
        await fake.deny(); await s.tick(now: now.addingTimeInterval(600))
        #expect(s.state == .denied); #expect(s.connection == nil)
        await s.cancel(); #expect(s.state == .idle); #expect(s.code == nil); #expect(s.approvalURL == nil)
    }
    @Test(arguments: [(403, "not_local", TelevisionPairingSession.State.notLocal), (503, "pairing_disabled", .unavailable)])
    func pairingExplainsLocalAndIntegrationRequirements(_ response: (Int, String, TelevisionPairingSession.State)) async {
        let s = TelevisionPairingSession { base in
            FlightDayPairing(base: base, responseFetch: { _ in (JSONValue.object(["code": .string(response.1)]).data, response.0, [:]) })
        }
        await s.begin(base: base, now: now)
        #expect(s.state == response.2); #expect(s.connection == nil)
    }
    @Test func pollFailureHidesTheOldCodeAndCanRetry() async {
        let fake = OnboardingRecordedPairing(now: now)
        let s = TelevisionPairingSession { base in
            FlightDayPairing(base: base, responseFetch: { request in
                if request.url?.lastPathComponent == "poll" {
                    return (JSONValue.object(["code": "pairing_disabled"]).data, 503, [:])
                }
                return try await fake.response(request)
            })
        }
        await s.begin(base: base, now: now)
        #expect(s.code != nil); #expect(s.state == .waiting)
        await s.tick(now: now)
        #expect(s.state == .unavailable); #expect(s.code == nil); #expect(s.connection == nil)
        await s.begin(base: base, now: now)
        #expect(s.state == .waiting); #expect(s.code != nil)
    }
    @Test func cancelDiscardsAnInFlightCode() async {
        let delayed = DelayedPairingStart()
        let s = TelevisionPairingSession { base in FlightDayPairing(base: base, responseFetch: { await delayed.fetch($0) }) }
        let task = Task { await s.begin(base: base, now: now) }
        await delayed.waitForStart()
        await s.cancel(); await delayed.finish(now: now); await task.value
        #expect(s.state == .idle); #expect(s.code == nil); #expect(s.connection == nil)
    }
    @Test func watchInheritsAConnectionAndHasNoSetupWizard() throws {
        #expect(PlatformSetupPolicy.watchNeedsPhone(hasConnection: false, demo: false))
        let config = ConnectionConfig(haURL: base.absoluteString, haToken: "sample-9", wallhubURL: "", haMode: .v3)
        let received = try JSONDecoder().decode(ConnectionConfig.self, from: JSONEncoder().encode(config))
        #expect(!PlatformSetupPolicy.watchNeedsPhone(hasConnection: received.ha != nil, demo: false))
        #expect(!PlatformSetupPolicy.watchNeedsPhone(hasConnection: false, demo: true))
    }
}

private actor DelayedPairingStart {
    typealias Response = (Data, Int, [String: String])
    private var pending: CheckedContinuation<Response, Never>?
    private var waiter: CheckedContinuation<Void, Never>?
    func fetch(_ request: URLRequest) async -> Response {
        await withCheckedContinuation { continuation in
            pending = continuation; waiter?.resume(); waiter = nil
        }
    }
    func waitForStart() async {
        if pending != nil { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func finish(now: Date) {
        let response: JSONValue = ["code": "7K3Q-M2", "expires_at": .string(ISO.string(now.addingTimeInterval(600))), "poll_interval_s": 3, "approve_path": "/flightday/pair?code=7K3QM2"]
        pending?.resume(returning: (response.data, 200, [:])); pending = nil
    }
}
