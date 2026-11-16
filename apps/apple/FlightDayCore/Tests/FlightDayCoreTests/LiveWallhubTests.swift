import Foundation
import Testing
@testable import FlightDayCore

/// Round-trips a merge patch against the real wallhub. Runs only when OMARCHY_PREFS_TOKEN_FILE is set:
///   OMARCHY_PREFS_TOKEN_FILE=~/.config/omarchy-wall/prefs.token swift test --filter LiveWallhub
/// It adds one clearly named test screen, checks nothing else changed, then deletes it. The token is never printed.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OMARCHY_PREFS_TOKEN_FILE"] != nil))
struct LiveWallhubTests {
    @Test func mergePatchAddsChangesAndRemovesOneScreen() async throws {
        let env = ProcessInfo.processInfo.environment
        let path = (env["OMARCHY_PREFS_TOKEN_FILE"]! as NSString).expandingTildeInPath
        let token = try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let hub = try #require(WallhubClient(env["OMARCHY_WALLHUB_URL"] ?? Hub.defaultURL, token: token))
        let id = "apple-selftest"
        let before = try await hub.fetchPrefs()
        #expect(before.storesScreens)

        let first = ScreenPrefs(name: "Apple self-test", brightness: 60, nightBehavior: "dim")
        try await hub.patch(["screens": .object([id: .object(first.changes(from: nil))])])
        var changed = first
        changed.nightLook = "clock"
        changed.brightness = nil
        try await hub.patch(["screens": .object([id: .object(changed.changes(from: first))])])
        let mid = try await hub.fetchPrefs()
        let stored = try #require(mid.screens[id])
        print("LIVE wallhub stored: nightLook=\(stored.nightLook) brightness=\(String(describing: stored.brightness)) nightBehavior=\(String(describing: stored.nightBehavior)) name=\(stored.name)")
        #expect(stored.nightLook == "clock" && stored.brightness == nil && stored.nightBehavior == "dim" && stored.name == "Apple self-test")

        // Unknown keys must be refused, with nothing changed.
        await #expect(throws: (any Error).self) { try await hub.patch(["screens": .object([id: ["volume": 3]])]) }

        try await hub.patch(["screens": .object([id: .null])])
        let after = try await hub.fetchPrefs()
        #expect(after.screens[id] == nil)
        #expect(after.raw["global"] == before.raw["global"] && after.raw["priorities"] == before.raw["priorities"] && after.raw["pinned_mission_id"] == before.raw["pinned_mission_id"])
        print("LIVE wallhub: test screen removed · \(after.screens.count) screens remain · global and priorities unchanged")
    }

    /// Sleep sharing against the real hub: a clearly named test person with no night data is shared, read back and withdrawn.
    @Test func sleepSummaryRoundTripNeedsTheToken() async throws {
        let env = ProcessInfo.processInfo.environment
        let path = (env["OMARCHY_PREFS_TOKEN_FILE"]! as NSString).expandingTildeInPath
        let token = try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        Hub.configure(env["OMARCHY_WALLHUB_URL"] ?? Hub.defaultURL)
        let id = UUID().uuidString.lowercased()
        // Without the token nothing comes back and nothing can be written.
        #expect(await Hub.sleep(token: "").isEmpty)
        #expect(await Hub.shareSleep(SleepSummary(id: id, name: "Apple self-test", source: "iphone", lastNight: nil, averageAsleepMinutes: nil, nights: 0), personID: id, token: "wrong-token") == false)

        let before = await Hub.sleep(token: token).count
        let mine = SleepSummary(id: id, name: "Apple self-test", source: "iphone", lastNight: nil, averageAsleepMinutes: nil, nights: 0)
        #expect(await Hub.shareSleep(mine, personID: id, token: token))
        let during = await Hub.sleep(token: token)
        #expect(during.contains { $0.id == id && $0.name == "Apple self-test" && $0.lastNight == nil })
        #expect(await Hub.shareSleep(nil, personID: id, token: token))
        let after = await Hub.sleep(token: token)
        #expect(!after.contains { $0.id == id } && after.count == before)
        print("LIVE wallhub sleep: shared, read back and withdrawn · \(after.count) people sharing afterwards")
    }
}
