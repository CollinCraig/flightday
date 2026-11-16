import Foundation
import Testing
@testable import FlightDayCore

/// Talks to the real Home Assistant. Runs only when OMARCHY_HA_TOKEN_FILE points at a file holding a long-lived token:
///   OMARCHY_HA_TOKEN_FILE=~/.config/omarchy-wall/ha.token swift test --filter LiveHomeAssistant
/// It reads states and flips `input_boolean.sleep_mode` on and straight back off — nothing else is called.
/// The token is never printed.
private actor Seen {
    var states: [String] = []
    var snapshot = 0
    func add(_ s: String) { states.append(s) }
    func setSnapshot(_ n: Int) { snapshot = n }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["OMARCHY_HA_TOKEN_FILE"] != nil))
struct LiveHomeAssistantTests {
    @Test func readStatesAndToggleSleepMode() async throws {
        let env = ProcessInfo.processInfo.environment
        let path = (env["OMARCHY_HA_TOKEN_FILE"]! as NSString).expandingTildeInPath
        let token = try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let conn = HAConnection(baseURL: URL(string: env["OMARCHY_HA_URL"] ?? ConnectionConfig.defaultHAURL)!, token: token)
        let client = HAClient(conn)

        let name = try await client.ping()
        let states = try await client.states()
        let byDomain = Dictionary(grouping: states, by: \.domain).mapValues(\.count)
        print("LIVE instance: \(name) · \(states.count) entities · " + ["light", "switch", "scene", "script", "media_player", "camera", "calendar", "weather"].map { "\($0)=\(byDomain[$0] ?? 0)" }.joined(separator: " "))
        let map = Dictionary(states.map { ($0.entityID, $0) }, uniquingKeysWith: { $1 })
        let wanted = ["input_boolean.sleep_mode", "input_boolean.launch_alarm_enabled", "input_select.sleep_sound", "input_number.sleep_volume",
                      "input_number.alarm_max_volume", "script.goodnight"]
            + HAClient.weekdays.flatMap { ["input_datetime.launch_time_\($0)", "input_boolean.launch_alarm_\($0)"] }
        let missing = wanted.filter { map[$0] == nil }
        print("LIVE helpers: \(wanted.count - missing.count)/\(wanted.count) present" + (missing.isEmpty ? "" : " · missing: \(missing.joined(separator: ", "))"))
        print("LIVE media players: " + states.filter { $0.domain == "media_player" }.map { "\($0.entityID)[\($0.state)]" }.joined(separator: " "))
        print("LIVE home location from /api/config: \((try await client.homeLocation()) == nil ? "absent" : "present")")

        let sleep = try #require(map["input_boolean.sleep_mode"], "input_boolean.sleep_mode does not exist")
        // Never disturb a night that is already under way.
        try #require(sleep.state == "off", "sleep mode is already ON — left untouched")

        // Live socket: must deliver the snapshot and both changes.
        let seen = Seen()
        let listener = Task {
            for try await e in haEventStream(conn) {
                switch e {
                case .snapshot(let all): await seen.setSnapshot(all.count)
                case .changed(let id, let new) where id == "input_boolean.sleep_mode": await seen.add(new?.state ?? "nil")
                default: break
                }
            }
        }
        defer { listener.cancel() }
        for _ in 0..<50 { if await seen.snapshot > 0 { break }; try await Task.sleep(for: .milliseconds(100)) }
        #expect(await seen.snapshot > 0, "WebSocket never delivered the state snapshot")

        try await client.call("input_boolean", "turn_on", entity: "input_boolean.sleep_mode")
        var on = false
        for _ in 0..<30 { if try await client.state("input_boolean.sleep_mode")?.state == "on" { on = true; break }; try await Task.sleep(for: .milliseconds(100)) }
        try await client.call("input_boolean", "turn_off", entity: "input_boolean.sleep_mode")
        var off = false
        for _ in 0..<30 { if try await client.state("input_boolean.sleep_mode")?.state == "off" { off = true; break }; try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .milliseconds(600))
        let stream = await seen.states
        print("LIVE sleep_mode: REST on=\(on) off=\(off) · WebSocket saw \(stream)")
        #expect(on && off)
        #expect(stream == ["on", "off"])
    }
}
