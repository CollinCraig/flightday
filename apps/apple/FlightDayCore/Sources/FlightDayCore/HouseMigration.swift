import Foundation

/// Sensitive journal: stored only in device Keychain. An uncertain one-shot reply rebinds the same legacy identity after backoff.
public struct HouseMigrationJournal: Codable, Sendable {
    public var version = 1
    public var phase = "intent"
    public var legacyID: String
    public var expectedScreenID: String?
    public var old: ConnectionConfig
    public var pairing: FlightDayPairing.Snapshot?
    public var candidate: ConnectionConfig?
    public var screen: JSONValue?
    public var prefs: JSONValue?
    public var finalSeen = false
    public var terminalSeen: Bool?
    public var finalLogged = false
    public var recoveryAttempts = 0
    public var adminRefreshTokenID: String?
    public var retryAt: Date?
    public var noPrefs = false
    public var switchStateSeen: String? = "live"
}
@MainActor public final class HouseClientMigration {
    public static var enabled: Bool {
        #if FLIGHTDAY_HOUSE
        true
        #else
        false
        #endif
    }
    public static let deleteLegacyCredentialOn = "final"
    public enum Outcome: Sendable, Equatable { case deferred, pending, complete, failed }
    public typealias Command = @Sendable (HAConnection, JSONValue) async throws -> JSONValue
    private let defaults: UserDefaults
    private let load: @MainActor () throws -> HouseMigrationJournal?
    private let save: @MainActor (HouseMigrationJournal) throws -> Void
    private let command: Command
    private let pairingFetch: FlightDayPairing.ResponseFetch?
    private let hubPrefs: @Sendable (ConnectionConfig) async throws -> JSONValue
    private let seen: @Sendable (ConnectionConfig, JSONValue, String) async -> Void
    private let log: @MainActor (String) -> Void
    private let eraseLegacy: @MainActor (HAConnection) throws -> Void
    private let commit: @MainActor (ConnectionConfig) -> Bool
    private var busy = false
    public private(set) var lastFailure: String?
    public static var hasJournal: Bool { enabled && Keychain.hasDeviceItem(key) }
    public static var pendingLegacyID: String? { (try? read())?.legacyID }
    public static var isPending: Bool { guard hasJournal else { return false }; guard let value = try? read() else { return true }; return !["complete", "final"].contains(value.phase) }
    private static let key = "flightday.house.switch.pending.v1"
    public init(defaults: UserDefaults = .standard,
                load: (@MainActor () throws -> HouseMigrationJournal?)? = nil,
                save: (@MainActor (HouseMigrationJournal) throws -> Void)? = nil,
                command: Command? = nil, pairingFetch: FlightDayPairing.ResponseFetch? = nil,
                hubPrefs: (@Sendable (ConnectionConfig) async throws -> JSONValue)? = nil,
                seen: (@Sendable (ConnectionConfig, JSONValue, String) async -> Void)? = nil,
                log: @escaping @MainActor (String) -> Void = { NSLog("%@", $0) },
                eraseLegacy: (@MainActor (HAConnection) throws -> Void)? = nil,
                commit: (@MainActor (ConnectionConfig) -> Bool)? = nil) {
        self.log = log
        self.defaults = defaults; self.load = load ?? Self.read; self.save = save ?? Self.write
        self.command = command ?? { connection, payload in
            let wire = FlightDaySocket(connection)
            do { let result = try await wire.command(payload); await wire.close(); return result }
            catch { await wire.close(); throw error }
        }
        self.pairingFetch = pairingFetch
        self.hubPrefs = hubPrefs ?? { config in
            guard let hub = WallhubClient(config.wallhubURL, token: config.wallhubToken), !hub.token.isEmpty else { throw FlightDayCommandError("hub_unavailable") }
            var request = URLRequest(url: hub.base.appendingPathComponent("v1/prefs")); request.timeoutInterval = 10
            request.setValue("Bearer " + hub.token, forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw FlightDayCommandError("hub_unavailable") }
            return try JSONValue.parse(data)
        }
        self.seen = seen ?? { config, body, legacyID in
            guard let hub = WallhubClient(config.wallhubURL, token: config.wallhubToken), !hub.token.isEmpty else { return }
            var request = URLRequest(url: hub.base.appendingPathComponent("v1/screens").appendingPathComponent(legacyID).appendingPathComponent("seen"))
            request.httpMethod = "POST"; request.timeoutInterval = 7
            request.setValue("Bearer " + hub.token, forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type"); request.httpBody = body.data
            await HubSeenTransport.shared.send(request, body: body)
        }
        self.eraseLegacy = eraseLegacy ?? { old in
            // A pre-pair settings save may have adopted Legacy into the device-local fallback.
            if Keychain.hasDeviceItem(ConnectionConfig.deviceKeychainKey) {
                guard let text = Keychain.deviceString(ConnectionConfig.deviceKeychainKey), let bytes = text.data(using: .utf8),
                      let local = try? JSONDecoder().decode(ConnectionConfig.self, from: bytes) else { throw FlightDayCommandError("credential_storage_unavailable") }
                if local.ha?.baseURL == old.baseURL, local.ha?.token == old.token, local.haMode == .legacyV2 {
                    Keychain.removeDeviceItem(ConnectionConfig.deviceKeychainKey)
                    guard !Keychain.hasDeviceItem(ConnectionConfig.deviceKeychainKey) else { throw FlightDayCommandError("credential_storage_unavailable") }
                }
            }
            guard let data = Keychain.get("connection.v1") else {
                guard !Keychain.hasLegacyConnection else { throw FlightDayCommandError("credential_storage_unavailable") }; return
            }
            guard let saved = try? JSONDecoder().decode(ConnectionConfig.self, from: data) else { throw FlightDayCommandError("credential_storage_unavailable") }
            if saved.ha?.baseURL == old.baseURL, saved.ha?.token == old.token {
                guard Keychain.eraseLegacyConnection() else { throw FlightDayCommandError("credential_storage_unavailable") }
            }
        }
        self.commit = commit ?? { config in
            #if os(tvOS)
            if config.pairedScreen { return TelevisionConnectionStore.saveRotated(config) }
            return TelevisionConnectionStore.hasConnection ? TelevisionConnectionStore.replace(config) : config.save()
            #else
            return config.save()
            #endif
        }
    }
    private static func read() throws -> HouseMigrationJournal? {
        guard Keychain.hasDeviceItem(key) else { return nil }
        guard let text = Keychain.deviceString(key), let data = text.data(using: .utf8),
              let value = try? JSONDecoder().decode(HouseMigrationJournal.self, from: data), value.version == 1, value.old.ha != nil || value.finalSeen && value.candidate?.ha != nil else { throw FlightDayCommandError("credential_storage_unavailable") }
        return value
    }
    private static func write(_ value: HouseMigrationJournal) throws {
        guard !DemoHouse.enabled, !PlatformSetupPolicy.recorded,
              ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1",
              let text = String(data: try JSONEncoder().encode(value), encoding: .utf8) else { throw FlightDayCommandError("credential_not_saved") }
        let ok = Keychain.hasDeviceItem(key) ? Keychain.updateDeviceString(text, for: key) : Keychain.createDeviceString(text, for: key)
        guard ok else { throw FlightDayCommandError("credential_not_saved") }
    }
    /// The G1 wrapper ends when a paired connection replaces it. Keep its extra hub heartbeat alive from the journal.
    public func reportActiveBackend(contract: Int, credential: String) {
        guard Self.enabled, let journal = try? load(), [2, 3].contains(contract) else { return }
        let payload = HouseSwitchClient.seenPayload(contract: contract, state: journal.switchStateSeen, version: HouseSwitchClient.heartbeatVersion, credential: credential)
        Task { await seen(journal.old, payload, journal.legacyID) }
    }
    static func legacyOrigin(config: ConnectionConfig, legacy: Data?) -> ConnectionConfig? {
        guard let legacy, let value = try? JSONDecoder().decode(ConnectionConfig.self, from: legacy), value.haMode == .legacyV2,
              let old = value.ha, old.baseURL == config.ha?.baseURL else { return nil }
        return value
    }
    static func supports(minimum: JSONValue) -> Bool { ClientCompatibility.supports(minimum) }
    static let keys = ["name", "areas", "homeTiles", "nightLook", "ambient", "theme", "brightness", "nightBehavior", "nightBrightness"]
    static func blob(_ value: JSONValue, at: String) throws -> JSONValue? {
        guard case .object = value else { return nil }
        var prefs = value.object.filter { keys.contains($0.key) }
        prefs["imported_from"] = "hub"; prefs["imported_at"] = .string(at)
        let result = JSONValue.object(prefs)
        guard result.data.count <= 16384 else { throw FlightDayCommandError("prefs_too_large") }
        return result
    }
    public func attempt(config: ConnectionConfig, legacyID: String, screen: JSONValue, pairScreen: Bool,
                        origin: ConnectionConfig? = nil, safe: () -> Bool, rollbackSafe: () -> Bool = { true }, acceptPrefs: (JSONValue) -> Void = { _ in }, activate: (ConnectionConfig) -> Void) async -> Outcome {
        guard Self.enabled, !busy, !DemoHouse.enabled, !PlatformSetupPolicy.recorded,
              ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1", let connection = config.ha else { return .deferred }
        busy = true; defer { busy = false }
        do {
            var journal = try load()
            guard journal == nil || journal?.old.ha?.baseURL == connection.baseURL || journal?.candidate?.ha?.baseURL == connection.baseURL else { throw FlightDayCommandError("migration_identity_changed") }
            if let journal, journal.finalSeen { return try await finishFinal(journal) }
            let info: JSONValue
            do { info = try await command(journal?.candidate?.ha ?? connection, ["type": "flightday/info"]) }
            catch let error as FlightDayCommandError where ["unknown_command", "not_found"].contains(error.code) {
                if var journal, !journal.finalSeen, journal.terminalSeen != true, rollbackSafe(), config.pairedScreen, let old = journal.old.ha {
                    let rows = try await command(old, ["type": "get_states"])
                    let phase = rows.array.first { $0["entity_id"].string == "input_select.launch_state" }?["state"].string
                    guard ["idle", "up", "scrubbed"].contains(phase ?? ""), rollbackSafe() else { return .deferred }
                    journal.candidate = config; journal.phase = "candidate"; journal.switchStateSeen = nil; try save(journal)
                    guard commit(journal.old) else { throw FlightDayCommandError("credential_not_saved") }; activate(journal.old)
                }
                return .deferred
            }
            let infoState = ["installed", "shadow", "engine_live", "live", "final"].contains(info["switch_state"].string ?? "") ? info["switch_state"].string : nil
            if var saved = journal, saved.switchStateSeen != infoState { saved.switchStateSeen = infoState; try save(saved); journal = saved }
            if info["switch_state"].string == "final", var saved = journal {
                saved.terminalSeen = true; try save(saved); journal = saved
                if saved.phase == "complete" { return try await finishFinal(saved) }
            }
            if !["live", "final"].contains(info["switch_state"].string ?? "") || info["legacy_hold"].bool == true {
                if var journal, !journal.finalSeen, journal.terminalSeen != true, rollbackSafe(), config.pairedScreen, let old = journal.old.ha {
                    let rows = try await command(old, ["type": "get_states"])
                    let phase = rows.array.first { $0["entity_id"].string == "input_select.launch_state" }?["state"].string
                    guard ["idle", "up", "scrubbed"].contains(phase ?? ""), rollbackSafe() else { return .deferred }
                    journal.candidate = config; journal.phase = "candidate"; journal.switchStateSeen = infoState; try save(journal)
                    guard commit(journal.old) else { throw FlightDayCommandError("credential_not_saved") }; activate(journal.old)
                }
                return .deferred
            }
            guard safe() else { return .deferred }
            // A legacy/shared administrator token must never be relabelled as a person's credential.
            guard pairScreen || info["principal"].string == "user" || config.oauthRefreshToken != nil else { throw FlightDayCommandError("person_sign_in_required") }
            guard Self.supports(minimum: info["min_client_level"]) else { return .deferred }
            if journal == nil {
                guard legacyID.range(of: "^[a-z0-9-]{1,40}$", options: .regularExpression) != nil else { throw FlightDayCommandError("invalid_legacy_id") }
                journal = HouseMigrationJournal(legacyID: legacyID, expectedScreenID: screen["id"].string, old: origin ?? config)
                journal?.switchStateSeen = infoState
                try save(journal!)
            }
            var j = journal!
            if info["switch_state"].string == "final", j.terminalSeen != true { j.terminalSeen = true; try save(j) }
            guard j.legacyID == legacyID, let old = j.old.ha else { throw FlightDayCommandError("migration_identity_changed") }
            if !pairScreen, j.phase == "intent" {
                // Person devices keep their own sign-in; registration is idempotent per install and refresh token.
                try await requireLive(connection, safe: safe)
                let registration = try await command(connection, ["type": "flightday/screen/register", "client_id": .string(ScreenPrefs.deviceID), "name": screen["name"], "kind": screen["kind"], "platform": screen["platform"], "app_version": .string(Self.version)])
                guard let id = registration["screen"]["id"].string else { throw FlightDayCommandError("screen_identity_unavailable") }
                var person = config; person.haMode = .v3
                guard commit(person) else { throw FlightDayCommandError("credential_not_saved") }; activate(person)
                j.expectedScreenID = id; j.screen = registration["screen"]; j.candidate = person; j.phase = "active"; try save(j)
            }
            let pairing = FlightDayPairing(base: old.baseURL, responseFetch: pairingFetch)
            if j.phase == "intent" {
                if let retryAt = j.retryAt, retryAt > .now { return .pending }
                j.retryAt = nil
                j.phase = "starting"; try save(j)
                do {
                    try await requireLive(old, safe: safe, admin: true)
                    _ = try await pairing.start(name: screen["name"].string ?? "Flight Day", kind: screen["kind"].string ?? "tv", platform: screen["platform"].string ?? "tvos", version: Self.version, legacyID: j.legacyID, adminToken: old.token)
                } catch let backoff as FlightDayPairing.Backoff {
                    j.phase = "intent"; j.retryAt = Date.now.addingTimeInterval(Double(backoff.retryAfter)); try save(j); return .pending
                } catch let error as FlightDayCommandError where ["switch_held", "rate_limited", "pairing_disabled", "not_local"].contains(error.code) {
                    j.phase = "intent"; j.retryAt = Date.now.addingTimeInterval(60); try save(j); return .pending
                }
                j.pairing = await pairing.snapshot(); j.phase = "code"; try save(j)
            }
            if j.phase == "starting" { return try repair(j) }
            if let snapshot = j.pairing { await pairing.restore(snapshot) }
            if j.phase == "code" {
                j.phase = "approving"; try save(j)
                try await requireLive(old, safe: safe, admin: true)
                do { _ = try await command(old, ["type": "flightday/pair/approve", "code": .string(j.pairing!.display.replacingOccurrences(of: "-", with: "")), "name": screen["name"], "area": screen["area"], "kind": screen["kind"], "control": screen["control"], "legacy_id": .string(j.legacyID)]) }
                catch let error as FlightDayCommandError where error.code == "switch_held" { j.phase = "code"; try save(j); return .pending }
                j.phase = "approved"; try save(j)
            }
            if ["approved", "approving"].contains(j.phase) {
                let approving = j.phase == "approving"
                // Waiting does not consume the one-shot response. A restart here can resume safely.
                try await Task.sleep(for: .seconds(j.pairing?.interval ?? 3))
                j.phase = "polling"; try save(j)
                try await requireLive(old, safe: safe)
                let polled: FlightDayPairing.Poll
                do { polled = try await pairing.poll() }
                catch let error as FlightDayCommandError where error.code == "switch_held" { j.phase = approving ? "approving" : "approved"; try save(j); return .pending }
                switch polled {
                case .pending: j.phase = approving ? "code" : "approved"; try save(j); return .pending
                case .denied: j.phase = "blocked"; try save(j); throw FlightDayCommandError("pair_denied")
                case .approved(let candidate, let bound):
                    guard bound["legacy_id"].string == j.legacyID, j.expectedScreenID == nil || bound["id"].string == j.expectedScreenID else { throw FlightDayCommandError("pair_identity_mismatch") }
                    var replacement = j.old; replacement.haToken = candidate.token; replacement.haMode = .v3; replacement.pairedScreen = true; replacement.oauthRefreshToken = nil
                    j.candidate = replacement; j.screen = bound; j.phase = "candidate"; try save(j)
                }
            }
            if j.phase == "polling" { return try repair(j) }
            guard let candidate = j.candidate, let next = candidate.ha else { throw FlightDayCommandError("invalid_migration_phase") }
            if j.phase == "candidate" {
                // FlightDaySocket returns commands only after a fresh auth_ok; also verify the bound identity.
                let nextInfo = try await command(next, ["type": "flightday/info"])
                guard nextInfo["principal"].string == "screen", nextInfo["screen_id"].string == j.screen?["id"].string else { throw FlightDayCommandError("pair_identity_mismatch") }
                guard ["live", "final"].contains(nextInfo["switch_state"].string ?? ""), nextInfo["legacy_hold"].bool != true else { throw FlightDayCommandError("switch_not_live") }
                j.phase = "authenticated"; try save(j)
            }
            if j.phase == "authenticated" {
                try await requireLive(next, safe: safe)
                guard safe() else { return .deferred }
                guard commit(candidate) else { throw FlightDayCommandError("credential_not_saved") }; activate(candidate)
                j.phase = "active"; try save(j); reportActiveBackend(contract: 3, credential: candidate.pairedScreen ? "screen" : "person")
            }
            var importedNow = false
            if j.phase == "active" {
                if j.prefs == nil && !j.noPrefs {
                    let hub = try await hubPrefs(j.old)
                    j.prefs = try Self.blob(hub["screens"][j.legacyID], at: ISO8601DateFormatter().string(from: .now)); j.noPrefs = j.prefs == nil; try save(j)
                }
                if let prefs = j.prefs {
                    try await requireLive(next, safe: safe)
                    let result = try await command(next, ["type": "flightday/screen/prefs/set", "prefs": prefs, "if_absent": true])
                    guard result["applied"].bool != nil, case .object = result["prefs"], result["prefs"].data.count <= 16384 else { throw FlightDayCommandError("invalid_import_result") }
                    j.prefs = result["prefs"]
                }
                j.phase = "complete"; j.pairing = nil; try save(j); importedNow = true
            }
            guard j.phase == "complete" else { throw FlightDayCommandError("invalid_migration_phase") }
            if importedNow, let prefs = j.prefs, !j.noPrefs { acceptPrefs(prefs) }
            defaults.set(true, forKey: "flightday.house.prefs.imported|" + connection.baseURL.absoluteString + "|" + j.legacyID)
            if j.terminalSeen == true || info["switch_state"].string == Self.deleteLegacyCredentialOn { return try await finishFinal(j) }
            lastFailure = nil; return .complete
        } catch {
            let code = (error as? FlightDayCommandError)?.code ?? "migration_failed"
            if ["invalid_args", "unauthorized", "invalid"].contains(code), var saved = try? load(), ["starting", "code", "approving"].contains(saved.phase) {
                saved.phase = "blocked"; try? save(saved)
            }
            lastFailure = code; return .failed
        }
    }
    /// Fresh info is mandatory immediately before every issuance/import request; cached UI state is never authority.
    private func requireLive(_ connection: HAConnection, safe: () -> Bool = { true }, admin: Bool = false) async throws {
        let info = try await command(connection, ["type": "flightday/info"])
        guard ["live", "final"].contains(info["switch_state"].string ?? ""), info["legacy_hold"].bool != true else { throw FlightDayCommandError("switch_not_live") }
        guard safe() else { throw FlightDayCommandError("deferred") }
        if admin, info["principal"].string != "admin" { throw FlightDayCommandError("admin_required") }
    }
    private func repair(_ source: HouseMigrationJournal) throws -> Outcome {
        var j = source
        guard j.candidate == nil, j.old.ha != nil else { throw FlightDayCommandError("repair_required") }
        j.recoveryAttempts += 1; j.phase = "intent"; j.pairing = nil
        j.retryAt = Date.now.addingTimeInterval(min(300, 3 * pow(2, Double(min(7, j.recoveryAttempts - 1)))))
        try save(j); return .pending
    }
    private func finishFinal(_ source: HouseMigrationJournal) async throws -> Outcome {
        var j = source
        guard let candidate = j.candidate, candidate.ha != nil else { throw FlightDayCommandError("invalid_final_state") }
        if let old = j.old.ha {
            j.finalSeen = true; j.phase = "finalizing"; try save(j)
            // The shared legacy token must never be revoked by a client. P7 owns the server sweep.
            try eraseLegacy(old)
            await FlightDayClients.shared.discardLegacyConnection(old)
            j.old.haToken = ""; j.old.oauthRefreshToken = nil; j.adminRefreshTokenID = nil
            j.phase = "final"; try save(j)
        }
        if !j.finalLogged {
            log("legacy credential deleted")
            j.finalLogged = true; try save(j)
        }
        lastFailure = nil; return .complete
    }
    private static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0" }
}
