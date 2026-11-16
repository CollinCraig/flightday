import Foundation

/// Secret-bearing state: FE-A6 persists this alongside the existing credential in secure storage BEFORE authentication.
/// Never put this in UserDefaults, an App Group, logs, a heartbeat or a screen preference.
public struct PendingScreenCredential: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let rotateID: UUID
    public private(set) var activeToken: String
    public private(set) var pendingToken: String?
    public private(set) var pendingSince: Date?
    public init(activeToken: String, rotateID: UUID = UUID()) { self.activeToken = activeToken; self.rotateID = rotateID }
    public var description: String { "<screen credential transition>" }
    public var debugDescription: String { description }
    public mutating func receive(_ token: String, now: Date = .now) throws {
        guard !token.isEmpty, !token.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) }) else { throw FlightDayCommandError("invalid") }
        pendingToken = token; pendingSince = now
    }
    /// Expiry never discards either token: the server may have received authentication even if its response was lost.
    public func pendingMayHaveExpired(now: Date = .now) -> Bool {
        pendingSince.map { now.timeIntervalSince($0) >= 24 * 60 * 60 } ?? false
    }
    /// Only a receipt from the transport's auth_ok path can promote the candidate.
    public mutating func confirm(_ receipt: ScreenCredentialAuthentication) throws {
        guard receipt.rotateID == rotateID, receipt.token == pendingToken else { throw FlightDayCommandError("invalid") }
        activeToken = receipt.token; pendingToken = nil; pendingSince = nil
    }
}

public struct ScreenCredentialAuthentication: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    fileprivate let token: String
    fileprivate let rotateID: UUID
    init(token: String, rotateID: UUID) { self.token = token; self.rotateID = rotateID }
    public var description: String { "<screen authentication confirmed>" }
    public var debugDescription: String { description }
    static func authenticate(_ pending: PendingScreenCredential, handshake: @Sendable (String) async throws -> JSONValue) async throws -> ScreenCredentialAuthentication {
        guard let token = pending.pendingToken else { throw FlightDayCommandError("invalid") }
        let response = try await handshake(token)
        guard response["type"].string == "auth_ok" else { throw HAError.unauthorized }
        return ScreenCredentialAuthentication(token: token, rotateID: pending.rotateID)
    }
}

public extension HAClient {
    /// Probe the pending credential after FE-A6 has saved BOTH tokens. After this returns, promptly adopt/reconnect with
    /// the pending token. If confirmation/save was interrupted, retry the pending token before attempting old-token rotation.
    func authenticatePendingScreenCredential(_ pending: PendingScreenCredential) async throws -> ScreenCredentialAuthentication {
        guard let token = pending.pendingToken, connection.token == pending.activeToken, connection.pairedScreen,
              connection.baseURL.host != "demo.invalid", !DemoHouse.enabled else { throw FlightDayCommandError("invalid") }
        let candidate = HAConnection(baseURL: connection.baseURL, token: token, mode: .v3, pairedScreen: true)
        let wire = FlightDaySocket(candidate)
        do {
            let receipt = try await ScreenCredentialAuthentication.authenticate(pending) { _ in
                try await wire.authenticate(); return ["type": "auth_ok"]
            }
            await wire.close()
            return receipt
        } catch { await wire.close(); throw error }
    }
}
