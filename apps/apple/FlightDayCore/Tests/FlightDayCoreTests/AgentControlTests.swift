import Foundation
import Testing
@testable import FlightDayCore

#if DEBUG
@Suite @MainActor struct AgentControlTests {
    let future = "2030-01-01T12:10:00Z"
    func card(scopes: [String] = Array(AgentPairCard.scopesAllowed)) -> JSONValue {
        .object(["id": .string("caa1eebe-d8d8-4ba8-a12a-ef001191c123"), "clientId": .string("chatgpt-dot"),
                 "fingerprint": .string("maple·orbit·lantern·seven"), "scopes": .array(scopes.map(JSONValue.string)),
                 "createdAt": .string("2030-01-01T12:00:00Z"), "expiresAt": .string(future)])
    }
    var confirm: JSONValue { .object(["requestId": .string("sample-request"), "headline": .string("Dot wants to switch the thermostat to Cool"), "expiresAt": .string(future)]) }
    var row: JSONValue { .object(["requestId": .string("sample-action"), "undo": .object(["available": .bool(true), "until": .string(future)])]) }
    func setup(device: AgentAppleDevice = .iphone, owner: Bool = true, admin: Bool = true,
               night: Bool = false, bedroom: Bool = false) -> (AgentControlModel, AgentControlFake) {
        let fake = AgentControlFake(replies: ["agents": .object(["agents": .array([]), "status": .string("on")]),
            "pending": .object(["pending": .array([confirm])]), "activity": .object(["activity": .array([row])]),
            "lines": .object(["lines": .array([])]), "pair": .object(["pending": .array([card()])])])
        return (AgentControlModel(transport: fake, policy: .init(device: device, owner: owner, admin: admin, night: night, bedroom: bedroom)), fake)
    }
    @Test func exactFingerprintAndVoiceOver() throws {
        let f = try AgentFingerprint("maple·orbit·lantern·seven")
        #expect(Array(f.verbatim.utf8) == Array("maple·orbit·lantern·seven".utf8))
        #expect(f.voiceOverLabel == "maple, orbit, lantern, seven")
        for invalid in ["Maple·orbit·lantern·seven", "maple orbit lantern seven", "maple-orbit-lantern-seven", "maple·orbit·lantern", "maple•orbit•lantern•seven"] {
            #expect(throws: AgentControlFailure.self) { try AgentFingerprint(invalid) }
        }
    }
    @Test func pairOnlyAfterTapAndExactBodyOnce() async throws {
        let (model, fake) = setup(); await model.refresh()
        #expect(await fake.calls.allSatisfy { !$0.route.hasPrefix("pair") })
        await model.openPairing()
        // refresh fetches cards only with an explicit open window.
        await model.refresh()
        let card = try #require(model.pairing.first)
        await model.pair(card, approve: true, name: "Dot")
        await model.pair(card, approve: true, name: "Dot")
        let writes = await fake.calls.filter { $0.route == "pair/approve" }
        #expect(writes.count == 1)
        #expect(writes.first?.body?["fingerprint"].string?.utf8.elementsEqual(card.fingerprint.verbatim.utf8) == true)
        #expect(writes.first?.body?["clientId"].string == card.clientID)
        #expect(model.windowEnd == nil)
    }
    @Test func unknownScopesDenyOnlyAndStop() async throws {
        let (model, fake) = setup(); await model.refresh(); await model.openPairing()
        await fake.replace("pair", with: .object(["pending": .array([card(scopes: ["materials:read"])])]))
        await model.refresh(); let card = try #require(model.pairing.first)
        #expect(!card.canApprove)
        await model.pair(card, approve: true, name: "Dot")
        #expect(await fake.calls.filter { $0.route == "pair/approve" }.isEmpty)
        await model.pair(card, approve: false, name: "")
        #expect(await fake.calls.filter { $0.route == "pair/deny" }.count == 1)
        await model.openPairing(); await model.closePairing()
        #expect(model.windowEnd == nil)
    }
    @Test func errorsHaveFixedCopy() {
        let expected = [
            "request_replaced": "That request was replaced. Nothing was paired. Compare the new words before approving.",
            "fingerprint_mismatch": "Those words didn't match. Nothing was paired. Start again on Dot's side.",
            "not_found": "That request is no longer available. Nothing changed.",
            "state_changed": "The house changed since the agent asked · nothing changed.",
            "confirm_expired": "Expired · nothing changed.",
            "expired": "That sign-in expired. Nothing was paired. Start again on Dot's side, then tap Pair an agent.",
            "ambiguous": "More than one sign-in is waiting. Pick the one whose words match Dot's page."]
        for (code, copy) in expected { #expect(AgentControlFailure(code).copy == copy) }
    }
    @Test func failedPairNeverSucceedsAndRetryAfterBlocks() async throws {
        for code in ["request_replaced", "fingerprint_mismatch", "not_found", "expired", "ambiguous", "rate_limited"] {
            let (model, fake) = setup(); await model.refresh(); await model.openPairing(); await model.refresh()
            let card = try #require(model.pairing.first)
            await fake.failNext(.init(code, status: 409, retryAfter: code == "rate_limited" ? 3600 : nil))
            await model.pair(card, approve: true, name: "Dot")
            #expect(model.message?.hasPrefix("Approved") == false)
            if code == "rate_limited" {
                let before = await fake.calls.count; await model.openPairing(); #expect(await fake.calls.count == before)
            }
        }
    }
    @Test func allowDenyUndoAndKillSwitches() async {
        for allow in [true, false] {
            let (model, fake) = setup(); await model.refresh(); await model.decide(confirm, allow: allow)
            let call = await fake.calls.first { $0.route == "pending/sample-request" }
            #expect(call?.body?["decision"].string == (allow ? "allow" : "deny"))
            #expect(call?.body?["by"].string == "iphone")
            #expect(model.pending.isEmpty)
        }
        let (model, fake) = setup(); await model.refresh(); await model.undo(row)
        #expect(await fake.calls.contains { $0.route == "activity/sample-action/undo" })
        #expect(model.activity.first?["undo"]["available"].bool == false)
        await model.updateAgent("dot", field: "pause", value: true)
        await model.setAll(false); await model.revokeAll()
        #expect(await fake.calls.contains { $0.method == "PATCH" && $0.route == "agents/dot" && $0.body?["pause"].bool == true })
        #expect(await fake.calls.contains { $0.route == "revoke-all" })
    }
    @Test func staleConfirmsNeverSend() async {
        for code in ["state_changed", "confirm_expired", "not_found"] {
            let (model, fake) = setup(); await model.refresh(); await fake.failNext(.init(code))
            await model.decide(confirm, allow: true)
            #expect(model.message == AgentControlFailure(code).copy)
        }
        let (model, fake) = setup(); let expired: JSONValue = .object(["requestId": .string("old"), "expiresAt": .string("2000-01-01T00:00:00Z")])
        await fake.replace("pending", with: .object(["pending": .array([expired])]))
        await model.refresh(); await model.decide(expired, allow: true)
        #expect(model.pendingCount == 0)
        #expect(await fake.calls.allSatisfy { $0.method == "GET" })
    }
    @Test func surfaceMatrixAndFeatureDisabled() async {
        for device in AgentAppleDevice.allCases {
            for blocked in [false, true] {
                let (model, fake) = setup(device: device, night: blocked)
                await model.refresh(); await model.openPairing(); await model.decide(confirm, allow: true); await model.revokeAll()
                if device == .watch || device == .tv || blocked {
                    #expect(await fake.calls.allSatisfy { $0.method == "GET" })
                    #expect(!model.policy.canManage)
                }
            }
        }
        let (bedroom, bedroomFake) = setup(bedroom: true); await bedroom.refresh()
        #expect(!bedroom.visible); #expect(await bedroomFake.calls.isEmpty)
        let (model, fake) = setup(); await model.refresh(); await fake.failNext(.init("not_configured", status: 503)); await model.refresh()
        #expect(!model.visible && model.pending.isEmpty && model.pairing.isEmpty)
        await fake.replace("agents", with: .object(["featureEnabled": .bool(false)])); await model.refresh(); #expect(!model.visible)
        let (nonAdmin, nonAdminFake) = setup(admin: false); await nonAdmin.refresh(); await nonAdmin.openPairing(); await nonAdmin.setAll(false)
        #expect(await nonAdminFake.calls.allSatisfy { $0.method == "GET" })
        var quiet = AgentSurfacePolicy(device: .ipad, owner: true, admin: true, quiet: true)
        #expect(quiet.canConfirm); quiet.appOpen = false; #expect(!quiet.canConfirm)
    }
    @Test func allFixtureShapesDecodeLosslessly() throws {
        // Copied by stage script into the package's existing Fixtures resource.
        let root = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
            .appendingPathComponent("agent-control")
        let fixtures = try AgentControlFake.fixtures(at: root)
        #expect(fixtures.count == 362)
        #expect(Set(fixtures.map(\.schema)).count > 10)
        for fixture in fixtures {
            #expect(try JSONValue.parse(fixture.value.data) == fixture.value)
            if fixture.schema == "relay#pending", fixture.file.hasPrefix("valid/") {
                for row in fixture.value["pending"].array { _ = try AgentPairCard(row) }
            }
        }
        _ = try AgentControlFake.demo(fixtures: root)
    }
}
#endif
