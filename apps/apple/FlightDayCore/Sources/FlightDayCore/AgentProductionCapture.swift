import Foundation

/// Only the transport and authenticated identity are replaced; all navigation is production UI.
public enum AgentProductionCapture {
    public static var enabled: Bool {
        #if DEBUG && FLIGHTDAY_HOUSE
        ProcessInfo.processInfo.arguments.contains("-FDAgentProductionCapture") &&
            ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] == "1"
        #else
        false
        #endif
    }
    #if DEBUG && FLIGHTDAY_HOUSE
    public static var featureEnabled: Bool {
        !ProcessInfo.processInfo.arguments.contains("-FDAgentFeatureDisabled")
    }
    public static func hub() -> AgentControlFake {
        let pair: JSONValue = .object(["id": .string("caa1eebe-d8d8-4ba8-a12a-ef001191c123"),
            "clientId": .string("chatgpt-dot"), "fingerprint": .string("maple·orbit·lantern·seven"),
            "scopes": .array(AgentPairCard.scopesAllowed.sorted().map(JSONValue.string)),
            "createdAt": .string("2030-01-01T12:00:00Z"), "expiresAt": .string("2030-01-01T12:10:00Z")])
        let confirm: JSONValue = .object(["requestId": .string("sample-request"),
            "headline": .string("Dot wants to switch the thermostat to Cool"),
            "reasonQuoted": .string("Sample data"), "expiresAt": .string("2030-01-01T12:10:00Z")])
        let dot: JSONValue = .object(["id": .string("dot"), "name": .string("Dot"),
            "enabled": .bool(true), "askFirst": .bool(true), "kind": .string("relay"),
            "pausedUntil": .null, "askFirstUntil": .null, "grantExpiresAt": .string("2030-01-31T12:00:00Z")])
        return AgentControlFake(replies: ["agents": .object(["featureEnabled": .bool(featureEnabled),
            "status": .string("on"), "agents": .array([dot])]),
            "pending": .object(["pending": .array(ProcessInfo.processInfo.arguments.contains("-FDAgentConfirmPending") ? [confirm] : [])]),
            "pair": .object(["pending": .array([pair])]),
            "activity": .object(["activity": .array([])]), "lines": .object(["lines": .array([])])])
    }
    #endif
}
