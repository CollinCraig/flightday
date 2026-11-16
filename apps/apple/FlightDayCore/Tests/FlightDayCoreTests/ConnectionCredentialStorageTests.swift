import Foundation
import Security
import Testing
@testable import FlightDayCore

struct ConnectionCredentialStorageTests {
    @Test func deviceWriteIsNeverSynchronizableOrRestorableElsewhere() {
        for group in [true, false] {
            let query = Keychain.deviceWriteQuery(ConnectionConfig.deviceKeychainKey, group: group)
            #expect(query[kSecAttrSynchronizable] as? Bool == false)
            #expect(query[kSecAttrAccessible] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
            #expect(query[kSecAttrService] as? String == Keychain.service + ".device")
            #expect(query[kSecAttrAccount] as? String != "connection.v1")
        }
    }
    @Test func localScreenOrPersonWinsWithoutLoadingLegacy() throws {
        let legacy = try JSONEncoder().encode(ConnectionConfig(haToken: "sample-4"))
        for paired in [true, false] {
            let local = ConnectionConfig(haToken: paired ? "synthetic-screen" : "sample-5", haMode: .v3, pairedScreen: paired)
            #expect(ConnectionConfig.stored(localPresent: true, local: try JSONEncoder().encode(local), legacy: legacy) == local)
        }
    }
    @Test func lockedOrCorruptLocalItemNeverFallsBackToSyncedCredential() throws {
        let legacy = try JSONEncoder().encode(ConnectionConfig(haToken: "sample-4"))
        #expect(ConnectionConfig.stored(localPresent: true, local: nil, legacy: legacy) == nil)
        #expect(ConnectionConfig.stored(localPresent: true, local: Data("corrupt".utf8), legacy: legacy) == nil)
        #expect(ConnectionConfig.stored(localPresent: false, local: nil, legacy: legacy)?.haToken == "sample-4")
    }
    @Test func finalCleanupQueriesOnlyLegacyAccountNeverDeviceCredential() {
        for query in Keychain.legacyConnectionDeletionQueries() {
            #expect(query[kSecAttrService] as? String == Keychain.service)
            #expect(query[kSecAttrAccount] as? String == "connection.v1")
        }
    }
    @Test func haHeartbeatNeverCarriesHubCredential() {
        let heartbeat = ScreenHeartbeat().payload(state: "day", appVersion: "2.0")
        #expect(heartbeat["credential"].isNull)
        #expect(heartbeat.object.keys.sorted() == ["app_version", "contract", "state", "type"])
    }
}
