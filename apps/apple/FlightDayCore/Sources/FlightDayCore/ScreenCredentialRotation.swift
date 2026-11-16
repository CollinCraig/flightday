import Foundation

/// FE-A6 owns launch scheduling and durable replacement. The transport never saves or deletes a credential.
public extension HAClient {
    func rotateScreenCredential(rotateID: UUID) async throws -> String {
        let result = try await haCommand(connection, ["type": "flightday/screen/rotate", "rotate_id": .string(rotateID.uuidString.lowercased())])
        guard let token = result["access_token"].string, !token.isEmpty else { throw FlightDayCommandError("invalid") }
        return token
    }
}

public enum ScreenCredentialRotation {
    /// Supply a per-install UUID plus the app version/build as the identity; reinstalling must change it.
    /// Record a new identity/date only after the pending token authenticates and durable credential replacement succeeds.
    /// Failure leaves both inputs unchanged, so the next launch retries.
    public static func isDue(installedBuild: String, lastSuccessfulBuild: String?, lastSuccessfulRotation: Date?, now: Date = .now) -> Bool {
        guard let lastSuccessfulBuild, let lastSuccessfulRotation else { return true }
        return installedBuild != lastSuccessfulBuild || lastSuccessfulRotation > now || now.timeIntervalSince(lastSuccessfulRotation) >= 90 * 24 * 60 * 60
    }
}
