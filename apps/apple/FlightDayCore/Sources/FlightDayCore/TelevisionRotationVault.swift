import Foundation

/// Sensitive journal: production persists this only in device-only Keychain, never preferences or logs.
public struct TelevisionRotationRecord: Codable, Sendable, Equatable {
    public var rotateID: UUID
    public var screenID: String
    public var old: ConnectionConfig
    public var pending: ConnectionConfig?
    public var receivedAt: Date?
    public var authenticated: Bool
    public init(rotateID: UUID = UUID(), screenID: String, old: ConnectionConfig) {
        self.rotateID = rotateID; self.screenID = screenID; self.old = old
        pending = nil; receivedAt = nil; authenticated = false
    }
}

@MainActor public protocol TelevisionRotationVault {
    func load() throws -> TelevisionRotationRecord?
    func save(_ record: TelevisionRotationRecord) -> Bool
    func promote(_ record: TelevisionRotationRecord) -> Bool
    func clearConfirmed(_ rotateID: UUID) -> Bool
}

public struct KeychainTelevisionRotationVault: TelevisionRotationVault {
    nonisolated private static let key = "flightday.tv.rotation.pending.v1"
    public init() { }
    nonisolated public static var hasRecord: Bool { Keychain.hasDeviceItem(key) }
    nonisolated private static func read() throws -> TelevisionRotationRecord? {
        guard hasRecord else { return nil }
        guard let value = Keychain.deviceString(key), let data = value.data(using: .utf8),
              let record = try? JSONDecoder().decode(TelevisionRotationRecord.self, from: data),
              record.old.ha != nil, !record.screenID.isEmpty,
              !record.authenticated || record.pending?.ha != nil else { throw FlightDayCommandError("credential_storage_unavailable") }
        if let pending = record.pending {
            guard pending.pairedScreen, let next = pending.ha, next.baseURL == record.old.ha?.baseURL else { throw FlightDayCommandError("credential_storage_unavailable") }
        }
        return record
    }
    nonisolated public static func confirmedConfiguration(over current: ConnectionConfig) -> ConnectionConfig {
        guard TelevisionConnectionStore.recovery == nil, let record = try? read(), record.authenticated, let pending = record.pending,
              current.ha == nil || current.ha == record.old.ha || current.ha == pending.ha else { return current }
        return pending
    }
    public func load() throws -> TelevisionRotationRecord? { try Self.read() }
    public func save(_ record: TelevisionRotationRecord) -> Bool {
        guard !DemoHouse.enabled, !PlatformSetupPolicy.recorded,
              ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1",
              let data = try? JSONEncoder().encode(record), let text = String(data: data, encoding: .utf8) else { return false }
        if Self.hasRecord {
            guard let old = try? Self.read(), old.rotateID == record.rotateID,
                  old.screenID == record.screenID, old.old.ha == record.old.ha,
                  !old.authenticated || record.authenticated else { return false }
            return Keychain.updateDeviceString(text, for: Self.key)
        }
        return Keychain.createDeviceString(text, for: Self.key)
    }
    public func promote(_ record: TelevisionRotationRecord) -> Bool {
        guard let stored = try? Self.read(), stored == record, stored.authenticated,
              let pending = stored.pending else { return false }
        return TelevisionConnectionStore.saveRotated(pending)
    }
    public func clearConfirmed(_ rotateID: UUID) -> Bool {
        guard let stored = try? Self.read(), stored.rotateID == rotateID, stored.authenticated,
              let pending = stored.pending, TelevisionConnectionStore.load()?.ha == pending.ha else { return false }
        Keychain.removeDeviceItem(Self.key)
        return !Self.hasRecord
    }
    /// Explicit successful re-pairing supersedes the retired screen's journal; ordinary failures never call this.
    nonisolated static func clearAfterPairedSetup() {
        guard TelevisionConnectionStore.recovery != nil, TelevisionConnectionStore.load()?.pairedScreen == true,
              !DemoHouse.enabled, !PlatformSetupPolicy.recorded,
              ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1" else { return }
        Keychain.removeDeviceItem(key)
    }
}
