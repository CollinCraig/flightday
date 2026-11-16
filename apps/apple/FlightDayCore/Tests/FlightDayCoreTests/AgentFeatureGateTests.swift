#if DEBUG
import Foundation
import Testing
@testable import FlightDayCore

@Suite @MainActor struct AgentFeatureGateTests {
    private func model(_ reply: JSONValue, admin: Bool = true, night: Bool = false, bedroom: Bool = false) -> (AgentControlModel, AgentControlFake) {
        let hub = AgentControlFake(replies: ["agents": reply, "pending": .object(["pending": .array([])]),
            "activity": .object(["activity": .array([])]), "lines": .object(["lines": .array([])])])
        return (AgentControlModel(transport: hub, policy: .init(device: .iphone, owner: true, admin: admin, night: night, bedroom: bedroom)), hub)
    }
    @Test func pairingClientLabelNeverFallsBackToIdentifier() throws {
        let raw: JSONValue = .object(["id": .string("sample-pending"), "clientId": .string("sample_client"),
            "fingerprint": .string("maple·orbit·lantern·seven"), "scopes": .array([.string("flightday:state:read")]),
            "expiresAt": .string("2030-01-01T12:10:00Z")])
        #expect(try AgentPairCard(raw).clientDisplayName == nil)
        var fields = raw.object
        fields["displayName"] = .string("Study assistant")
        #expect(try AgentPairCard(.object(fields)).clientDisplayName == "Study assistant")
        for label in ["", "  ", "sample_client", "Client sample_client"] {
            fields["displayName"] = .string(label)
            #expect(try AgentPairCard(.object(fields)).clientDisplayName == nil)
        }
        // UI presentation never changes the identifier needed by approval.
        #expect(try AgentPairCard(.object(fields)).clientID == "sample_client")
    }
    @Test func agentsEntryAbsentWhenHubReportsDisabled() async {
        let (client, hub) = model(.object(["featureEnabled": .bool(false), "status": .string("on"), "agents": .array([])]))
        await client.refresh()
        #expect(!client.showsSettingsEntry)
        #expect(!client.featureVisible && client.pending.isEmpty && client.pairing.isEmpty)
        #expect(await hub.calls.contains { $0.method == "GET" && $0.route == "agents" })
    }
    @Test func unconfiguredModuleClearsPreviouslyVisibleEntry() async {
        let (client, hub) = model(.object(["status": .string("on"), "agents": .array([])]))
        await client.refresh(); #expect(client.showsSettingsEntry)
        await hub.failNext(.init("not_configured", status: 503)); await client.refresh()
        #expect(!client.showsSettingsEntry && !client.featureVisible)
    }
    @Test func killSwitchOffStillAllowsAdminToManageConfiguredFeature() async {
        let (client, _) = model(.object(["status": .string("off"), "agents": .array([])]))
        await client.refresh(); #expect(client.showsSettingsEntry)
    }
    @Test func unknownCapabilityAdminNightAndBedroomFailClosed() async {
        let (unknown, _) = model(.object(["status": .string("unknown_future"), "agents": .array([])]))
        await unknown.refresh(); #expect(!unknown.showsSettingsEntry)
        for (admin, night, bedroom) in [(false, false, false), (true, true, false), (true, false, true)] {
            let (client, _) = model(.object(["status": .string("on"), "agents": .array([])]), admin: admin, night: night, bedroom: bedroom)
            await client.refresh(); #expect(!client.showsSettingsEntry)
        }
    }
}
#endif
