import Foundation
import Testing
@testable import FlightDayCore

@Suite struct RolesTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    // A bundled relative pointer stays valid when SwiftPM relocates the test resource bundle.
    static let homes: URL? = {
        guard let pointer = Bundle.module.url(forResource: "SyntheticHomes", withExtension: "path", subdirectory: "Fixtures"),
              let relative = try? String(contentsOf: pointer, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return root.appendingPathComponent(relative).standardizedFileURL
    }()

    static var homeFiles: [URL] {
        guard let homes, let files = try? FileManager.default.contentsOfDirectory(at: homes, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
    }
    @Test func canonicalHomesAreBundledByReference() throws {
        _ = try #require(Self.homes)
        #expect(Self.homeFiles.count >= 4)
    }
    @Test(arguments: RolesTests.homeFiles)
    func everySyntheticHomeConforms(_ file: URL) throws {
        let fixture = try JSONValue.parse(Data(contentsOf: file)), ha = fixture["ha"], expected = fixture["expected"]
        let registry = RoleRegistry(entities: ha["entities"].array, devices: ha["devices"].array, areas: ha["areas"].array)
        let result = RoleSuggestions.make(states: ha["states"].array.compactMap(HAEntity.init(json:)), registry: registry, hidden: Set(fixture["hidden"].array.compactMap(\.string)), locationName: ha["config"]["location_name"].string ?? "House", services: ha["services"], haConfig: ha["config"])
        #expect(Set(result.roles.keys) == Set(expected["roles"].object.keys))
        for (role, value) in expected["roles"].object {
            let actual = try #require(result.roles[role], "\(file.lastPathComponent): \(role)")
            #expect(actual.pick == value["pick"], "\(file.lastPathComponent): \(role) pick")
            #expect(actual.confidence == value["confidence"].string, "\(file.lastPathComponent): \(role) confidence")
            #expect(actual.ask == value["ask"].bool, "\(file.lastPathComponent): \(role) ask")
            if !value["candidates"].isNull {
                let encoded: JSONValue = .array(actual.candidates.map { ["value": $0.value, "score": .number(Double($0.score)), "reasons": .array($0.reasons), "summary": .string($0.summary)] })
                #expect(encoded == value["candidates"], "\(file.lastPathComponent): \(role) candidates")
            }
        }
        #expect(try JSONValue.parse(JSONEncoder().encode(result.config.home)) == expected["home"])
        #expect(result.defaults == expected["defaults"])
        #expect(try JSONValue.parse(JSONEncoder().encode(result.config)) == fixture["accepted_config"])
        #expect(result.peopleAsk == expected["people"]["ask"].bool)
        let people = try JSONValue.parse(JSONEncoder().encode(result.config.people))
        #expect(people.array.count == expected["people"]["list"].array.count)
        for (index, person) in expected["people"]["list"].array.enumerated() {
            for (key, value) in person.object { #expect(people[index][key] == value, "\(file.lastPathComponent): person \(index)/\(key)") }
        }
        #expect(try JSONValue.parse(JSONEncoder().encode(result.config.rooms)) == expected["rooms"])
        #expect(try JSONValue.parse(JSONEncoder().encode(result.config.modules)) == expected["modules"])
        _ = try Roles.decode(fixture["accepted_config"].data)
    }
    @Test func demoRolesUseNumericVersionAndValidSchema() throws {
        let config = try RolesStore.demoConfig(fixture: DemoHouse.fixture())
        #expect(config.version == 1)
        _ = try Roles.decode(JSONEncoder().encode(config))
    }
    @Test func sourceContainsNoPhysicalEntityLiterals() throws {
        let sources = Self.root.appendingPathComponent("FlightDayCore/Sources")
        let enumerator = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        let regex = try NSRegularExpression(pattern: #""((?:media_player|climate|vacuum|image|camera|weather|calendar|person|light|switch|remote|sensor|binary_sensor|select)\.[a-z0-9_]+)""#)
        // These are the retained v2 integration's protocol entities, not household devices.
        let protocolEntities: Set<String> = ["sensor.comfort_status", "sensor.comfort_plan", "sensor.house_check"]
        // APL-AG uses this closed contract action identifier, not a physical vacuum entity.
        let agentActions: Set<String> = ["vacuum.clean_rooms"]
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let range = try #require(Range(match.range(at: 1), in: text)), id = String(text[range])
                #expect(protocolEntities.contains(id) || agentActions.contains(id), "Device literal \(id) in \(url.lastPathComponent)")
            }
        }
    }
    @Test func integrationFlagsAreRequiredAndExtensionsRoundTrip() throws {
        var config = Roles.empty
        config.modules.extensions["x_test_integration"] = true
        #expect(try Roles.decode(JSONEncoder().encode(config)).modules.extensions["x_test_integration"] == true)
        for key in ["weather", "room_sensors", "house_check", "morrowdock"] {
            var value = try JSONValue.parse(JSONEncoder().encode(config)).object
            var modules = value["modules"]!.object; modules.removeValue(forKey: key); value["modules"] = .object(modules)
            #expect(throws: (any Error).self) { try Roles.decode(JSONValue.object(value).data) }
        }
    }
    @Test func schemaRequiresControlAndRejectsUnknownRoleVersion() throws {
        var value = try JSONValue.parse(JSONEncoder().encode(Roles.empty)).object
        value["screens"] = [["id": "scr_test1", "name": "Panel", "kind": "panel", "platform": "ios", "area": nil, "tv": nil, "night": "dark", "alarm": true, "wakes_person": nil, "legacy_id": nil]]
        #expect(throws: (any Error).self) { try Roles.decode(JSONValue.object(value).data) }
        var screen = value["screens"]!.array[0].object; screen["control"] = "house"; value["screens"] = [.object(screen)]
        #expect(try Roles.decode(JSONValue.object(value).data).screens[0].control == .house)
        value["version"] = 2
        #expect(throws: (any Error).self) { try Roles.decode(JSONValue.object(value).data) }
    }
    @Test func noTVsMeansNoTVConfidenceOrSetupQuestion() throws {
        let result = RoleSuggestions.make(states: [], registry: RoleRegistry())
        let tvs = try #require(result.roles["tvs"])
        #expect(tvs.pick == [])
        #expect(tvs.confidence == "none")
        #expect(!tvs.ask)
        #expect(tvs.candidates.isEmpty)
    }
    @Test func zeroRoleCoreAndScreenSoundStayAvailable() throws {
        let empty = Roles.empty
        #expect(empty.roles.sleep_sound_on == "screens")
        #expect(empty.modules.launch_alarm && empty.modules.goodnight && empty.modules.weather && empty.modules.space)
        #expect(empty.roles.weather == ["open_meteo"])
        var config = empty
        config.roles.sleep_sound_on = "speaker"
        #expect(try Roles.decode(JSONEncoder().encode(config)).roles.sleep_sound_on == "screens")
        config.roles.sleep_speaker = "media_player.test_speaker"
        #expect(try Roles.decode(JSONEncoder().encode(config)).roles.sleep_sound_on == "speaker")
        config.roles.sleep_speaker = nil; config.roles.alarm_speaker = "media_player.test_alarm"
        #expect(try Roles.decode(JSONEncoder().encode(config)).roles.sleep_sound_on == "speaker")
        config.roles.sleep_sound_on = "off"
        #expect(try Roles.decode(JSONEncoder().encode(config)).roles.sleep_sound_on == "off")
    }
    @Test func screenTVIsRequiredNullableAndRoundTrips() throws {
        var config = Roles.empty
        config.screens = [.init(id: "scr_test1", name: "Panel", kind: "panel", platform: "web", area: nil, night: "dim", alarm: true, control: .house, wakes_person: nil, legacy_id: nil)]
        let encoded = try JSONValue.parse(JSONEncoder().encode(config))
        #expect(encoded["screens"].array[0].object.keys.contains("tv"))
        #expect(try Roles.decode(encoded.data).screens[0].tv == nil)
        config.screens[0].tv = "media_player.test_tv"
        #expect(try Roles.decode(JSONEncoder().encode(config)).screens[0].tv == "media_player.test_tv")
        var missing = encoded.object, screen = encoded["screens"].array[0].object
        screen.removeValue(forKey: "tv"); missing["screens"] = [.object(screen)]
        #expect(throws: (any Error).self) { try Roles.decode(JSONValue.object(missing).data) }
        #expect(throws: (any Error).self) { try JSONDecoder().decode(Roles.Screen.self, from: JSONValue.object(screen).data) }
        screen["tv"] = "light.test_lamp"; missing["screens"] = [.object(screen)]
        #expect(throws: (any Error).self) { try Roles.decode(JSONValue.object(missing).data) }
    }
    @Test func v3AndLocalSourcesShareConfigWithoutNetworkAuthority() throws {
        let config = Roles.empty
        let model: JSONValue = ["config": try JSONValue.parse(JSONEncoder().encode(config)), "entities": ["sleep_mode": "binary_sensor.test_sleep"], "lists": ["lights": ["light.test_lamp"]]]
        let v3: any RolesSource = try V3RolesSource(model: model)
        let local: any RolesSource = LocalRolesSource(config: config)
        #expect(v3.config == local.config)
        #expect(v3.entityKeys["sleep_mode"] == "binary_sensor.test_sleep")
        #expect(v3.lists["lights"] == ["light.test_lamp"])
        #expect(v3.config.roles.thermostat == nil)
    }
    @Test func roleHintsBypassHeuristicsButKeepEligibilityAndCapabilities() throws {
        let states = [HAEntity(entityID: "media_player.test_tv", state: "off", attributes: ["friendly_name": "Outdoor TV", "device_class": "tv", "supported_features": 516]), HAEntity(entityID: "media_player.test_no_play", state: "idle", attributes: ["supported_features": 4]), HAEntity(entityID: "light.test_porch", state: "off"), HAEntity(entityID: "switch.test_fridge", state: "on"), HAEntity(entityID: "switch.test_hidden", state: "on")]
        let registry = RoleRegistry(entities: [["entity_id": "media_player.test_tv", "platform": "braviatv", "area_id": "porch", "labels": ["flightday_sleep_speaker"]], ["entity_id": "media_player.test_no_play", "labels": ["flightday_sleep_speaker"]], ["entity_id": "light.test_porch", "area_id": "porch", "labels": ["flightday_wake_lights"]], ["entity_id": "switch.test_fridge", "labels": ["flightday_goodnight_off"]], ["entity_id": "switch.test_hidden", "hidden_by": "user", "labels": ["flightday_goodnight_off"]]], devices: [], areas: [["area_id": "porch", "name": "Porch"]])
        let result = RoleSuggestions.make(states: states, registry: registry)
        #expect(result.config.roles.sleep_speaker == "media_player.test_tv")
        #expect(result.config.roles.wake_lights == ["light.test_porch"])
        #expect(result.config.roles.goodnight_off.switches == ["switch.test_fridge"])
        let candidate = try #require(result.roles["sleep_speaker"]?.candidates.first)
        #expect(candidate.score == 120)
        #expect(candidate.reasons.contains(["code": "label_hint", "params": ["label": "flightday_sleep_speaker"]]))
    }
    @Test func flightdayExcludedAndSwitchNamesUseWholeWords() {
        let ids = ["switch.test_lamp", "switch.test_highlights", "switch.test_led", "switch.test_flightday"]
        let names = ["Bed lamp", "Highlights", "LED strip", "Flight Day lights"]
        let states = zip(ids, names).map { HAEntity(entityID: $0, state: "off", attributes: ["friendly_name": .string($1)]) }
        let registry = RoleRegistry(entities: ids.map { ["entity_id": .string($0), "area_id": "bedroom", "platform": $0.hasSuffix("flightday") ? "flightday" : "test"] }, devices: [], areas: [["area_id": "bedroom", "name": "Bedroom"]])
        let result = RoleSuggestions.make(states: states, registry: registry)
        #expect(result.config.roles.wake_lights == ["switch.test_lamp"])
        #expect(result.config.roles.goodnight_off.switches == ["switch.test_lamp", "switch.test_led"])
        #expect(!result.roles.values.flatMap(\.candidates).contains { $0.value == "switch.test_flightday" })
    }
    @Test func nullRolesStayOffAndQuietLightsUseAreaInheritance() {
        var config = Roles.empty
        #expect(config.roles.sleep_speaker == nil && config.roles.thermostat == nil && config.roles.vacuum == nil)
        config.roles.bedroom = "bedroom"
        config.roles.wake_lights = ["light.test_bed", "light.test_hall"]
        config.roles.ring_lights = ["switch.test_ring"]
        let registry = RoleRegistry(entities: [["entity_id": "light.test_bed", "device_id": "dev_bed"], ["entity_id": "light.test_hall", "area_id": "hall"]], devices: [["id": "dev_bed", "area_id": "bedroom"]], areas: [])
        #expect(config.wakeLights(quiet: true, registry: registry) == ["light.test_hall"])
        #expect(config.wakeLights(quiet: false, registry: registry).count == 2)
        #expect(config.ringLights(quiet: true).isEmpty)
        #expect(config.ringLights(quiet: false) == ["switch.test_ring"])
    }
    @Test func alarmScreensHonorControlAlarmAndWakesPerson() {
        var config = Roles.empty
        config.screens = [.init(id: "scr_panel", name: "Panel", kind: "panel", platform: "web", area: nil, night: "dim", alarm: true, control: .house, wakes_person: nil, legacy_id: "panel"), .init(id: "scr_phone", name: "Phone", kind: "phone", platform: "ios", area: nil, night: "dim", alarm: false, control: .none, wakes_person: "sam", legacy_id: nil)]
        #expect(config.alarmScreens(crew: ["sam"], quiet: false).map(\.id) == ["scr_panel"])
        #expect(config.alarmScreens(crew: ["sam"], quiet: true).map(\.id) == ["scr_phone"])
        #expect(config.alarmScreens(crew: ["riley"], quiet: true).isEmpty)
    }
    @Test func privateSourcesBuilderDeskAndCountdownMidnight() throws {
        var config = Roles.empty
        config.people = [.init(id: "sam", person: "person.sam", notify: nil, wakes: true, legacy_key: nil, private_sources: ["calendar.sam"], builder_desk: true), .init(id: "riley", person: "person.riley", notify: nil, wakes: true, legacy_key: nil, private_sources: [], builder_desk: false)]
        config.modules.builder_desk = true
        #expect(config.privateSources(excluding: ["riley"]) == ["calendar.sam"])
        #expect(!config.showsBuilderDesk(crew: ["riley"], quiet: true))
        #if FLIGHTDAY_HOUSE
        #expect(config.showsBuilderDesk(crew: ["sam"], quiet: true))
        #else
        #expect(!config.showsBuilderDesk(crew: ["sam"], quiet: true))
        #endif
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let countdown = Roles.Countdown(id: "cd_test1", title: "Trip", date: "2030-01-24", show: ["night"])
        #expect(countdown.line(now: ISO.parse("2030-01-24T07:59:59Z")!, calendar: calendar) == "Trip in 1 day")
        #expect(countdown.line(now: ISO.parse("2030-01-24T08:00:00Z")!, calendar: calendar) == nil)
    }
}
