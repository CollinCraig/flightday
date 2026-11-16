import Foundation
import Testing
@testable import FlightDayCore

@Suite @MainActor struct TelevisionCredentialRotationTests {
    private let start = ISO.parse("2026-11-14T12:00:00Z")!
    private func config() -> ConnectionConfig {
        ConnectionConfig(haURL: "http://192.0.2.41:8123", haToken: "sample-1", wallhubURL: "", haMode: .v3, pairedScreen: true)
    }
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "tv-rotation-test-" + UUID().uuidString)! }
    private func controller(_ vault: RotationMemoryVault, _ server: OnboardingRecordedClient, _ clock: RotationTestClock,
                            _ defaults: UserDefaults, mode: RotationReconnectRecording.Mode = .normal) -> TelevisionCredentialRotation {
        let reconnect = RotationReconnectRecording(mode: mode)
        return TelevisionCredentialRotation(defaults: defaults, vault: vault, request: { connection, id in
            let client = rotationClient(connection, server: server)
            let result = try await client.command(["type": "flightday/screen/rotate", "rotate_id": .string(id.uuidString.lowercased())])
            guard let token = result["access_token"].string else { throw FlightDayCommandError("invalid") }
            return token
        }, authenticate: { connection, screenID in
            try await reconnect.probe(connection, screenID: screenID, server: server, clock: clock)
            await vault.noteAuthenticated(connection.token)
        }, clock: { clock.now })
    }
    private func run(_ controller: TelevisionCredentialRotation, _ vault: RotationMemoryVault, build: String = "install/1/1") async -> TelevisionCredentialRotation.Outcome {
        await controller.attempt(config: vault.active, screenID: "scr_test01", installedBuild: build,
            current: { vault.active }, suspend: { vault.suspends += 1 }, activate: { vault.active = $0 },
            recovery: { vault.recoveries.append($0) })
    }
    @Test func authenticatesBeforePromotingAndRemovingOldCredential() async throws {
        let server = OnboardingRecordedClient(scenario: "tv-second"), clock = RotationTestClock(start)
        await server.setRotationClock(start)
        let vault = RotationMemoryVault(config()), c = controller(vault, server, clock, defaults())
        #expect(await run(c, vault) == .rotated)
        #expect(vault.active.haToken != config().haToken); #expect(vault.record == nil)
        #expect(vault.deletedOld == 1); #expect(vault.promotions == 1); #expect(vault.recoveries.isEmpty)
        #expect(vault.events == ["save-id", "save-both", "auth-new", "save-auth", "promote", "delete-old"])
        let request = try #require(await server.requests.first { $0["type"] == "flightday/screen/rotate" })
        #expect(Set(request.object.keys) == ["type", "rotate_id"])
        #expect(request["rotate_id"].string.flatMap(UUID.init(uuidString:)) != nil)
        await #expect(throws: HAError.self) { try await server.authenticateRotation("sample-1") }
        try await server.authenticateRotation(vault.active.haToken)
    }
    @Test func failureKeepsOldAndUUIDAndRetriesOnlyOnNextLaunch() async throws {
        let server = OnboardingRecordedClient(scenario: "tv-second", rotationFails: true), clock = RotationTestClock(start), prefs = defaults()
        await server.setRotationClock(start)
        let vault = RotationMemoryVault(config()), c = controller(vault, server, clock, prefs)
        #expect(await run(c, vault) == .failed)
        let id = try #require(vault.record?.rotateID)
        #expect(vault.active == config()); #expect(vault.record?.old == config()); #expect(vault.record?.pending == nil)
        #expect(vault.deletedOld == 0); #expect(vault.recoveries.isEmpty)
        #expect(await run(c, vault) == .ignored); #expect(await server.rotationAttempts == 1)
        await server.setRotationFailure(false)
        #expect(await run(controller(vault, server, clock, prefs), vault) == .rotated)
        #expect(await server.rotationIDs == [id, id])
    }
    @Test func lostResponseReMintsWithPersistedIDAndOldTokenStillWorks() async throws {
        let server = OnboardingRecordedClient(scenario: "tv-second"), clock = RotationTestClock(start), prefs = defaults()
        await server.setRotationClock(start); await server.loseNextRotationResponse()
        let vault = RotationMemoryVault(config())
        #expect(await run(controller(vault, server, clock, prefs), vault) == .failed)
        let id = try #require(vault.record?.rotateID)
        #expect(vault.active == config()); #expect(vault.deletedOld == 0)
        try await server.authenticateRotation(vault.active.haToken)
        #expect(await run(controller(vault, server, clock, prefs), vault) == .rotated)
        #expect(await server.rotationIDs == [id, id]); #expect(vault.recoveries.isEmpty)
    }
    @Test func failedReconnectKeepsBothUntilNextLaunchAuthenticatesCandidate() async throws {
        let server = OnboardingRecordedClient(scenario: "tv-second"), clock = RotationTestClock(start), prefs = defaults()
        await server.setRotationClock(start)
        let vault = RotationMemoryVault(config())
        #expect(await run(controller(vault, server, clock, prefs, mode: .failBeforeAuth), vault) == .failed)
        let pending = try #require(vault.record?.pending)
        #expect(vault.active == config()); #expect(vault.record?.old == config()); #expect(!pending.haToken.isEmpty)
        #expect(vault.deletedOld == 0); #expect(vault.promotions == 0)
        #expect(await run(controller(vault, server, clock, prefs), vault) == .rotated)
        #expect(vault.active.haToken == pending.haToken); #expect(await server.rotationAttempts == 1)
    }
    @Test func unusedCandidateAfterTwentyFourHoursLeavesOldValidAndRetriesRotation() async throws {
        let server = OnboardingRecordedClient(scenario: "tv-second"), clock = RotationTestClock(start)
        await server.setRotationClock(start)
        let vault = RotationMemoryVault(config())
        // The SAME attempt receives/stages its token, then simulates a long-running TV first using it after 24 h.
        let c = controller(vault, server, clock, defaults(), mode: .delayFirstAuthPastExpiry)
        #expect(await run(c, vault) == .rotated)
        #expect(clock.now == start.addingTimeInterval(24 * 60 * 60 + 1))
        let ids = await server.rotationIDs
        #expect(ids.count == 2); #expect(ids.first == ids.last)
        #expect(vault.events.filter { $0 == "save-both" }.count == 2)
        #expect(vault.deletedOld == 1); #expect(vault.recoveries.isEmpty)
        try await server.authenticateRotation(vault.active.haToken)
    }
    @Test func lostAuthAcknowledgementDoesNotDiscardNewTokenAfterTwentyFourHours() async throws {
        let server = OnboardingRecordedClient(scenario: "tv-second"), clock = RotationTestClock(start), prefs = defaults()
        await server.setRotationClock(start)
        let vault = RotationMemoryVault(config())
        #expect(await run(controller(vault, server, clock, prefs, mode: .loseAfterAuth), vault) == .failed)
        let pending = try #require(vault.record?.pending)
        #expect(vault.active == config()); #expect(vault.deletedOld == 0); #expect(vault.recoveries.isEmpty)
        clock.now = start.addingTimeInterval(25 * 60 * 60); await server.setRotationClock(clock.now)
        #expect(await run(controller(vault, server, clock, prefs), vault) == .rotated)
        #expect(vault.active.haToken == pending.haToken); #expect(await server.rotationAttempts == 1)
    }
    @Test func failedPromotionRetainsAuthenticatedCandidateAndOldBackupForRecovery() async throws {
        let server = OnboardingRecordedClient(scenario: "tv-second"), clock = RotationTestClock(start), prefs = defaults()
        await server.setRotationClock(start)
        let vault = RotationMemoryVault(config()); vault.allowPromotion = false
        #expect(await run(controller(vault, server, clock, prefs), vault) == .failed)
        #expect(vault.record?.authenticated == true); #expect(vault.record?.old == config())
        #expect(vault.record?.pending != nil); #expect(vault.active == config()); #expect(vault.deletedOld == 0)
        vault.allowPromotion = true
        #expect(await run(controller(vault, server, clock, prefs), vault) == .rotated)
        #expect(await server.rotationAttempts == 1); #expect(vault.deletedOld == 1)
    }
    @Test func pendingSaveFailureNeverAuthenticatesOrDeletesTheOldCredential() async throws {
        let server = OnboardingRecordedClient(scenario: "tv-second"), clock = RotationTestClock(start), prefs = defaults()
        await server.setRotationClock(start)
        let vault = RotationMemoryVault(config()); vault.failSaveNumber = 2
        #expect(await run(controller(vault, server, clock, prefs), vault) == .failed)
        #expect(vault.active == config()); #expect(vault.record?.pending == nil); #expect(vault.deletedOld == 0)
        #expect(await server.rotationAuthentications.allSatisfy { $0 == "sample-1" })
        vault.failSaveNumber = nil
        #expect(await run(controller(vault, server, clock, prefs), vault) == .rotated)
    }
    @Test func ninetyDayBoundaryAndUpgradeTriggerFreshIDs() async {
        let server = OnboardingRecordedClient(scenario: "tv-second"), clock = RotationTestClock(start), prefs = defaults()
        await server.setRotationClock(start)
        let vault = RotationMemoryVault(config()), c = controller(vault, server, clock, prefs)
        #expect(await run(c, vault) == .rotated)
        clock.now = start.addingTimeInterval(90 * 24 * 60 * 60 - 1); await server.setRotationClock(clock.now)
        #expect(await run(c, vault) == .notDue); #expect(await server.rotationAttempts == 1)
        clock.now = clock.now.addingTimeInterval(1); await server.setRotationClock(clock.now)
        #expect(await run(c, vault) == .rotated); #expect(await server.rotationAttempts == 2)
        #expect(await run(c, vault, build: "install/1/2") == .rotated)
        #expect(await server.rotationAttempts == 3); #expect(Set(await server.rotationIDs).count == 3)
        let a = TelevisionCredentialRotation.installedBuild(version: "1", build: "2", defaults: prefs)
        #expect(TelevisionCredentialRotation.installedBuild(version: "1", build: "2", defaults: prefs) == a)
        #expect(TelevisionCredentialRotation.installedBuild(version: "1", build: "2", defaults: defaults()) != a)
    }
}

@MainActor private final class RotationTestClock {
    var now: Date
    init(_ now: Date) { self.now = now }
    func advancePastExpiry() -> Date { now = now.addingTimeInterval(24 * 60 * 60 + 1); return now }
}

@MainActor private final class RotationMemoryVault: TelevisionRotationVault {
    var active: ConnectionConfig
    var record: TelevisionRotationRecord?
    var allowPromotion = true
    var failSaveNumber: Int?
    var saves = 0, promotions = 0, deletedOld = 0, suspends = 0
    var recoveries: [ScreenRecovery] = []
    var events: [String] = []
    private var authenticated: Set<String> = []
    init(_ active: ConnectionConfig) { self.active = active }
    func load() throws -> TelevisionRotationRecord? { record }
    func save(_ value: TelevisionRotationRecord) -> Bool {
        saves += 1
        if saves == failSaveNumber { return false }
        record = value
        events.append(value.authenticated ? "save-auth" : value.pending == nil ? "save-id" : "save-both")
        return true
    }
    func noteAuthenticated(_ token: String) {
        authenticated.insert(token)
        if token == record?.pending?.haToken { events.append("auth-new") }
    }
    func promote(_ value: TelevisionRotationRecord) -> Bool {
        guard allowPromotion, value.authenticated, let next = value.pending, authenticated.contains(next.haToken),
              record?.old.haToken != nil, record?.pending?.haToken != nil else { return false }
        active = next; promotions += 1; events.append("promote"); return true
    }
    func clearConfirmed(_ id: UUID) -> Bool {
        guard record?.rotateID == id, record?.authenticated == true,
              active.haToken == record?.pending?.haToken, authenticated.contains(active.haToken) else { return false }
        record = nil; deletedOld += 1; events.append("delete-old"); return true
    }
}

private actor RotationReconnectRecording {
    enum Mode: Sendable, Equatable { case normal, failBeforeAuth, loseAfterAuth, delayFirstAuthPastExpiry }
    let mode: Mode
    private var delayed = false
    init(mode: Mode) { self.mode = mode }
    func probe(_ connection: HAConnection, screenID: String, server: OnboardingRecordedClient, clock: RotationTestClock) async throws {
        if mode == .delayFirstAuthPastExpiry, !delayed, connection.token != "sample-1" {
            delayed = true
            let late = await clock.advancePastExpiry()
            await server.setRotationClock(late)
            // I-5: elapsed time alone must NEVER retire the old token.
            try await server.authenticateRotation("sample-1")
        }
        if connection.token != "sample-1", mode == .failBeforeAuth { throw URLError(.cannotConnectToHost) }
        let info = try await rotationClient(connection, server: server).info()
        guard info.screenID == screenID, info.principal == .screen else { throw HAError.unauthorized }
        if connection.token != "sample-1", mode == .loseAfterAuth { throw URLError(.networkConnectionLost) }
    }
}

private func rotationClient(_ connection: HAConnection, server: OnboardingRecordedClient) -> FlightDayV3Client {
    FlightDayV3Client(connection, wire: RotationRecordedWire(server: server, token: connection.token), rest: { _, _, _ in throw FlightDayCommandError("offline_recording") })
}

private struct RotationRecordedWire: FlightDayWire {
    let server: OnboardingRecordedClient
    let token: String
    func command(_ payload: JSONValue) async throws -> JSONValue {
        try await server.authenticateRotation(token)
        return try await server.command(payload)
    }
    func subscribe(_ payload: JSONValue) async throws -> AsyncThrowingStream<JSONValue, Error> { throw FlightDayCommandError("offline_recording") }
    func close() async { }
}
