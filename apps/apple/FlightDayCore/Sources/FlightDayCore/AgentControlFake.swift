#if DEBUG
import Foundation

/// Explicitly selected sample data only. No URLSession and no path to a live house.
public actor AgentControlFake: AgentControlTransport {
    public struct Call: Sendable { public let method: String; public let route: String; public let body: JSONValue? }
    public private(set) var calls: [Call] = []
    private var replies: [String: JSONValue]
    private var nextError: AgentControlFailure?
    public init(replies: [String: JSONValue]) { self.replies = replies }
    public func failNext(_ failure: AgentControlFailure) { nextError = failure }
    public func replace(_ route: String, with value: JSONValue) { replies[route] = value }
    public func request(_ method: String, _ route: String, body: JSONValue?) async throws -> JSONValue {
        // Retained in memory for tests only. Never print Call/body/fingerprint.
        calls.append(Call(method: method, route: route, body: body))
        if let error = nextError { nextError = nil; throw error }
        if method == "GET" { return replies[route] ?? .object([:]) }
        if method == "POST" && route == "pair/window" {
            return .object(["expiresAt": .string(ISO8601DateFormatter().string(from: Date().addingTimeInterval(600)))])
        }
        if route == "pair/approve" || route == "pair/deny" { replies["pair"] = .object(["pending": .array([])]) }
        if method == "PATCH" && route == "agents" {
            var r = replies["agents"]?.object ?? [:]; r["status"] = .string(body?["enabled"].bool == true ? "on" : "off"); replies["agents"] = .object(r)
        }
        if method == "PATCH" && route.hasPrefix("agents/") {
            var r = replies["agents"]?.object ?? [:]
            r["agents"] = .array((r["agents"]?.array ?? []).map { agent in
                guard agent["id"].string == String(route.dropFirst(7)) else { return agent }
                var fields = agent.object
                for (k, v) in body?.object ?? [:] { fields[k] = v }
                if body?["pause"].bool == true {
                    fields["pausedUntil"] = .string(ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600)))
                }
                if body?["resume"].bool == true { fields["pausedUntil"] = .null }
                return .object(fields)
            }); replies["agents"] = .object(r)
        }
        if route.hasPrefix("pending/") || route == "revoke-all" || (route == "agents" && body?["enabled"].bool == false) {
            replies["pending"] = .object(["pending": .array([])])
        }
        if route == "revoke-all" { replies["agents"] = .object(["agents": .array([]), "status": .string("needs_setup")]) }
        if route.hasPrefix("activity/") {
            var rows = replies["activity"]?["activity"].array ?? []
            rows = rows.map { row in var r = row.object; r["undo"] = .object(["available": .bool(false), "until": .null]); return .object(r) }
            replies["activity"] = .object(["activity": .array(rows)])
        }
        return .object(["stored": .bool(true), "result": .object(["message": .string("Sample action completed")])])
    }
    public nonisolated func invalidations() -> AsyncThrowingStream<Void, Error> { AsyncThrowingStream { $0.finish() } }

    /// Same 362 documents used by the backend. Raw trees preserve every shape, including
    /// deliberately invalid documents. This loader does not claim to validate backend policy.
    public static func fixtures(at root: URL) throws -> [(schema: String, file: String, value: JSONValue)] {
        let manifest = try JSONValue.parse(Data(contentsOf: root.appendingPathComponent("manifest.json")))
        return try manifest["cases"].array.map { entry in
            guard let file = entry["file"].string, let schema = entry["schema"].string else { throw AgentControlFailure("invalid") }
            return (schema, file, try JSONValue.parse(Data(contentsOf: root.appendingPathComponent(file))))
        }
    }
    public static func demo(fixtures root: URL) throws -> AgentControlFake {
        let fixtures = try fixtures(at: root)
        guard let pair = fixtures.first(where: { $0.schema == "relay#pending" && $0.file.hasPrefix("valid/") })?.value else { throw AgentControlFailure("invalid") }
        // Canonical fixture clock is 2030. Do not silently rewrite fixture timestamps.
        let pending: JSONValue = .object(["pending": .array([.object([
            "requestId": .string("sample-request"), "headline": .string("Dot wants to switch the thermostat to Cool"),
            "reasonQuoted": .string("Sample data"), "expiresAt": .string("2030-01-01T12:10:00Z")
        ])])])
        return AgentControlFake(replies: ["agents": .object(["status": .string("on"), "agents": .array([])]),
            "pending": pending, "activity": .object(["activity": .array([])]), "lines": .object(["lines": .array([])]), "pair": pair])
    }
}
#endif
