import Foundation

/// A failed or interrupted rotation retains the old credential and its UUID; no setup step is added.
@MainActor public final class TelevisionCredentialRotation {
    public enum Outcome: Sendable, Equatable { case notDue, rotated, failed, ignored }
    private struct Receipt: Codable { var scope: String; var installedBuild: String; var at: Date }
    private static let installKey = "flightday.tv.rotation.install"
    private static let receiptKey = "flightday.tv.rotation.success.v1"
    private let defaults: UserDefaults
    private let vault: any TelevisionRotationVault
    private let request: @Sendable (HAConnection, UUID) async throws -> String
    private let authenticate: @Sendable (HAConnection, String) async throws -> Void
    private let clock: @MainActor () -> Date
    private var busy = false
    private var failedThisLaunch: Set<String> = []

    public init(defaults: UserDefaults = .standard, vault: (any TelevisionRotationVault)? = nil,
                request: (@Sendable (HAConnection, UUID) async throws -> String)? = nil,
                authenticate: (@Sendable (HAConnection, String) async throws -> Void)? = nil,
                clock: @escaping @MainActor () -> Date = { .now }) {
        self.defaults = defaults; self.vault = vault ?? KeychainTelevisionRotationVault(); self.clock = clock
        self.request = request ?? { connection, id in try await HAClient(connection).rotateScreenCredential(rotateID: id) }
        self.authenticate = authenticate ?? Self.reconnect
    }
    /// A fresh socket must authenticate the candidate. Cached client metadata is not evidence of auth_ok.
    nonisolated private static func reconnect(_ connection: HAConnection, screenID: String) async throws {
        let client = FlightDayV3Client(connection)
        do {
            let info = try await client.info()
            guard info.principal == .screen, info.screenID == screenID else { throw FlightDayCommandError("unauthorized") }
            await client.close()
        } catch { await client.close(); throw error }
    }
    public static func installedBuild(version: String, build: String, defaults: UserDefaults = .standard) -> String {
        let install: String
        if let value = defaults.string(forKey: installKey), UUID(uuidString: value) != nil { install = value }
        else { install = UUID().uuidString; defaults.set(install, forKey: installKey) }
        return install + "/" + version + "/" + build
    }
    @discardableResult public func attempt(config: ConnectionConfig, screenID: String, installedBuild: String,
                                          current: () -> ConnectionConfig, suspend: () -> Void,
                                          activate: (ConnectionConfig) -> Void, recovery: (ScreenRecovery) -> Void = { _ in }) async -> Outcome {
        guard let original = config.ha, original.mode != .legacyV2, !screenID.isEmpty else { return .ignored }
        let scope = original.baseURL.absoluteString + "|" + screenID, failureKey = installedBuild + "|" + scope
        guard !busy, !failedThisLaunch.contains(failureKey) else { return .ignored }
        busy = true
        defer { busy = false }
        var safeOld: ConnectionConfig?
        do {
            var record: TelevisionRotationRecord
            if let pending = try vault.load() {
                guard pending.screenID == screenID,
                      original == pending.old.ha || original == pending.pending?.ha else { return .ignored }
                record = pending
            } else {
                let receipt = defaults.data(forKey: Self.receiptKey).flatMap { try? JSONDecoder().decode(Receipt.self, from: $0) }
                let previous = receipt?.scope == scope ? receipt : nil
                guard ScreenCredentialRotation.isDue(installedBuild: installedBuild, lastSuccessfulBuild: previous?.installedBuild,
                    lastSuccessfulRotation: previous?.at, now: clock()) else { return .notDue }
                record = TelevisionRotationRecord(screenID: screenID, old: config)
                guard vault.save(record) else { throw FlightDayCommandError("credential_not_saved") }
            }
            suspend()
            for pass in 0..<2 {
                guard current().ha == record.old.ha || record.authenticated && current().ha == record.pending?.ha else { return .ignored }
                if record.pending == nil {
                    // Nothing from this rotation has authenticated yet: a lost rotate response cannot revoke the old token.
                    safeOld = record.old
                    let token = try await request(record.old.ha!, record.rotateID)
                    guard !token.isEmpty, !token.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) else { throw FlightDayCommandError("invalid") }
                    guard current().ha == record.old.ha else { return .ignored }
                    var candidate = current(); candidate.haToken = token; candidate.haMode = .v3
                    candidate.pairedScreen = true; candidate.oauthRefreshToken = nil
                    record.pending = candidate; record.receivedAt = clock()
                    guard vault.save(record) else { throw FlightDayCommandError("credential_not_saved") }
                }
                guard let pending = record.pending, let candidate = pending.ha else { throw FlightDayCommandError("invalid") }
                safeOld = nil
                do {
                    // Probe even after 24 h: an earlier auth_ok may have reached HA while its response was lost here.
                    try await authenticate(candidate, screenID)
                } catch {
                    let candidateError = error
                    if record.authenticated {
                        if ScreenRecovery.isAuthenticationFailure(error) { recovery(.removed) }
                        throw error
                    }
                    do {
                        try await authenticate(record.old.ha!, screenID)
                        safeOld = record.old
                    } catch {
                        if ScreenRecovery.isAuthenticationFailure(candidateError), let reason = ScreenRecovery.detect(error, pairedScreen: true) { recovery(reason) }
                        throw candidateError
                    }
                    // A rejected pending token (including expiry) is re-minted only after proving the old one still works.
                    if ScreenRecovery.isAuthenticationFailure(candidateError), pass == 0 {
                        record.pending = nil; record.receivedAt = nil
                        guard vault.save(record) else { throw FlightDayCommandError("credential_not_saved") }
                        continue
                    }
                    throw candidateError
                }
                guard current().ha == record.old.ha || current().ha == candidate else { return .ignored }
                var replacement = current(); replacement.haToken = pending.haToken; replacement.haMode = .v3
                replacement.pairedScreen = true; replacement.oauthRefreshToken = nil
                record.pending = replacement; record.authenticated = true
                // Both credentials stay in Keychain through auth_ok and through a failed canonical promotion.
                guard vault.save(record), vault.promote(record) else { throw FlightDayCommandError("credential_not_saved") }
                activate(replacement)
                guard vault.clearConfirmed(record.rotateID) else { throw FlightDayCommandError("credential_not_saved") }
                defaults.set(try JSONEncoder().encode(Receipt(scope: scope, installedBuild: installedBuild, at: clock())), forKey: Self.receiptKey)
                return .rotated
            }
            throw FlightDayCommandError("rotation_failed")
        } catch {
            failedThisLaunch.insert(failureKey)
            if let safeOld, current().ha == safeOld.ha {
                if let reason = ScreenRecovery.detect(error, pairedScreen: true) { recovery(reason) }
                else { activate(current()) }
            }
            return .failed
        }
    }
}
