import Foundation
import Testing
@testable import FlightDayCore

@Suite struct DemoHouseTests {
    @Test(arguments: ["ios", "ipados", "macos", "tvos", "watchos"])
    func observationAgesUseTheDisplayClock(_ platform: String) throws {
        let f = try DemoHouse.resolved(selection: .init(scenario: .clear, now: monday), platform: platform)
        for row in f.value["states"].array {
            let entity = try #require(HAEntity(json: row))
            let at = try #require(entity.lastUpdated)
            #expect(at <= f.clock)
            #expect((300...3600).contains(f.clock.timeIntervalSince(at)))
        }
    }
    @Test func interactiveDemoUsesCurrentTime() throws {
        let actual = Date.now
        let f = try DemoFixture.load(selection: .init(scenario: .clear), platform: "ios")
        #expect(abs(f.clock.timeIntervalSince(actual)) < 30)
    }
    let monday = DemoTimeResolver.parse("2026-11-16T08:12")!
    @Test(arguments: ["ios", "ipados", "macos", "tvos", "watchos"])
    func alarmClockScenarioNeedsNoDeviceRolesAndTargetsThisScreen(_ platform: String) throws {
        let f = try DemoHouse.resolved(selection: .init(scenario: .alarmClock, now: monday), platform: platform).value
        let config = try V3RolesSource(model: f["model"]).config
        #expect(config.roles.sleep_speaker == nil && config.roles.thermostat == nil && config.roles.vacuum == nil)
        #expect(config.roles.wake_lights.isEmpty && config.roles.cameras.isEmpty && config.roles.tvs.isEmpty)
        #expect(config.roles.sleep_sound_on == "screens" && config.roles.weather == ["open_meteo"])
        #expect(config.modules.launch_alarm && config.modules.goodnight && config.modules.weather)
        #expect(!config.modules.vacuum && !config.modules.comfort_schedule && !config.modules.room_sensors)
        #expect(f["states"].array.count == 125)
        #expect(f["model"]["lists"].object.values.allSatisfy { $0.array.isEmpty })
        #expect(f["model"]["launch"]["screens"].array == [f["this_screen"]])
        #expect(f["model"]["launch"]["audio_screens"].array == [f["this_screen"]])
        #expect(f["model"]["integrations"].array.first { $0["id"].string == "launch_alarm" }?["status"].string == "on")
    }
    @Test func zeroRoleGoodnightAndPreviewDoNotTouchAnyHouseholdDevice() async throws {
        let t = DemoTransport(selection: .init(scenario: .alarmClock, now: monday), platform: "ios")
        let before = try await t.command(["type": "get_states"]).array.filter { ["light", "media_player", "climate", "vacuum", "switch"].contains(String(($0["entity_id"].string ?? "").prefix { $0 != "." })) }
        _ = try await t.action("goodnight")
        await t.tick(at: Date.now.addingTimeInterval(4))
        let sleeping = try await t.command(["type": "flightday/model"])
        #expect(sleeping["launch"]["audio_screens"].array == ["scr_demophone"])
        #expect(sleeping["launch"]["sound_url"].string == "demo-sound://sleep")
        let preview = try await t.action("test_alarm")
        #expect(preview["launch"]["duration_s"].double == 60 && preview["launch"]["audio_screens"].array == ["scr_demophone"])
        await t.tick(at: Date.now.addingTimeInterval(30))
        let after = try await t.command(["type": "get_states"]).array.filter { ["light", "media_player", "climate", "vacuum", "switch"].contains(String(($0["entity_id"].string ?? "").prefix { $0 != "." })) }
        // Integration-owned switches may change, but physical entities never do.
        func physical(_ rows: [JSONValue]) -> [String: JSONValue] {
            Dictionary(rows.filter { !($0["entity_id"].string ?? "").contains("flightday_") }.map { ($0["entity_id"].string ?? "", ["state": $0["state"], "attributes": $0["attributes"]]) }, uniquingKeysWith: { _, new in new })
        }
        #expect(physical(before) == physical(after))
    }
    @Test func realSpaceSnapshotHasProvenanceAndLoadsLocally() async throws {
        let snapshot = try DemoFixture.readSnapshot()
        #expect(snapshot["captured_at"].date != nil && !snapshot["source"].isNull)
        let transport = DemoTransport(selection: .init(now: monday, space: .snapshot))
        let payload = try JSONValue.parse(await transport.cachedPayload("ll2-launches"))
        #expect(payload == snapshot["launches"]["data"])
    }
    @Test(arguments: ["media_player.bedroom_speaker", "media_player.kitchen_speaker"])
    func canonicalBrowseAndFavoritesPopulateDemoPlayCache(_ player: String) async throws {
        let transport = DemoTransport(selection: .init(now: monday), platform: "tvos")
        let play: JSONValue = ["type": "flightday/control", "domain": "media_player", "service": "play_media", "target": ["entity_id": .string(player)], "data": ["media_content_id": "FV:demo/1", "media_content_type": "favorite_item_id"]]
        await #expect(throws: FlightDayCommandError.self) { try await transport.command(play) }
        let browse = try await transport.command(["type": "flightday/media/browse", "entity_id": .string(player)])
        #expect(browse["children"].array.count == 4 && browse["children"].array.allSatisfy { $0["can_play"].bool == true && $0["children"].isNull })
        _ = try await transport.command(play)
        let favorites = try await transport.command(["type": "flightday/media/favorites", "entity_id": .string(player)])
        #expect(favorites["items"].array.count == 4 && favorites["source"].string == "favorites")
    }
    @Test func demoPlayReceiptsExpireAndStayWithTheirScreenAndPlayer() async throws {
        let clock = DemoReadClock()
        let transport = DemoTransport(selection: .init(now: monday), platform: "tvos", now: { clock.now })
        let play: JSONValue = ["type": "flightday/control", "domain": "media_player", "service": "play_media", "target": ["entity_id": "media_player.bedroom_speaker"], "data": ["media_content_id": "FV:demo/1"]]
        _ = try await transport.command(["type": "flightday/media/favorites", "entity_id": "media_player.kitchen_speaker"])
        await #expect(throws: FlightDayCommandError.self) { try await transport.command(play) }
        _ = try await transport.command(["type": "flightday/media/favorites", "entity_id": "media_player.bedroom_speaker"])
        _ = try await transport.command(play)
        let other = DemoTransport(selection: .init(now: monday), platform: "tvos")
        await #expect(throws: FlightDayCommandError.self) { try await other.command(play) }
        clock.advance(600)
        await #expect(throws: FlightDayCommandError.self) { try await transport.command(play) }
    }
    @Test func demoRoomsComeFromAdapterAndRejectInventedIDs() async throws {
        let transport = DemoTransport(selection: .init(now: monday), platform: "ios")
        let rooms = try await transport.command(["type": "flightday/vacuum/rooms", "entity_id": "vacuum.robot"])
        #expect(rooms["adapter"].string == "demo" && rooms["rooms"].array.count == 5)
        #expect(rooms["as_of"].date == monday.addingTimeInterval(-10_800))
        _ = try await transport.command(["type": "call_service", "domain": "vacuum", "service": "clean_rooms", "target": ["entity_id": "vacuum.robot"], "service_data": ["rooms": ["1"]]])
        await #expect(throws: FlightDayCommandError.self) { try await transport.command(["type": "call_service", "domain": "vacuum", "service": "clean_rooms", "target": ["entity_id": "vacuum.robot"], "service_data": ["rooms": ["invented"]]]) }
        await #expect(throws: FlightDayCommandError.self) { try await transport.command(["type": "flightday/vacuum/rooms", "entity_id": "vacuum.other"]) }
    }
    @Test func canonicalFixtureLocationAndRegistries() throws {
        let f = try DemoHouse.resolved(selection: .init(now: monday)).value
        #expect(f["config"]["latitude"].double == 28.5244 && f["config"]["longitude"].double == -80.6823)
        #expect(f["states"].array.count == 125 && f["rooms"].array.count == 6)
        let comfort = try #require(f["states"].array.first { $0["entity_id"].string == "sensor.comfort_status" })
        #expect(comfort["state"].string == "auto")
        #expect(comfort["attributes"]["status_line"].string == "Comfort · Day schedule")
        #expect(f["model"]["entities"]["wake_mon"].string != nil && f["model"]["entities"]["wake_monday"].isNull)
        #expect(f["model"]["config"]["screens"].array.first { $0["id"].string == "scr_demotv" }?["tv"].string == "media_player.living_room_tv")
        #expect(f["model"]["integrations"].array.contains { $0["id"].string == "x_bin_day" })
    }
    @Test(arguments: DemoHouse.Scenario.allCases)
    func everyScenarioLoadsWithoutTimeTokens(_ scenario: DemoHouse.Scenario) throws {
        let fixture = try DemoHouse.resolved(selection: .init(scenario: scenario, now: monday), platform: "tvos").value
        let text = String(decoding: fixture.data, as: UTF8.self)
        // Known token anchors cannot survive the resolved runtime projection.
        for marker in ["@now", "@today", "@tomorrow", "@derived", "@lastwake", "@scenario", "@local:"] { #expect(!text.contains(marker)) }
        #expect(fixture["model"]["hub"]["token"].isNull)
        #expect(fixture["model"]["config"]["people"].array.allSatisfy { $0["notify"].isNull && $0["legacy_key"].isNull })
        #expect(fixture["principal"].string == "screen" && fixture["this_screen"].string == "scr_demotv")
        #expect(fixture["hub"]["/v1/weather/nowcast"]["source"].string == "demo")
    }
    @Test(arguments: ["ios", "ipados", "macos", "watchos"])
    func personPlatformsStayUserPrincipals(_ platform: String) throws {
        let f = try DemoHouse.resolved(selection: .init(now: monday), platform: platform).value
        #expect(f["principal"].string == "user")
        #expect(f["this_screen"].string != "scr_demotv")
    }
    @Test func timeTokensUseTheHomeCalendarAndLastScheduleWake() throws {
        let resolver = DemoTimeResolver(now: monday, zone: TimeZone(identifier: "America/New_York")!, lastWake: DemoTimeResolver.parse("2026-11-16T06:45")!)
        #expect(resolver.token("@today")?.string == "2026-11-16")
        #expect(resolver.token("@day+12")?.string == "2026-11-28")
        #expect(resolver.token("@local:day-1 06:45")?.string == "2026-11-15T06:45")
        #expect(resolver.token("@now-1d+2h")?.date == DemoTimeResolver.parse("2026-11-15T10:12"))
        #expect(resolver.token("@lastwake+8m")?.date == DemoTimeResolver.parse("2026-11-16T06:53"))
        #expect(resolver.token("@hour+2")?.date == DemoTimeResolver.parse("2026-11-16T10:00"))
        #expect(resolver.token("@today 99:99") == nil)
    }
    @Test func lastWakeAndDayArithmeticRespectDSTAndWeekendSchedule() throws {
        let f = try DemoHouse.resolved(selection: .init(now: DemoTimeResolver.parse("2026-11-16T06:00")!)).value
        let riley = f["hub"]["/v1/sleep"]["people"].array.first { $0["id"].string == "riley" }
        #expect(riley?["lastNight"]["wake"].date == DemoTimeResolver.parse("2026-11-15T08:30"))
        let date = DemoTimeResolver.parse("2026-11-01T12:00")!
        let resolver = DemoTimeResolver(now: date, zone: TimeZone(identifier: "America/New_York")!)
        #expect(resolver.token("@now-1d")?.date == DemoTimeResolver.parse("2026-10-31T12:00"))
    }
    @Test func warmLightToggleAndThermostatOff() async throws {
        let t = DemoTransport(selection: .init(now: monday))
        _ = try await t.request("services/light/turn_on", method: "POST", body: ["entity_id": "light.bedroom_lamp", "color_temp_kelvin": 6500])
        let lamp = try JSONValue.parse(await t.request("states/light.bedroom_lamp"))
        #expect(lamp["attributes"]["color_temp_kelvin"] == lamp["attributes"]["min_color_temp_kelvin"])
        _ = try await t.request("services/climate/set_hvac_mode", method: "POST", body: ["entity_id": "climate.hallway", "hvac_mode": "off"])
        let before = try JSONValue.parse(await t.request("states/climate.hallway"))
        await t.tick(at: Date.now.addingTimeInterval(600))
        let after = try JSONValue.parse(await t.request("states/climate.hallway"))
        #expect(after["state"].string == "off" && after["attributes"]["current_temperature"] == before["attributes"]["current_temperature"])
    }
    @Test func previewSnoozeUpAndScrubUseTheV3ActionSurface() async throws {
        let t = DemoTransport(selection: .init(now: monday))
        let preview = try await t.action("test_alarm")
        #expect(preview["launch"]["duration_s"].double == 60)
        let snooze = try await t.action("snooze")
        let until = try #require(snooze["launch"]["count_at"].date)
        #expect((58...61).contains(until.timeIntervalSinceNow))
        _ = try await t.action("up")
        #expect(try await t.command(["type": "flightday/model"])["launch"]["state"].string == "up")
        _ = try await t.action("test_alarm"); _ = try await t.action("scrub")
        #expect(try await t.command(["type": "flightday/model"])["launch"]["state"].string == "scrubbed")
    }
    @Test func vacuumUsesCanonicalTimedRouteAndDock() async throws {
        let t = DemoTransport(selection: .init(now: monday))
        _ = try await t.request("services/vacuum/start", method: "POST", body: ["entity_id": "vacuum.robot"])
        #expect(try JSONValue.parse(await t.request("states/vacuum.robot"))["attributes"]["status"].string == "Cleaning · Kitchen")
        await t.tick(at: Date.now.addingTimeInterval(121))
        #expect(try JSONValue.parse(await t.request("states/vacuum.robot"))["attributes"]["status"].string == "Cleaning · Living Room")
        _ = try await t.request("services/vacuum/return_to_base", method: "POST", body: ["entity_id": "vacuum.robot"])
        await t.tick(at: Date.now.addingTimeInterval(182))
        #expect(try JSONValue.parse(await t.request("states/vacuum.robot"))["state"].string == "docked")
    }
    @Test func calendarTodoAndModelExtrasComeFromTheCanonicalFiles() async throws {
        let t = DemoTransport(selection: .init(now: monday))
        #expect(try await t.command(["type": "config/area_registry/list"]).array.count == 6)
        let events = try JSONValue.parse(await t.request("calendars/calendar.family")).array
        #expect(events.contains { $0["summary"].string == "Pick up groceries" })
        let todo = try JSONValue.parse(await t.request("services/todo/get_items", method: "POST", body: ["entity_id": "todo.chores"]))
        #expect(todo["service_response"]["todo.chores"]["items"].array.contains { $0["summary"].string == "Library books due" })
        let model = FlightDayModel(try await t.command(["type": "flightday/model"]))
        #expect(model.integrations.count == 16 && model.lines.count == 1 && model.checks.count == 2)
        #expect(model.integrations.contains { $0.id == "x_bin_day" && $0.status == .on })
    }
    @Test func demoUsesTheSameScreenProxyAsTheRealV3Client() async throws {
        let transport = DemoTransport(selection: .init(now: monday), platform: "tvos")
        let client = DemoFlightDayClient(transport: transport)
        #expect(try await client.info().principal == .screen)
        _ = try await client.send("services/light/turn_on", method: "POST", body: ["entity_id": "light.living_room_lamp"])
        #expect(try JSONValue.parse(await transport.request("states/light.living_room_lamp"))["state"].string == "on")
        await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": "call_service", "domain": "light"]) }
    }
}

private final class DemoReadClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_000)
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value.addTimeInterval(seconds) } }
}
