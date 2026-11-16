import Foundation
import Testing
@testable import FlightDayCore

private enum V3Fixture {
    static func read(_ name: String) throws -> JSONValue {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/ha-v3"))
        return try JSONValue.parse(Data(contentsOf: url))
    }
    static let rotateID = "11111111-2222-4333-8444-555555555555"
    static let connection = HAConnection(baseURL: URL(string: "https://fixture.invalid")!, token: "sample-6", mode: .v3, pairedScreen: true)
}

private actor RecordedV3Wire: FlightDayWire {
    private var infoValue: JSONValue
    private var modelValue: JSONValue
    private var recorded: [JSONValue]
    private let infoError: String?
    private let rotationError: String?
    private var streams: [AsyncThrowingStream<JSONValue, Error>.Continuation] = []
    private(set) var calls: [JSONValue] = []
    private(set) var closed = false
    private let readOverrides: [String: JSONValue]
    private var prefs: JSONValue = ["theme": "tokyo-night"]
    init(principal: String = "screen", control: String = "room", minimum: JSONValue = .number(0), infoError: String? = nil,
         model: JSONValue? = nil, messages: [JSONValue] = [], reads: [String: JSONValue] = [:], rotationError: String? = nil) throws {
        var info = try V3Fixture.read("info").object; info["principal"] = .string(principal); info["min_client_level"] = minimum; info["min_client"] = ["apple": "9999"]
        self.rotationError = rotationError
        readOverrides = reads
        infoValue = .object(info)
        var source = try model ?? V3Fixture.read("model")
        var config = source["config"].object
        var screen = config["screens"]!.array[0].object; screen["control"] = .string(control)
        config["screens"] = [.object(screen)]
        var value = source.object; value["config"] = .object(config); source = .object(value)
        modelValue = source; recorded = messages; self.infoError = infoError
    }
    func command(_ payload: JSONValue) async throws -> JSONValue {
        calls.append(payload)
        if let type = payload["type"].string, let value = readOverrides[type] { return value }
        switch payload["type"].string {
        case "flightday/info": if let infoError { throw FlightDayCommandError(infoError) }; return infoValue
        case "flightday/model": return modelValue
        case "flightday/screen/rotate":
            if let rotationError { throw FlightDayCommandError(rotationError) }
            return try V3Fixture.read("screen-rotate")["success"]
        case "get_states": return try V3Fixture.read("states")
        case "flightday/media/browse", "flightday/media/favorites", "flightday/vacuum/rooms": return try V3Fixture.read("control-reads")[payload["type"].string!]
        case "flightday/history/mornings": return try V3Fixture.read("history")
        case "flightday/screen/prefs/get": return ["prefs": prefs]
        case "flightday/screen/prefs/set": prefs = payload["prefs"]; return ["prefs": prefs]
        default: return ["result": "ok"]
        }
    }
    func subscribe(_ payload: JSONValue) async throws -> AsyncThrowingStream<JSONValue, Error> {
        calls.append(payload)
        let pair = AsyncThrowingStream<JSONValue, Error>.makeStream(); streams.append(pair.continuation)
        if payload["type"].string == "flightday/subscribe" { for message in recorded where message["type"].string == "event" { pair.continuation.yield(message["event"]) } }
        return pair.stream
    }
    func close() { closed = true; let all = streams; streams = []; all.forEach { $0.finish() } }
}

@Suite struct FlightDayV3Tests {
    @Test(arguments: ["day", "ambient", "night", "alarm"])
    func heartbeatPreservesForegroundInputAndStripsCallerIdentity(_ state: String) async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        _ = try await client.command(["type": "flightday/screen/heartbeat", "state": .string(state), "app_version": "2", "foreground": true, "last_input_s": 90000.9, "screen_id": "forged"])
        let sent = try #require(await wire.calls.last)
        #expect(sent["state"].string == state && sent["contract"].int == 3 && sent["foreground"].bool == true)
        #expect(sent["last_input_s"].int == 86400 && sent["screen_id"].isNull)
    }
    @Test func heartbeatUnknownInputAndLegacyOmissionRemainFailClosed() async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        _ = try await client.command(["type": "flightday/screen/heartbeat", "state": "day", "app_version": "2"])
        #expect(await wire.calls.last?.object["foreground"] == nil)
        _ = try await client.command(["type": "flightday/screen/heartbeat", "state": "night", "foreground": false, "last_input_s": 1])
        #expect(await wire.calls.last?["last_input_s"].isNull == true)
        _ = try await client.command(["type": "flightday/screen/heartbeat", "state": "day", "foreground": true, "last_input_s": .null])
        #expect(await wire.calls.last?["last_input_s"].isNull == true)
        await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": "flightday/screen/heartbeat", "state": "invalid", "foreground": true]) }
        await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": "flightday/screen/heartbeat", "state": "day", "foreground": "active"]) }
        await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": "flightday/screen/heartbeat", "state": "day", "foreground": true, "last_input_s": -1]) }
    }
    @Test func onlyForegroundGesturesCreateHeartbeatInputEvidence() {
        var activity = ScreenHeartbeat()
        let now = Date(timeIntervalSince1970: 2_000_000)
        activity.input(at: now)
        #expect(activity.payload(state: "day", appVersion: "2", now: now).object["foreground"] == nil)
        activity.setForeground(true)
        #expect(activity.payload(state: "day", appVersion: "2", now: now)["last_input_s"].isNull)
        activity.input(at: now)
        #expect(activity.payload(state: "ambient", appVersion: "2", now: now.addingTimeInterval(2.9))["last_input_s"].int == 2)
        #expect(activity.payload(state: "day", appVersion: "2", now: now.addingTimeInterval(90000))["last_input_s"].int == 86400)
        activity.setForeground(false); activity.input(at: now)
        #expect(activity.payload(state: "night", appVersion: "2", now: now)["last_input_s"].isNull)
        activity.setForeground(true)
        #expect(activity.payload(state: "day", appVersion: "2", now: now)["last_input_s"].isNull)
    }
    @Test(arguments: [JSONValue.null, .string("not-a-uuid")])
    func rotationRequiresAnExplicitPersistedUUID(_ id: JSONValue) async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": "flightday/screen/rotate", "rotate_id": id]) }
        #expect(await wire.calls.allSatisfy { $0["type"].string != "flightday/screen/rotate" })
    }
    @Test func rotateUsesAuthenticatedScreenAndReturnsCredentialWithoutSavingIt() async throws {
        let wire = try RecordedV3Wire(), original = V3Fixture.connection
        let client = FlightDayV3Client(original, wire: wire)
        let result = try await client.command(["type": "flightday/screen/rotate", "rotate_id": .string(V3Fixture.rotateID), "screen_id": "forged", "client_id": "forged", "by": "forged"])
        let recording = try V3Fixture.read("screen-rotate")
        #expect(result == recording["success"])
        #expect(await wire.calls.last == recording["request"])
        #expect(original.token == V3Fixture.connection.token)
        #expect(try await client.info().screenID == "scr_sample")
    }
    @Test(arguments: ["admin", "user"])
    func rotateIsNeverAvailableToAPerson(_ principal: String) async throws {
        let wire = try RecordedV3Wire(principal: principal)
        let person = HAConnection(baseURL: V3Fixture.connection.baseURL, token: "sample-6", mode: .v3)
        let client = FlightDayV3Client(person, wire: wire)
        await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": "flightday/screen/rotate", "rotate_id": .string(V3Fixture.rotateID)]) }
        #expect(await wire.calls.allSatisfy { $0["type"].string != "flightday/screen/rotate" })
    }
    @Test func failedRotationLeavesOldClientUsableAndDoesNotRetryAutomatically() async throws {
        let failure = try V3Fixture.read("screen-rotate")["failure"]["code"].string
        let wire = try RecordedV3Wire(rotationError: failure), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": "flightday/screen/rotate", "rotate_id": .string(V3Fixture.rotateID)]) }
        _ = try await client.currentModel()
        #expect(await wire.calls.filter { $0["type"].string == "flightday/screen/rotate" }.count == 1)
        #expect(await wire.closed == false)
        #expect(try await client.info().principal == .screen)
    }
    @Test(arguments: [JSONValue.null, .string(""), .string("invalid credential\n")])
    func malformedRotatedCredentialsAreRejected(_ value: JSONValue) async throws {
        let wire = try RecordedV3Wire(reads: ["flightday/screen/rotate": ["access_token": value, "rotate_id": .string(V3Fixture.rotateID)]])
        let client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": "flightday/screen/rotate", "rotate_id": .string(V3Fixture.rotateID)]) }
    }
    @Test func rotationScheduleUsesInstallBuildAndNinetyDayBoundary() {
        let now = Date(timeIntervalSince1970: 20_000_000)
        #expect(ScreenCredentialRotation.isDue(installedBuild: "1.0/2", lastSuccessfulBuild: nil, lastSuccessfulRotation: nil, now: now))
        #expect(ScreenCredentialRotation.isDue(installedBuild: "1.0/2", lastSuccessfulBuild: "1.0/1", lastSuccessfulRotation: now, now: now))
        let last = now.addingTimeInterval(-90 * 24 * 60 * 60)
        #expect(ScreenCredentialRotation.isDue(installedBuild: "1.0/2", lastSuccessfulBuild: "1.0/2", lastSuccessfulRotation: last, now: now))
        #expect(!ScreenCredentialRotation.isDue(installedBuild: "1.0/2", lastSuccessfulBuild: "1.0/2", lastSuccessfulRotation: last.addingTimeInterval(1), now: now))
        // Failure leaves the success markers unchanged, so the next launch remains due.
        #expect(ScreenCredentialRotation.isDue(installedBuild: "1.0/2", lastSuccessfulBuild: "1.0/1", lastSuccessfulRotation: last, now: now))
    }
    @Test(arguments: ["launch_sequence", "goodnight"])
    func audioTargetsAreRequiredAndSeparateFromVisualTargets(_ action: String) throws {
        let model = try V3Fixture.read("model")
        var fields: [String: JSONValue] = ["v": 3, "action": .string(action), "launch_at": "2026-11-16T07:00:00-05:00", "screens": ["scr_sample", "scr_other"], "audio_screens": ["scr_other"]]
        let event = try #require(FlightDayV3Client.wallEvent(.object(fields), model: model, base: V3Fixture.connection.baseURL))
        #expect(event.targets("scr_sample") && !event.playsAudio(on: "scr_sample"))
        #expect(event.playsAudio(on: "scr_other"))
        fields["audio_screens"] = nil
        let silent = try #require(FlightDayV3Client.wallEvent(.object(fields), model: model, base: V3Fixture.connection.baseURL))
        #expect(!silent.playsAudio(on: "scr_sample") && !silent.playsAudio(on: "scr_other"))
    }
    @Test func incorrectlyPrivilegedPairedTokenCannotBecomeAPersonClient() async throws {
        let wire = try RecordedV3Wire(principal: "admin"), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        await #expect(throws: FlightDayCommandError.self) { try await client.personControl(domain: "light", service: "turn_on", entityID: "light.kitchen", data: [:]) }
        #expect(await wire.calls.allSatisfy { $0["type"].string != "call_service" && $0["type"].string != "flightday/control" })
    }
    @Test(arguments: ["https://external.invalid/image", "//external.invalid/image", "/api/../config", "/api/\\external.invalid"])
    func mediaThumbnailRejectsNonProxyPathsWithoutNetwork(_ path: String) async throws {
        await #expect(throws: FlightDayCommandError.self) { try await HAClient(V3Fixture.connection).mediaThumbnail(path) }
    }
    @Test(arguments: ["flightday/media/browse", "flightday/media/favorites", "flightday/vacuum/rooms"])
    func recordedControlReadsPreserveShapeAndOmitIdentity(_ type: String) async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        let id = type.contains("vacuum") ? "vacuum.robot" : "media_player.bedroom_speaker"
        let result = try await client.command(["type": .string(type), "entity_id": .string(id), "screen_id": "forged", "by": "forged"])
        let expected = try V3Fixture.read("control-reads")[type]
        #expect(result == expected)
        let sent = try #require(await wire.calls.last)
        #expect(Set(sent.object.keys) == ["type", "entity_id"])
        #expect(sent["entity_id"].string == id)
    }
    @Test func browseForwardsOneLevelCursorWithoutGenericHABrowse() async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        _ = try await client.command(["type": "media_player/browse_media", "entity_id": "media_player.bedroom_speaker", "media_content_type": "albums", "media_content_id": "albums"])
        let sent = try #require(await wire.calls.last)
        #expect(sent["type"].string == "flightday/media/browse")
        #expect(sent["media_content_type"].string == "albums" && sent["media_content_id"].string == "albums")
        #expect(await wire.calls.allSatisfy { $0["type"].string != "media_player/browse_media" })
    }
    @Test func favoritesRootFallbackAndTruncationArePreserved() async throws {
        let fixture = try V3Fixture.read("control-reads")["favorites-root"]
        let wire = try RecordedV3Wire(reads: ["flightday/media/favorites": fixture])
        let client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        let result = try await client.command(["type": "flightday/media/favorites", "entity_id": "media_player.bedroom_speaker"])
        #expect(result["source"].string == "root" && result["truncated"].bool == true)
        #expect(result["items"][0]["thumbnail"].string?.hasPrefix("/api/") == true)
    }
    @Test func playCacheRequiresPlayableReceiptForThisPlayerAndExpiresAtTenMinutes() throws {
        let fixture = try V3Fixture.read("control-reads"), now = Date(timeIntervalSince1970: 1_000)
        var cache = FlightDayPlayCache()
        cache.record(fixture["flightday/media/browse"], player: "speaker-a", favorites: false, now: now)
        #expect(cache.permits(player: "speaker-a", content: "FV:sample/1", now: now.addingTimeInterval(599)))
        #expect(!cache.permits(player: "speaker-a", content: "FV:sample/1", now: now.addingTimeInterval(600)))
        #expect(!cache.permits(player: "speaker-b", content: "FV:sample/1", now: now))
        #expect(!cache.permits(player: "speaker-a", content: "albums", now: now))
        let otherScreen = FlightDayPlayCache()
        #expect(!otherScreen.permits(player: "speaker-a", content: "FV:sample/1", now: now))
        cache.record(fixture["flightday/media/favorites"], player: "speaker-b", favorites: true, now: now)
        #expect(cache.permits(player: "speaker-b", content: "FV:sample/1", now: now))
    }
    @Test func proxyPlayRequiresReadReceiptAndCannotReuseAnotherClientReceipt() async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        let data: JSONValue = ["media_content_type": "favorite_item_id", "media_content_id": "FV:sample/1"]
        await #expect(throws: FlightDayCommandError.self) { try await client.control(domain: "media_player", service: "play_media", entityID: "media_player.bedroom_speaker", data: data) }
        _ = try await client.command(["type": "flightday/media/browse", "entity_id": "media_player.bedroom_speaker"])
        _ = try await client.control(domain: "media_player", service: "play_media", entityID: "media_player.bedroom_speaker", data: data)
        #expect(await wire.calls.last?["type"].string == "flightday/control")
        let other = FlightDayV3Client(V3Fixture.connection, wire: try RecordedV3Wire())
        await #expect(throws: FlightDayCommandError.self) { try await other.control(domain: "media_player", service: "play_media", entityID: "media_player.bedroom_speaker", data: data) }
    }
    @Test func roomsRequireVacuumRoleAndNoAdapterStaysEmpty() async throws {
        let empty = try V3Fixture.read("control-reads")["rooms-no-adapter"]
        let wire = try RecordedV3Wire(reads: ["flightday/vacuum/rooms": empty]), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": "flightday/vacuum/rooms", "entity_id": "vacuum.other"]) }
        let result = try await client.command(["type": "flightday/vacuum/rooms", "entity_id": "vacuum.robot"])
        #expect(result["adapter"].isNull && result["rooms"].array.isEmpty)
        await #expect(throws: FlightDayCommandError.self) { try await client.control(domain: "vacuum", service: "clean_rooms", entityID: "vacuum.robot", data: ["rooms": ["16"]]) }
    }
    @Test func pairedRoomCleaningRemainsDisabledAndRawVendorCommandsNeverPass() async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        _ = try await client.command(["type": "flightday/vacuum/rooms", "entity_id": "vacuum.robot"])
        await #expect(throws: FlightDayCommandError.self) { try await client.control(domain: "vacuum", service: "clean_rooms", entityID: "vacuum.robot", data: ["rooms": ["16"]]) }
        await #expect(throws: FlightDayCommandError.self) { try await client.control(domain: "vacuum", service: "send_command", entityID: "vacuum.robot", data: ["command": "app_segment_clean"]) }
        #expect(await wire.calls.allSatisfy { $0["type"].string != "flightday/control" })
    }
    @Test func climateOffCannotBeChangedAutomaticallyAndScreenWritesAreRateLimited() async throws {
        let off: JSONValue = [["entity_id": "climate.hallway", "state": "off", "attributes": [:]]]
        let wire = try RecordedV3Wire(reads: ["get_states": off]), clock = V3TestClock()
        let client = FlightDayV3Client(V3Fixture.connection, wire: wire, now: { clock.now })
        _ = try await client.command(["type": "get_states"])
        await #expect(throws: FlightDayCommandError.self) { try await client.control(domain: "climate", service: "set_hvac_mode", entityID: "climate.hallway", data: ["hvac_mode": "heat", "personTap": true]) }
        _ = try await client.personControl(domain: "climate", service: "set_hvac_mode", entityID: "climate.hallway", data: ["hvac_mode": "heat"])
        await #expect(throws: FlightDayCommandError.self) { try await client.personControl(domain: "climate", service: "set_temperature", entityID: "climate.hallway", data: ["temperature": 70]) }
        clock.advance(5)
        _ = try await client.personControl(domain: "climate", service: "set_hvac_mode", entityID: "climate.hallway", data: ["hvac_mode": "off"])
        let writes = await wire.calls.filter { $0["type"].string == "flightday/control" }
        #expect(writes.count == 2 && writes.allSatisfy { $0["screen_id"].isNull && $0["data"]["personTap"].isNull })
    }
    @Test func entityMetadataRefusesBeforeAnyControlOrRegistryRead() async throws {
        let model = try EntityModelRecording.model("room_screen")
        let wire = try RecordedV3Wire(control: "house", model: model)
        let client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        do { _ = try await client.control(domain: "scene", service: "turn_on", entityID: "scene.demo_evening", data: [:]); Issue.record("Opaque scene was allowed") }
        catch let error as FlightDayCommandError { #expect(error.reason == "scene_opaque" && error.errorDescription == "Run this scene from Home Assistant") }
        let calls = await wire.calls
        #expect(calls.allSatisfy { $0["type"].string != "flightday/control" && !($0["type"].string ?? "").contains("registry") })
    }
    @Test func pairedSettingsUseActionAndStripClaimedIdentity() async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        _ = try await client.action("set", data: ["key": "time_format", "value": "both", "by": "forged", "screen_id": "forged"])
        let command = try #require(await wire.calls.last)
        #expect(command["type"].string == "flightday/action")
        #expect(command["data"]["key"].string == "time_format")
        #expect(command["data"]["by"].isNull && command["data"]["screen_id"].isNull && command["screen_id"].isNull)
    }
    @Test(arguments: ["user", "admin"])
    func peopleActionsAlsoUseIntegration(_ principal: String) async throws {
        let wire = try RecordedV3Wire(principal: principal)
        let person = HAConnection(baseURL: V3Fixture.connection.baseURL, token: "sample-6", mode: .v3)
        let client = FlightDayV3Client(person, wire: wire)
        _ = try await client.action("snooze", data: ["by": "user-supplied"])
        let last = try #require(await wire.calls.last)
        #expect(last["type"].string == "flightday/action" && last["data"]["by"].isNull)
    }
    @Test(arguments: ["sleep_mode", "problem", "screen_someone_else_alarm", "private_setting"])
    func pairedSetKeysFailClosed(_ key: String) async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        await #expect(throws: FlightDayCommandError.self) { try await client.action("set", data: ["key": .string(key), "value": true]) }
        #expect(await wire.calls.allSatisfy { $0["type"].string != "flightday/action" })
    }
    @Test func ownScreenKeysAreAllowedWithoutAnIdentityArgument() async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        _ = try await client.action("set", data: ["key": "screen_scr_sample_alarm", "value": false])
        #expect(await wire.calls.last?["screen_id"].isNull == true)
    }
    @Test func houseMediaStopUsesProjectedControlProxy() async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        _ = try await client.control(domain: "media_player", service: "media_stop", entityID: "media_player.bedroom_speaker", data: [:])
        let last = try #require(await wire.calls.last)
        #expect(last["type"].string == "flightday/control")
        #expect(last["service"].string == "media_stop")
    }
    @Test func pairedControlUsesProxyAndStripsColor() async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        _ = try await client.control(domain: "light", service: "turn_on", entityID: "light.kitchen", data: ["brightness": 128, "color_temp_kelvin": 6500, "rgb_color": [0, 0, 255], "by": "forged"])
        let last = try #require(await wire.calls.last)
        #expect(last["type"].string == "flightday/control")
        #expect(last["target"]["entity_id"].string == "light.kitchen")
        #expect(last["data"]["color_temp_kelvin"].isNull && last["data"]["rgb_color"].isNull && last["data"]["by"].isNull)
        #expect(last["data"]["brightness_pct"].double != nil)
    }
    @Test func noControlScopeAndArbitraryScriptsAreDenied() async throws {
        let wire = try RecordedV3Wire(control: "none"), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        await #expect(throws: FlightDayCommandError.self) { try await client.control(domain: "light", service: "toggle", entityID: "light.kitchen", data: [:]) }
        await #expect(throws: FlightDayCommandError.self) { try await client.send("services/script/restart_house", method: "POST", body: [:]) }
        #expect(await wire.calls.allSatisfy { !["call_service", "flightday/control"].contains($0["type"].string ?? "") })
    }
    @Test(arguments: ["subscribe_events", "subscribe_trigger", "call_service", "auth/long_lived_access_token"])
    func pairedNeverForwardsRawCommands(_ type: String) async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": .string(type), "event_type": "flightday"]) }
        #expect(await wire.calls.allSatisfy { $0["type"].string != type })
    }
    @Test func legacyHelperWritesResolveThroughRenamedEntityKeys() async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        _ = try await client.send("services/input_datetime/set_datetime", method: "POST", body: ["entity_id": "input_datetime.launch_time_monday", "time": "07:30:00"])
        let last = try #require(await wire.calls.last)
        #expect(last["action"].string == "set")
        #expect(last["data"]["key"].string == "wake_mon" && last["data"]["value"].string == "07:30:00")
        let model = try V3Fixture.read("model"), states = try V3Fixture.read("states").array.compactMap(HAEntity.init(json:))
        let projected = FlightDayKeys.projected(states, model: model)
        #expect(projected.first { $0.id == "input_select.time_format" }?.state == "both")
        #expect(projected.first { $0.id == "input_datetime.launch_time_monday" }?.state == "07:00:00")
        #expect(model["entities"]["wake_mon"].string == "time.renamed_monday")
    }
    @Test func upAndAdvanceAreActionsWithNoByAndNoVolumeRamp() async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        _ = try await client.send("services/script/turn_on", method: "POST", body: ["entity_id": "script.launch_alarm_advance", "variables": ["minutes": 1, "by": "forged"]])
        _ = try await client.send("services/script/turn_on", method: "POST", body: ["entity_id": "script.launch_alarm_up", "variables": ["by": "forged"]])
        let writes = await wire.calls.filter { $0["type"].string == "flightday/action" }
        #expect(writes.map { $0["action"].string } == ["advance", "up"])
        #expect(writes.allSatisfy { $0["data"]["by"].isNull })
        #expect(await wire.calls.allSatisfy { $0["service"].string != "volume_set" })
    }
    @Test func minClientLevelIsReadOnlyInsteadOfDowngrading() async throws {
        let wire = try RecordedV3Wire(minimum: .number(3)), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        #expect(try await client.info().readOnly)
        _ = try await client.currentModel()
        await #expect(throws: FlightDayCommandError.self) { try await client.action("up") }
    }
    @Test func screenPrefsAndHeartbeatOmitOwnID() async throws {
        let wire = try RecordedV3Wire(), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        _ = try await client.command(["type": "flightday/screen/prefs/set", "screen_id": "scr_sample", "prefs": ["theme": "console"]])
        _ = try await client.command(["type": "flightday/screen/heartbeat", "screen_id": "forged", "contract": 2, "state": "night", "app_version": "2.0"])
        let commands = await wire.calls.filter { $0["type"].string != "flightday/info" }
        #expect(commands.allSatisfy { $0["screen_id"].isNull })
        #expect(commands.last?["contract"].int == 3)
        await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": "flightday/screen/prefs/set", "screen_id": "scr_other", "prefs": [:]]) }
        await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": "flightday/screen/prefs/set", "prefs": ["long": .string(String(repeating: "a", count: 16_385))]]) }
    }
    @Test func eventSequenceDedupSurvivesReplayAndSeparatesAlarms() throws {
        var order = FlightDayEventOrder()
        let event = try V3Fixture.read("messages")[2]["event"]["event"]
        let first = order.accept(event), replay = order.accept(event)
        #expect(first); #expect(!replay)
        var older = event.object; older["seq"] = 8
        let stale = order.accept(.object(older)); #expect(!stale)
        older["alarm_id"] = "2026-11-17T07:00"
        let anotherAlarm = order.accept(.object(older)); #expect(anotherAlarm)
        older["seq"] = .null
        let missingSequence = order.accept(.object(older)); #expect(!missingSequence)
    }
    @Test func recordedSubscriptionRecoversSnoozeAndDedupsMirrors() async throws {
        let wire = try RecordedV3Wire(messages: V3Fixture.read("messages").array), client = FlightDayV3Client(V3Fixture.connection, wire: wire)
        let stream = try await client.events()
        let walls = try await withThrowingTaskGroup(of: [WallEvent].self) { group in
            group.addTask {
                var result: [WallEvent] = []
                for try await event in stream { if case .wall(let wall) = event { result.append(wall); if result.count == 2 { return result } } }
                return result
            }
            group.addTask { try await Task.sleep(for: .seconds(2)); throw HAError.protocolError("Fixture stream timed out") }
            defer { group.cancelAll() }
            return try await group.next()!
        }
        await wire.close()
        #expect(walls.map(\.sequence) == [9, 11])
        #expect(walls.first?.action == .snooze(until: ISO.parse("2026-11-16T07:11:00-05:00")!))
        #expect(walls.last?.action == .up && walls.first?.crew == "Sam and Riley")
        let types = await wire.calls.compactMap { $0["type"].string }
        #expect(types.contains("flightday/subscribe") && types.contains("subscribe_entities") && !types.contains("subscribe_events"))
    }
    @Test func onlyUnknownCommandCanSelectTierOneAndPairedScreensCannotDowngrade() async throws {
        let wire = try RecordedV3Wire(infoError: "unknown_command")
        let pool = FlightDayClients(wireFactory: { _ in wire })
        let person = HAConnection(baseURL: V3Fixture.connection.baseURL, token: "fixture", mode: .automatic)
        #if FLIGHTDAY_HOUSE
        let backend = try await pool.client(person)
        let metadata = try await backend.info()
        #expect(backend.contract == 2 && metadata.readOnly)
        #else
        await #expect(throws: FlightDayCommandError.self) { try await pool.client(person) }
        #endif
        let paired = HAConnection(baseURL: person.baseURL, token: "paired", mode: .automatic, pairedScreen: true)
        await #expect(throws: FlightDayCommandError.self) { try await pool.client(paired) }
    }
    @Test(arguments: ["unauthorized", "policy_denied", "invalid"])
    func discoveryErrorsNeverBecomeLegacy(_ code: String) async throws {
        let wire = try RecordedV3Wire(infoError: code), pool = FlightDayClients(wireFactory: { _ in wire })
        await #expect(throws: FlightDayCommandError.self) { try await pool.client(V3Fixture.connection) }
        #expect(await wire.closed)
    }
    @Test func demoSelectionDoesNotUseTheWireFactory() async throws {
        let wire = try RecordedV3Wire(), pool = FlightDayClients(wireFactory: { _ in wire })
        let backend = try await pool.client(DemoHouse.connection)
        #expect(backend is DemoFlightDayClient && backend.contract == 3)
        #expect(await wire.calls.isEmpty)
    }
    @Test func historyUsesLocalClockAndPersonNames() throws {
        let row = try V3Fixture.read("history")[0], model = try V3Fixture.read("model")
        let morning = try #require(WakeMorning(flightDay: row, model: model))
        #expect(morning.crew == "Sam" && morning.snoozes == 1)
        #expect(morning.liftoff == ClockPreferences.time(ISO.parse("2026-11-16T07:12:00-05:00")!))
        #expect(row["bedtime_target"].isNull)
    }
}

private final class V3TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_000)
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value.addTimeInterval(seconds) } }
}
