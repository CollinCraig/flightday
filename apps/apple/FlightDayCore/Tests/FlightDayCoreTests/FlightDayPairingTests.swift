import Foundation
import Testing
@testable import FlightDayCore

private actor PairHTTP {
    private(set) var calls: [URLRequest] = []
    private let responses: [(JSONValue, Int)]
    init(_ responses: [(JSONValue, Int)]) { self.responses = responses }
    func fetch(_ request: URLRequest) throws -> (Data, Int) {
        let index = calls.count; calls.append(request)
        guard responses.indices.contains(index) else { throw HAError.protocolError("Unexpected fixture request") }
        return (responses[index].0.data, responses[index].1)
    }
    func hasValidSecretExchange() -> Bool {
        guard calls.count >= 2, let body = calls[0].httpBody, let payload = try? JSONValue.parse(body),
              let secret = payload["secret"].string, secret.count == 43 else { return false }
        return calls[1].value(forHTTPHeaderField: "X-Flightday-Pair-Secret") == secret && calls.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil && $0.url?.query?.contains(secret) != true }
    }
}

@Suite struct FlightDayPairingTests {
    let now = ISO.parse("2026-11-14T12:00:00Z")!
    let base = URL(string: "https://pairing.fixture.invalid")!
    var started: JSONValue { ["code": "7K3Q-M2", "expires_at": "2026-11-14T12:10:00Z", "poll_interval_s": 3, "approve_path": "/flightday/pair?code=7K3QM2"] }

    @Test func pairingUsesMemorySecretAndReturnsOnlyPairedV3Credentials() async throws {
        let http = PairHTTP([(started, 200), (["status": "pending"], 200), (["status": "approved", "screen": ["id": "scr_sample"], "token_type": "long_lived", "access_token": "sample-6"], 200)])
        let pairing = FlightDayPairing(base: base, fetch: { try await http.fetch($0) })
        let code = try await pairing.start(name: "Sample TV", kind: "tv", platform: "tvos", version: "2.0", now: now)
        #expect(code.display == "7K3Q-M2" && code.pollInterval == 3)
        guard case .pending = try await pairing.poll(now: now) else { Issue.record("Expected pending"); return }
        await #expect(throws: FlightDayCommandError.self) { try await pairing.poll(now: now.addingTimeInterval(1)) }
        guard case .approved(let connection, _) = try await pairing.poll(now: now.addingTimeInterval(3)) else { Issue.record("Expected approved"); return }
        #expect(connection.mode == .v3 && connection.pairedScreen)
        #expect(await http.hasValidSecretExchange())
        await #expect(throws: FlightDayCommandError.self) { try await pairing.poll(now: now.addingTimeInterval(6)) }
        #expect(await http.calls.count == 3)
    }
    @Test func expirationAndDenialClearTheSecretAndDoNotFallBack() async throws {
        let http = PairHTTP([(started, 200), (["status": "denied"], 200)])
        let pairing = FlightDayPairing(base: base, fetch: { try await http.fetch($0) })
        _ = try await pairing.start(name: "TV", kind: "tv", platform: "tvos", version: "2.0", now: now)
        guard case .denied = try await pairing.poll(now: now) else { Issue.record("Expected denied"); return }
        await #expect(throws: FlightDayCommandError.self) { try await pairing.poll(now: now.addingTimeInterval(5)) }
        #expect(await http.calls.count == 2)
        let expiredHTTP = PairHTTP([(started, 200)])
        let expired = FlightDayPairing(base: base, fetch: { try await expiredHTTP.fetch($0) })
        _ = try await expired.start(name: "TV", kind: "tv", platform: "tvos", version: "2.0", now: now)
        await #expect(throws: FlightDayCommandError.self) { try await expired.poll(now: now.addingTimeInterval(601)) }
        #expect(await expiredHTTP.calls.count == 1)
    }
    @Test(arguments: ["not_local", "pairing_disabled", "rate_limited"])
    func pairingErrorsNeverMintAnAdminToken(_ code: String) async throws {
        let http = PairHTTP([(["code": .string(code)], code == "not_local" ? 403 : code == "rate_limited" ? 429 : 503)])
        let pairing = FlightDayPairing(base: base, fetch: { try await http.fetch($0) })
        await #expect(throws: FlightDayCommandError.self) { try await pairing.start(name: "TV", kind: "tv", platform: "tvos", version: "2.0", now: now) }
        #expect(await http.calls.count == 1)
    }
    @Test func cancellationDoesNotPollOrPersistCredentials() async throws {
        let http = PairHTTP([(started, 200)])
        let pairing = FlightDayPairing(base: base, fetch: { try await http.fetch($0) })
        _ = try await pairing.start(name: "TV", kind: "tv", platform: "tvos", version: "2.0", now: now)
        await pairing.cancel()
        await #expect(throws: FlightDayCommandError.self) { try await pairing.poll(now: now) }
        #expect(await http.calls.count == 1)
    }
}
