import Foundation
import Testing
@testable import FlightDayCore

private actor SwitchWire: FlightDayWire {
    var state = "installed"
    var hold = false
    var unloaded = false
    func set(_ state: String, hold: Bool = false, unloaded: Bool = false) { self.state = state; self.hold = hold; self.unloaded = unloaded }
    func command(_ payload: JSONValue) async throws -> JSONValue {
        if unloaded { throw FlightDayCommandError("unknown_command") }
        return ["contract": 3, "principal": "admin", "switch_state": .string(state), "legacy_hold": .bool(hold)]
    }
    func subscribe(_ payload: JSONValue) async throws -> AsyncThrowingStream<JSONValue, Error> { AsyncThrowingStream { $0.finish() } }
    func close() async {}
}
private actor SwitchWake {
    var state = "idle"
    func set(_ state: String) { self.state = state }
    func rows() -> [HAEntity] { [HAEntity(entityID: "input_select.launch_state", state: state)] }
}
private final class SwitchFinalFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}
struct HouseSwitchTests {
    @Test func finalDuringLegacyWakeDefersThenCompletesWithoutGettingStuck() async throws {
        let wire = SwitchWire(), wake = SwitchWake(), terminal = SwitchFinalFlag()
        let connection = HAConnection(baseURL: URL(string: "https://fixture.invalid")!, token: "sample-6", mode: .legacyV2)
        let client = HouseSwitchClient(connection, wireFactory: { _ in wire }, readStates: { await wake.rows() }, reportSeen: { _ in }, loadFinal: { terminal.get() }, saveFinal: { terminal.set() })
        await wake.set("countdown"); try await client.prepare(); #expect(client.contract == 2)
        await wire.set("final"); try await client.prepare(); #expect(client.contract == 2)
        await wake.set("up"); try await client.prepare(); #expect(client.contract == 3)
        await wire.set("shadow"); try await client.prepare(); #expect(client.contract == 3)
    }
    @Test func installedShadowHoldLiveRollbackAndUnload() async throws {
        let wire = SwitchWire(), wake = SwitchWake(), terminal = SwitchFinalFlag()
        let connection = HAConnection(baseURL: URL(string: "https://fixture.invalid")!, token: "sample-6", mode: .legacyV2)
        let client = HouseSwitchClient(connection, wireFactory: { _ in wire }, readStates: { await wake.rows() }, reportSeen: { _ in }, loadFinal: { terminal.get() }, saveFinal: { terminal.set() })
        for state in ["installed", "shadow", "engine_live", "live"] {
            await wire.set(state, hold: state == "live")
            try await client.prepare(); #expect(client.contract == 2)
        }
        await wire.set("live"); try await client.prepare(); #expect(client.contract == 3)
        for state in ["countdown", "ringing", "snoozed"] {
            await wake.set(state); await wire.set("shadow")
            try await client.prepare(); #expect(client.contract == 3)
        }
        await wake.set("up"); try await client.prepare(); #expect(client.contract == 2)
        await wire.set("final"); try await client.prepare(); #expect(client.contract == 3)
        await wire.set("installed", unloaded: true); try await client.prepare(); #expect(client.contract == 3)
        let restarted = HouseSwitchClient(connection, wireFactory: { _ in wire }, readStates: { throw FlightDayCommandError("legacy_forbidden") }, reportSeen: { _ in }, loadFinal: { terminal.get() }, saveFinal: { terminal.set() })
        try await restarted.prepare(); #expect(restarted.contract == 3)
    }
}

struct HouseSeenPayloadTests {
    @Test(arguments: ["installed", "shadow", "engine_live", "live", "final", "absent"])
    func exactKeys(_ state: String) {
        let value = state == "absent" ? nil : state
        let contract = ["live", "final"].contains(state) ? 3 : 2
        let payload = HouseSwitchClient.seenPayload(contract: contract, state: value, version: "1.10.6")
        #expect(payload == .object(["client_level": 2, "contract": .number(Double(contract)), "backend": .string(contract == 3 ? "v3" : "legacy"), "app_version": "1.10.6", "platform": "apple", "switch_state_seen": value.map(JSONValue.string) ?? .null, "credential": "legacy"]))
    }
}

struct HouseHubCredentialTests {
    @Test(arguments: ["legacy", "screen", "person"]) func exactKind(_ kind: String) {
        let body = HouseSwitchClient.seenPayload(contract: 3, state: "live", version: "2.0", credential: kind)
        #expect(body == .object(["client_level": 2, "contract": 3, "backend": "v3", "app_version": "2.0", "platform": "apple", "switch_state_seen": "live", "credential": .string(kind)]))
        #expect(HouseSwitchClient.seenPayload(contract: 2, state: "shadow", version: "2.0", credential: kind)["credential"].string == "legacy")
    }
}

struct HouseHeartbeatVersionTests {
    @Test func hubVersionIncludesBuild() {
        #expect(HouseSwitchClient.versionLabel(marketingVersion: "2.0", build: "42") == "2.0 (42)")
        let marketing = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        #expect(HouseSwitchClient.heartbeatVersion == "\(marketing) (\(build))")
    }
}

private actor SeenRecorder {
    var requests: [JSONValue] = []
    var statuses: [Int]
    init(_ statuses: [Int]) { self.statuses = statuses }
    func send(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(try JSONValue.parse(request.httpBody!))
        let status = statuses.isEmpty ? 204 : statuses.removeFirst()
        if status == 0 { throw URLError(.notConnectedToInternet) }
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}
@Suite struct ClientLevelTests {
    @Test(arguments: [JSONValue.null, .string("3"), .bool(true), .number(2.5), .object([:]), .number(2), .number(1)])
    func compatible(_ value: JSONValue) { #expect(ClientCompatibility.supports(value)) }
    @Test func futureLevel() { #expect(!ClientCompatibility.supports(.number(3))) }
    @Test(arguments: [204, 422, 429, 0])
    func hubRetriesAndContinues(_ status: Int) async {
        let recorder = SeenRecorder([status, status, 204])
        let sender = HubSeenTransport()
        let request = URLRequest(url: URL(string: "https://hub.invalid/v1/screens/fixture/seen")!)
        let body = HouseSwitchClient.seenPayload(contract: 2, state: "shadow", version: "1.0")
        await sender.send(request, body: body, transport: { try await recorder.send($0) })
        await sender.send(request, body: body, transport: { try await recorder.send($0) })
        let calls = await recorder.requests
        #expect(calls.count == (status == 422 ? 3 : 2))
        #expect(calls[0].object.keys.sorted() == ["app_version", "backend", "client_level", "contract", "credential", "platform", "switch_state_seen"])
        if status == 422 {
            var six = body.object; six["client_level"] = nil
            #expect(calls[1] == .object(six)); #expect(calls[2] == .object(six))
        } else { #expect(calls[1]["client_level"] == .number(2)) }
        // A fresh app process gets a fresh reporter and offers the level again.
        let fresh = HubSeenTransport()
        await fresh.send(request, body: body, transport: { try await recorder.send($0) })
        #expect(await recorder.requests.last?["client_level"] == .number(2))
    }
}
