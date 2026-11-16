import Foundation
import Testing
@testable import FlightDayCore
@Suite struct BuildTrackTests {
    @Test @MainActor func migrationMatchesTheBuildTrack() {
        #if FLIGHTDAY_HOUSE
        #expect(HouseClientMigration.enabled)
        #else
        #expect(!HouseClientMigration.enabled)
        #expect(!HouseClientMigration.hasJournal)
        #endif
    }
    @Test func legacyDefaultsAreHouseOnly() throws {
        let value = try JSONDecoder().decode(ConnectionConfig.self, from: Data("{}".utf8))
        #if FLIGHTDAY_HOUSE
        #expect(value.haMode == .legacyV2)
        #else
        #expect(value.haMode == .automatic)
        #expect(ConnectionConfig.defaultHAURL.isEmpty && Hub.defaultURL.isEmpty)
        #endif
    }
    @Test func explicitLegacySelectionUsesTheTrack() async throws {
        let conn = HAConnection(baseURL: URL(string: "https://ha.example")!, token: "fixture", mode: .legacyV2)
        #if FLIGHTDAY_HOUSE
        let client = LegacyV2Client(conn)
        #expect(client.contract == 2)
        #else
        let pool = FlightDayClients()
        await #expect(throws: FlightDayCommandError.self) { try await pool.client(conn) }
        #endif
    }
}
