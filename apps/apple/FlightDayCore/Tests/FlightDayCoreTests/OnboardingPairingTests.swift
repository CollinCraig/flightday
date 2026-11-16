import Foundation
import Testing
@testable import FlightDayCore

@Suite struct OnboardingPairingTests {
    @Test func tooManyPendingPreservesRetryAfter() async throws {
        let fake = OnboardingRecordedPairing(crowded: true)
        let pairing = FlightDayPairing(base: URL(string: "http://192.0.2.41:8123")!, responseFetch: { try await fake.response($0) })
        do {
            _ = try await pairing.start(name: "Test TV", kind: "tv", platform: "tvos", version: "2.0")
            Issue.record("Expected pending-code backoff")
        } catch let error as FlightDayPairing.Backoff {
            #expect(error.code == "too_many_pending")
            #expect(error.retryAfter == 17)
            #expect(error.message == "Other screens are pairing · trying again in 17 s")
        }
        let code = try await pairing.start(name: "Test TV", kind: "tv", platform: "tvos", version: "2.0")
        #expect(code.display == "7K3Q-M2")
    }
    @Test func pollLimitsBelongToEachCode() async throws {
        let fake = OnboardingRecordedPairing()
        let a = FlightDayPairing(base: URL(string: "http://192.0.2.41:8123")!, responseFetch: { try await fake.response($0) })
        let b = FlightDayPairing(base: URL(string: "http://192.0.2.41:8123")!, responseFetch: { try await fake.response($0) })
        _ = try await a.start(name: "TV A", kind: "tv", platform: "tvos", version: "2.0")
        _ = try await b.start(name: "TV B", kind: "tv", platform: "tvos", version: "2.0")
        if case .pending = try await a.poll() {} else { Issue.record("Expected A pending") }
        if case .pending = try await b.poll() {} else { Issue.record("Expected B pending") }
    }
}
