import Foundation
import Testing
@testable import FlightDayCore

/// Models the contracted server retirement rules, without a network or any stored production credential.
private actor RotationServer {
    private var active = "fixture-old"
    private var pending: (String, Date)?
    private var generation = 0
    func rotate(using old: String, id: UUID, at now: Date, loseResponse: Bool = false) throws -> String {
        guard old == active else { throw HAError.unauthorized }
        generation += 1
        let token = "sample-new-\(generation)"
        pending = (token, now) // Same/new id both revoke the unused candidate and re-mint.
        if loseResponse { throw HAError.unreachable("Recorded response loss") }
        return token
    }
    func authenticate(_ token: String, at now: Date, loseAcknowledgement: Bool = false) throws -> JSONValue {
        if token == active { return ["type": "auth_ok"] }
        guard let pending, token == pending.0, now.timeIntervalSince(pending.1) < 86400 else { throw HAError.unauthorized }
        active = token; self.pending = nil
        if loseAcknowledgement { throw HAError.unreachable("Recorded acknowledgement loss") }
        return ["type": "auth_ok"]
    }
}

@Suite struct ScreenCredentialTransitionTests {
    let now = Date(timeIntervalSince1970: 2_000_000)
    @Test func responseAndSecureRoundTripKeepBothCredentialsUntilAuthOK() async throws {
        let server = RotationServer()
        var state = PendingScreenCredential(activeToken: "fixture-old")
        try state.receive(await server.rotate(using: state.activeToken, id: state.rotateID, at: now), now: now)
        let saved = try JSONDecoder().decode(PendingScreenCredential.self, from: JSONEncoder().encode(state))
        #expect(saved.activeToken == "fixture-old" && saved.pendingToken != nil && saved.rotateID == state.rotateID)
        let receipt = try await ScreenCredentialAuthentication.authenticate(saved) { token in try await server.authenticate(token, at: saved.pendingSince!) }
        try state.confirm(receipt)
        #expect(state.activeToken == saved.pendingToken && state.pendingToken == nil)
        await #expect(throws: HAError.self) { try await server.authenticate("fixture-old", at: now) }
    }
    @Test func unusedPendingTokenPastTwentyFourHoursNeverLosesOldCredential() async throws {
        let server = RotationServer()
        var state = PendingScreenCredential(activeToken: "fixture-old")
        let token = try await server.rotate(using: state.activeToken, id: state.rotateID, at: now)
        try state.receive(token, now: now)
        let expired = now.addingTimeInterval(86401), saved = state
        #expect(state.pendingMayHaveExpired(now: expired) && state.activeToken == "fixture-old")
        await #expect(throws: HAError.self) {
            try await ScreenCredentialAuthentication.authenticate(saved) { token in try await server.authenticate(token, at: expired) }
        }
        #expect(try await server.authenticate(state.activeToken, at: expired)["type"].string == "auth_ok")
        let fresh = try await server.rotate(using: state.activeToken, id: state.rotateID, at: expired)
        #expect(fresh != token)
        try state.receive(fresh, now: expired)
        #expect(state.activeToken == "fixture-old" && state.rotateID == saved.rotateID)
    }
    @Test func lostResponseRetriesSamePersistedIDAndRevokesUnusedCandidate() async throws {
        let server = RotationServer(), state = PendingScreenCredential(activeToken: "fixture-old")
        await #expect(throws: HAError.self) { try await server.rotate(using: state.activeToken, id: state.rotateID, at: now, loseResponse: true) }
        let fresh = try await server.rotate(using: state.activeToken, id: state.rotateID, at: now)
        #expect(state.activeToken == "fixture-old" && state.pendingToken == nil)
        await #expect(throws: HAError.self) { try await server.authenticate("sample-new-1", at: now) }
        #expect(try await server.authenticate(fresh, at: now)["type"].string == "auth_ok")
    }
    @Test func failedReconnectKeepsBothAndAllowsRemintWithNewID() async throws {
        let server = RotationServer()
        var state = PendingScreenCredential(activeToken: "fixture-old")
        try state.receive(await server.rotate(using: state.activeToken, id: state.rotateID, at: now), now: now)
        let saved = state
        await #expect(throws: HAError.self) { try await ScreenCredentialAuthentication.authenticate(saved) { _ in throw HAError.unreachable("Recorded reconnect failure") } }
        #expect(state.activeToken == "fixture-old" && state.pendingToken == saved.pendingToken)
        let fresh = try await server.rotate(using: state.activeToken, id: UUID(), at: now)
        #expect(fresh != saved.pendingToken)
    }
    @Test func lostAuthAcknowledgementCanResumePendingTokenEvenAfterTwentyFourHours() async throws {
        let server = RotationServer()
        var state = PendingScreenCredential(activeToken: "fixture-old")
        try state.receive(await server.rotate(using: state.activeToken, id: state.rotateID, at: now), now: now)
        let saved = state, clock = now
        await #expect(throws: HAError.self) { try await ScreenCredentialAuthentication.authenticate(saved) { token in try await server.authenticate(token, at: clock, loseAcknowledgement: true) } }
        #expect(state.activeToken == "fixture-old" && state.pendingToken != nil)
        let later = now.addingTimeInterval(86401)
        let receipt = try await ScreenCredentialAuthentication.authenticate(saved) { token in try await server.authenticate(token, at: later) }
        try state.confirm(receipt)
        #expect(state.activeToken == saved.pendingToken)
    }
    @Test func nonAuthOKCannotConfirmOrExposeCredentials() async throws {
        var state = PendingScreenCredential(activeToken: "fixture-old")
        try state.receive("fixture-new", now: now)
        let saved = state
        await #expect(throws: HAError.self) { try await ScreenCredentialAuthentication.authenticate(saved) { _ in ["type": "auth_invalid"] } }
        #expect(state.activeToken == "fixture-old")
        #expect(!String(reflecting: state).contains("fixture-old") && !String(reflecting: state).contains("fixture-new"))
    }
}
