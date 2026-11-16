import Foundation
import Observation

// Agent control uses the LAN prefs bearer; feature availability is always hub-owned.
public struct AgentControlFailure: Error, Sendable, Equatable {
    public let code: String
    public let status: Int
    public let retryAfter: TimeInterval?
    public init(_ code: String, status: Int = 0, retryAfter: TimeInterval? = nil) {
        self.code = code; self.status = status; self.retryAfter = retryAfter
    }
    public var hidesFeature: Bool { ["not_configured", "product_disabled", "feature_disabled"].contains(code) }
    public var copy: String {
        switch code {
        case "request_replaced": "That request was replaced. Nothing was paired. Compare the new words before approving."
        case "fingerprint_mismatch": "Those words didn't match. Nothing was paired. Start again on Dot's side."
        case "not_found": "That request is no longer available. Nothing changed."
        case "state_changed": "The house changed since the agent asked · nothing changed."
        case "confirm_expired": "Expired · nothing changed."
        case "expired": "That sign-in expired. Nothing was paired. Start again on Dot's side, then tap Pair an agent."
        case "ambiguous": "More than one sign-in is waiting. Pick the one whose words match Dot's page."
        case "rate_limited": "Too many attempts. Wait before trying again."
        case "unauthorized": "Reconnect to the house to manage agents."
        case "reconsent_required": "Dot's access ended · pair again."
        default: "Agent control is unavailable. Try again later."
        }
    }
}

public struct AgentFingerprint: Sendable, Equatable {
    // Keep the received string. Never reconstruct it from the accessibility words.
    public let verbatim: String
    public var voiceOverLabel: String { verbatim.components(separatedBy: "·").joined(separator: ", ") }
    public init(_ value: String) throws {
        guard value.range(of: "^[a-z]+(?:-[a-z]+)*·[a-z]+(?:-[a-z]+)*·[a-z]+(?:-[a-z]+)*·[a-z]+(?:-[a-z]+)*$", options: .regularExpression) != nil else {
            throw AgentControlFailure("invalid")
        }
        verbatim = value
    }
}

public struct AgentPairCard: Sendable, Equatable, Identifiable {
    public let id: String
    public let clientID: String
    public let clientDisplayName: String?
    public let fingerprint: AgentFingerprint
    public let scopes: [String]
    public let expiresAt: Date
    public static let scopesAllowed = Set(["flightday:actions:request", "flightday:results:read", "flightday:state:read"])
    public var canApprove: Bool { !scopes.isEmpty && Set(scopes).isSubset(of: Self.scopesAllowed) }
    public init(_ raw: JSONValue) throws {
        guard case .string(let id) = raw["id"], case .string(let client) = raw["clientId"],
              case .string(let words) = raw["fingerprint"], case .array(let scopes) = raw["scopes"],
              scopes.allSatisfy({ if case .string = $0 { return true }; return false }),
              let expires = AgentControlDate.read(raw["expiresAt"]) else { throw AgentControlFailure("invalid") }
        self.id = id; clientID = client; fingerprint = try AgentFingerprint(words)
        // The identifier remains protocol-only. Older hub cards omit the optional label;
        // the view then keeps §7.8's generic “Approve this agent?” heading alone.
        if case .string(let rawName) = raw["displayName"] {
            let displayName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            clientDisplayName = !displayName.isEmpty && displayName.range(of: client, options: .caseInsensitive) == nil
                ? displayName : nil
        } else { clientDisplayName = nil }
        self.scopes = scopes.compactMap(\.string); expiresAt = expires
    }
}

public enum AgentControlDate {
    public static func read(_ raw: JSONValue) -> Date? {
        guard case .string(let s) = raw else { return nil }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }
    public static func display(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "EEE MMM d 'at' h:mm a"; return f.string(from: date)
    }
}

public enum AgentAppleDevice: String, Sendable, CaseIterable { case iphone, ipad, mac, watch, tv }
public struct AgentSurfacePolicy: Sendable {
    public var device: AgentAppleDevice
    public var owner: Bool
    public var admin: Bool
    public var night: Bool
    public var bedroom: Bool
    public var quiet: Bool
    public var appOpen: Bool
    public init(device: AgentAppleDevice, owner: Bool, admin: Bool, night: Bool = false,
                bedroom: Bool = false, quiet: Bool = false, appOpen: Bool = true) {
        self.device = device; self.owner = owner; self.admin = admin; self.night = night
        self.bedroom = bedroom; self.quiet = quiet; self.appOpen = appOpen
    }
    public var visible: Bool { !night && !bedroom && device != .tv }
    public var canConfirm: Bool { visible && owner && appOpen && [.iphone, .ipad, .mac].contains(device) }
    public var canManage: Bool { canConfirm && admin }
}

public protocol AgentControlTransport: Sendable {
    func request(_ method: String, _ route: String, body: JSONValue?) async throws -> JSONValue
    func invalidations() -> AsyncThrowingStream<Void, Error>
}

// Adapter exposed only through the existing WallhubClient configuration.
// Uses the same base URL and prefs bearer as WallhubClient, never HA/relay credentials.
public extension WallhubClient {
    func agentControlTransport() -> any AgentControlTransport {
        #if FLIGHTDAY_HOUSE
        WallhubAgentTransport(hub: self)
        #else
        UnavailableAgentTransport()
        #endif
    }
}
#if FLIGHTDAY_HOUSE
struct WallhubAgentTransport: AgentControlTransport {
    let hub: WallhubClient
    func request(_ method: String, _ route: String, body: JSONValue?) async throws -> JSONValue {
        guard !hub.token.isEmpty else { throw AgentControlFailure("unauthorized", status: 401) }
        var r = URLRequest(url: hub.base.appendingPathComponent("v1/agent/" + route))
        r.httpMethod = method; r.httpBody = body?.data
        r.setValue("Bearer \(hub.token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: r)
        guard let http = response as? HTTPURLResponse else { throw AgentControlFailure("transport") }
        let value = try JSONValue.parse(data)
        guard (200..<300).contains(http.statusCode) else {
            throw AgentControlFailure(value["error"]["code"].string ?? "transport", status: http.statusCode,
                                      retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
        }
        return value
    }
    func invalidations() -> AsyncThrowingStream<Void, Error> {
        AsyncThrowingStream { continuation in
            var c = URLComponents(url: hub.base.appendingPathComponent("v1/stream"), resolvingAgainstBaseURL: false)!
            c.scheme = hub.base.scheme == "https" ? "wss" : "ws"
            var r = URLRequest(url: c.url!)
            r.setValue("Bearer \(hub.token)", forHTTPHeaderField: "Authorization")
            let ws = URLSession.shared.webSocketTask(with: r); ws.resume()
            let task = Task {
                do {
                    while !Task.isCancelled {
                        let data: Data
                        switch try await ws.receive() {
                        case .string(let s): data = Data(s.utf8)
                        case .data(let d): data = d
                        @unknown default: continue
                        }
                        let v = try JSONValue.parse(data)
                        if ["agent", "snapshot", "resync"].contains(v["topic"].string ?? "") { continuation.yield(()) }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel(); ws.cancel(with: .goingAway, reason: nil) }
        }
    }
}

#else
private struct UnavailableAgentTransport: AgentControlTransport {
    func request(_ method: String, _ route: String, body: JSONValue?) async throws -> JSONValue {
        throw AgentControlFailure("not_configured", status: 503)
    }
    func invalidations() -> AsyncThrowingStream<Void, Error> { AsyncThrowingStream { $0.finish() } }
}
#endif

@MainActor @Observable public final class AgentControlModel {
    public private(set) var featureVisible = false
    public private(set) var registry: JSONValue = .null
    public private(set) var pending: [JSONValue] = []
    public private(set) var activity: [JSONValue] = []
    public private(set) var lines: [JSONValue] = []
    public private(set) var pairing: [AgentPairCard] = []
    public private(set) var pairingDefaultName = ""
    public private(set) var windowEnd: Date?
    public private(set) var message: String?
    public private(set) var busy = false
    public var policy: AgentSurfacePolicy
    private let transport: any AgentControlTransport
    private var retryAt: Date?
    public init(transport: any AgentControlTransport, policy: AgentSurfacePolicy) {
        self.transport = transport; self.policy = policy
    }
    public var visible: Bool { featureVisible && policy.visible }
    public var showsSettingsEntry: Bool { visible && policy.canManage }
    public var statusLabel: String {
        switch registry["status"].string {
        case "on": "On"
        case "off": "Off"
        case "needs_setup": "Pair an agent"
        default: "Unavailable"
        }
    }
    public var pendingCount: Int { visible ? pending.filter { (AgentControlDate.read($0["expiresAt"]) ?? .distantPast) > Date() }.count : 0 }
    public var agents: [JSONValue] { registry["agents"].array }
    // The host supplies the real last Goodnight boundary; never assume midnight.
    public func briefingSummaries(since: Date) -> [String] {
        guard visible, policy.canConfirm else { return [] }
        let rows = activity.filter { (AgentControlDate.read($0["at"]) ?? .distantPast) > since }
        return Dictionary(grouping: rows, by: { $0["agent"].string ?? "Agent" }).sorted { $0.key < $1.key }.compactMap { id, actions in
            let done = actions.filter { $0["decision"].string == "done" && $0["action"].string != "house.ping" }.count
            let refused = actions.filter { ["rejected", "denied"].contains($0["decision"].string ?? "") }.count
            guard done + refused > 0 else { return nil }
            let name = agents.first { $0["id"].string == id }?["name"].string ?? id
            return "\(name) made \(done) changes overnight · \(refused) refused"
        }
    }
    public func hide() {
        featureVisible = false; registry = .null; pending = []; activity = []; lines = []; pairing = []; windowEnd = nil; message = nil
    }
    private func failure(_ error: Error) {
        let e = error as? AgentControlFailure ?? AgentControlFailure("transport")
        if e.hidesFeature { hide(); return }
        if let seconds = e.retryAfter { retryAt = Date().addingTimeInterval(seconds) }
        message = e.code == "rate_limited" && retryAt != nil
            ? "Too many sign-in attempts. Try again after \(AgentControlDate.display(retryAt!))." : e.copy
        if ["request_replaced", "fingerprint_mismatch", "expired", "not_found"].contains(e.code) { pairing = [] }
    }
    public func refresh() async {
        guard policy.visible, policy.appOpen else { hide(); return }
        do {
            let r = try await transport.request("GET", "agents", body: nil)
            if r["enabled"].bool == false || r["featureEnabled"].bool == false { hide(); return }
            guard case .array = r["agents"], ["on", "off", "needs_setup", "error"].contains(r["status"].string ?? "") else { throw AgentControlFailure("invalid") }
            let p = try await transport.request("GET", "pending", body: nil)
            guard !Task.isCancelled, policy.visible, policy.appOpen else { hide(); return }
            // A successful typed registry is the implemented hub's positive module signal.
            // `off` is the agent kill switch; absent module is 503/not_configured.
            registry = r; pending = p["pending"].array; featureVisible = true
            if policy.device != .watch {
                activity = try await transport.request("GET", "activity", body: nil)["activity"].array
                lines = try await transport.request("GET", "lines", body: nil)["lines"].array
            }
            if let end = windowEnd, end > Date(), policy.canManage { try await loadPairing() }
            else { windowEnd = nil; pairing = [] }
        } catch { hide(); failure(error) }
    }
    // Host attaches this with .task only while foreground. No push, wake, audio or haptics.
    public func observe() async {
        await refresh()
        guard visible, policy.appOpen else { return }
        do {
            for try await _ in transport.invalidations() {
                if Task.isCancelled || !policy.appOpen || !policy.visible { return }; await refresh()
                if !featureVisible { return }
            }
        } catch { hide(); failure(error) }
    }
    // Poll only inside an explicitly opened window. Host cancels .task on disappearance.
    public func pollWindow() async {
        while !Task.isCancelled, policy.appOpen, policy.canManage, let end = windowEnd, end > Date() {
            do {
                try await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                if let retryAt, retryAt > Date() { continue }
                try await loadPairing()
            } catch is CancellationError { return }
            catch { failure(error); if !featureVisible { return } }
        }
        if windowEnd != nil { windowEnd = nil; pairing = []; message = "No sign-in arrived. Nothing was paired." }
    }
    private func loadPairing() async throws {
        guard let end = windowEnd, end > Date(), policy.canManage else { pairing = []; return }
        let v = try await transport.request("GET", "pair", body: nil)
        pairing = try v["pending"].array.map(AgentPairCard.init).filter { $0.expiresAt > Date() }
    }
    private func mutate(_ method: String, _ route: String, _ body: JSONValue, manage: Bool = false) async -> JSONValue? {
        guard visible, !busy, (manage ? policy.canManage : policy.canConfirm), retryAt.map({ $0 <= Date() }) ?? true else { return nil }
        busy = true; defer { busy = false }
        do { return try await transport.request(method, route, body: body) }
        catch { failure(error); return nil }
    }
    private var by: JSONValue { .string(policy.device.rawValue) }
    public func openPairing(agent: String? = nil) async {
        var body: [String: JSONValue] = ["by": by]; if let agent { body["agent"] = .string(agent) }
        if let v = await mutate("POST", "pair/window", .object(body), manage: true) {
            pairingDefaultName = agent.flatMap { id in agents.first { $0["id"].string == id }?["name"].string } ?? ""
            windowEnd = AgentControlDate.read(v["expiresAt"]); pairing = []
            message = "Pairing is open for 10 minutes. On Dot's side, connect Flight Day and sign in. Its page will show four words."
        }
    }
    public func closePairing() async {
        if await mutate("DELETE", "pair/window", .object(["by": by]), manage: true) != nil {
            windowEnd = nil; pairing = []; message = "No sign-in arrived. Nothing was paired."
        }
    }
    public static func validName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 24 && name.allSatisfy { $0.isLetter || $0.isNumber || " _-".contains($0) }
    }
    public func pair(_ card: AgentPairCard, approve: Bool, name: String) async {
        guard pairing.contains(card), card.expiresAt > Date(), windowEnd.map({ $0 > Date() }) == true,
              !approve || (card.canApprove && Self.validName(name)) else { return }
        // Explicit alias binds the EXACT displayed fingerprint. The path alias fills it from
        // the hub's latest snapshot and cannot prove that it matches the displayed card.
        var body: [String: JSONValue] = ["pendingId": .string(card.id), "by": by]
        if approve { body["clientId"] = .string(card.clientID); body["fingerprint"] = .string(card.fingerprint.verbatim); body["name"] = .string(name) }
        if await mutate("POST", approve ? "pair/approve" : "pair/deny", .object(body), manage: true) != nil {
            pairing = []; windowEnd = nil
            message = approve ? "Approved. Waiting for the agent's first request. New agents ask first for 48 hours." : "Denied · nothing was paired."
            await refresh()
        }
    }
    public func decide(_ card: JSONValue, allow: Bool) async {
        guard pending.contains(card), let id = card["requestId"].string,
              (AgentControlDate.read(card["expiresAt"]) ?? .distantPast) > Date() else { return }
        if let v = await mutate("POST", "pending/\(id)", .object(["decision": .string(allow ? "allow" : "deny"), "by": by])) {
            message = allow ? (v["result"]["message"].string ?? "Done") : "Not allowed · nothing changed"
        }
        await refresh()
    }
    public func undo(_ row: JSONValue) async {
        guard activity.contains(row), row["undo"]["available"].bool == true,
              (AgentControlDate.read(row["undo"]["until"]) ?? .distantPast) > Date(), let id = row["requestId"].string else { return }
        if let v = await mutate("POST", "activity/\(id)/undo", .object(["by": by])) { message = v["result"]["message"].string ?? "Undo requested" }
        await refresh()
    }
    public func setAll(_ enabled: Bool) async {
        _ = await mutate("PATCH", "agents", .object(["enabled": .bool(enabled)]), manage: true); await refresh()
    }
    public func updateAgent(_ id: String, field: String, value: Bool) async {
        guard ["enabled", "askFirst", "pause", "resume", "dismissWarning"].contains(field) else { return }
        _ = await mutate("PATCH", "agents/\(id)", .object([field: .bool(value)]), manage: true); await refresh()
    }
    public func revokeAll() async {
        _ = await mutate("POST", "revoke-all", .object(["by": by]), manage: true); await refresh()
    }
}
