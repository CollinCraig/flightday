import Foundation
import Testing
@testable import FlightDayCore

/// Home brain bd29625 retains the unchanged lists/entity_info examples from d6e6e0a.
/// The surrounding model/config and raw HA input are test scaffolding, not live-house captures.
enum EntityModelRecording {
    static func fragments() throws -> JSONValue {
        let url = try #require(Bundle.module.url(forResource: "entity-info-examples", withExtension: "json", subdirectory: "Fixtures/ha-v3"))
        return try JSONValue.parse(Data(contentsOf: url))
    }
    static func model(_ shape: String) throws -> JSONValue {
        let url = try #require(Bundle.module.url(forResource: "model", withExtension: "json", subdirectory: "Fixtures/ha-v3"))
        var value = try JSONValue.parse(Data(contentsOf: url)).object
        let fragment = try fragments()[shape]
        value["lists"] = fragment["lists"]; value["entity_info"] = fragment["entity_info"]
        var config = try JSONValue.parse(JSONEncoder().encode(Roles.empty)).object
        config["rooms"] = [["area": "demo_room", "kind": "living"]]
        config["screens"] = [["id": "scr_sample", "name": "Sample TV", "kind": "tv", "platform": "tvos", "area": "demo_room", "night": "dim", "alarm": true, "control": .string(shape == "control_none_screen" ? "none" : "room"), "wakes_person": .null, "legacy_id": .null, "tv": .null]]
        var roles = config["roles"]!.object
        roles["weather"] = ["weather.demo", "open_meteo"]
        config["roles"] = .object(roles)
        value["config"] = .object(config)
        value["people"] = [:]; value["rooms"] = ["demo_room": ["name": "Demo room", "kind": "living"]]
        return .object(value)
    }
    static func states() throws -> [HAEntity] {
        let full = try fragments()["person"]["entity_info"].object
        var result = full.keys.sorted().map { id in HAEntity(entityID: id, state: id.hasPrefix("weather.") ? "sunny" : "on", attributes: ["friendly_name": "Stale HA name"]) }
        // HA's residual state visibility must never expand a screen's projected UI.
        result.append(HAEntity(entityID: "sensor.unlisted", state: "42"))
        result.append(HAEntity(entityID: "media_player.bedroom_speaker", state: "playing"))
        return result
    }
    static func h6e() throws -> JSONValue {
        let url = try #require(Bundle.module.url(forResource: "entity-info-h6e", withExtension: "json", subdirectory: "Fixtures/ha-v3"))
        return try JSONValue.parse(Data(contentsOf: url))
    }
    static func moduleModel(_ step: JSONValue, module: String) throws -> JSONValue {
        var value = try model("control_none_screen").object
        var config = value["config"]!.object, modules = config["modules"]!.object
        for key in ["comfort_schedule", "smart_comfort", "room_sensors", "cameras", "vacuum"] { modules[key] = false }
        modules[module] = step["enabled"]; config["modules"] = .object(modules)
        var roles = config["roles"]!.object
        roles.merge(step["roles"].object) { _, new in new }
        config["roles"] = .object(roles)
        value["config"] = .object(config); value["entity_info"] = step["entity_info"]
        value["integrations"] = step["integrations"]; value["revision"] = step["revision"]
        return .object(value)
    }
    static func moduleRawStates() throws -> [HAEntity] {
        let fixture = try h6e()
        var result = Dictionary(try states().map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        var ids = fixture["core_entities"].array.compactMap(\.string)
        ids += fixture["module_cases"].array.flatMap { $0["gated_entities"].array.compactMap(\.string) }
        ids += Array(fixture["bedroom_entities"].object.keys)
        ids += fixture["action_only_entities"].array.compactMap(\.string)
        for id in ids { result[id] = HAEntity(entityID: id, state: "on") }
        return result.values.sorted { $0.id < $1.id }
    }
    static func connection(_ principal: String = "screen") -> HAConnection {
        HAConnection(baseURL: URL(string: "https://fixture.invalid")!, token: "sample-6", mode: .v3, pairedScreen: principal == "screen")
    }
    static func allowed(_ message: JSONValue) -> Bool {
        let type = message["type"].string ?? ""
        return type == "auth" || type.hasPrefix("flightday/") || type == "get_states"
            || type == "subscribe_entities"
            || (type == "subscribe_events" && message["event_type"].string == "state_changed")
    }
    static func assertAllowed(_ messages: [JSONValue]) {
        for message in messages { #expect(allowed(message), "Disallowed paired-screen command: \(message["type"])") }
    }
}
private actor QuarantineRecordingWire: FlightDayWire {
    private(set) var messages: [JSONValue] = []
    private var model: JSONValue
    private let principal: String
    private let controlError: FlightDayCommandError?
    private let rawStates: [HAEntity]
    private var subscribers: [String: AsyncThrowingStream<JSONValue, Error>.Continuation] = [:]
    private var pendingModelEvents: [JSONValue] = []
    init(_ shape: String = "room_screen", principal: String = "screen", model: JSONValue? = nil, controlError: FlightDayCommandError? = nil, rawStates: [HAEntity]? = nil) throws {
        self.model = try model ?? EntityModelRecording.model(shape)
        self.principal = principal; self.controlError = controlError
        self.rawStates = try rawStates ?? EntityModelRecording.states()
    }
    func pushModel(_ value: JSONValue) {
        model = value
        let event: JSONValue = ["kind": "model", "model": value]
        if let subscriber = subscribers["flightday/subscribe"] { subscriber.yield(event) }
        else { pendingModelEvents.append(event) }
    }
    func command(_ payload: JSONValue) async throws -> JSONValue {
        messages.append(payload)
        let type = payload["type"].string ?? ""
        if type == "flightday/info" { return ["contract": 3, "principal": .string(principal), "screen_id": "scr_sample", "min_client": ["apple": "0"]] }
        if type == "flightday/model" { return model }
        if type == "get_states" { return FlightDayV3Client.wireStates(rawStates) }
        if type == "flightday/control", let controlError { throw controlError }
        return [:]
    }
    func subscribe(_ payload: JSONValue) async throws -> AsyncThrowingStream<JSONValue, Error> {
        messages.append(payload)
        let pair = AsyncThrowingStream<JSONValue, Error>.makeStream()
        let type = payload["type"].string ?? ""
        subscribers[type] = pair.continuation
        if type == "flightday/subscribe" {
            pendingModelEvents.forEach { pair.continuation.yield($0) }; pendingModelEvents = []
        }
        return pair.stream
    }
    func close() { let all = Array(subscribers.values); subscribers = [:]; all.forEach { $0.finish() } }
}
private actor QuarantineRESTSpy {
    private(set) var paths: [String] = []
    func request(_ path: String, _ method: String, _ body: JSONValue?) -> Data { paths.append(path); return Data("[]".utf8) }
}

@Suite struct ScreenQuarantineTests {
    @Test(arguments: ["room_screen", "control_none_screen"])
    func scriptedDayHasNoNativeServiceEscape(_ shape: String) async throws {
        let wire = try QuarantineRecordingWire(shape), rest = QuarantineRESTSpy()
        let client = FlightDayV3Client(EntityModelRecording.connection(), wire: wire, rest: { path, method, body in await rest.request(path, method, body) })
        _ = try await client.command(["type": "get_states"])
        let actions: [(String, JSONValue)] = [
            ("goodnight", [:]), ("test_alarm", ["seconds": 60]), ("snooze", [:]), ("up", [:]), ("scrub", [:]),
            ("advance", ["minutes": 1]), ("back_to_bed", [:]), ("wake_now", [:]),
            ("comfort_resume", [:]), ("comfort_fresh_air_start", [:]), ("comfort_fresh_air_end", [:]),
            ("comfort_keep_open", ["minutes": 60]), ("comfort_dismiss", ["kind": "not_today"]),
            ("comfort_plan_skip", [:]), ("house_check_dismiss", ["fid": "ordinary", "days": 7]),
            ("house_check_dismiss", ["fid": "backup", "days": 30])]
        for (name, data) in actions {
            do { _ = try await client.action(name, data: data) }
            catch { Issue.record("Gesture was not transported: \(name)") }
        }
        for (domain, service, id) in [("light", "toggle", "light.demo_lamp"), ("scene", "turn_on", "scene.demo_evening"), ("media_player", "media_pause", "media_player.bedroom_speaker")] {
            _ = try? await client.control(domain: domain, service: service, entityID: id, data: [:])
        }
        for type in ["config/entity_registry/list", "config/device_registry/list", "config/area_registry/list", "config/scene/list"] {
            await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": .string(type)]) }
        }
        _ = try? await client.send("services/script/turn_on", method: "POST", body: ["entity_id": "script.unapproved"])
        _ = try? await client.send("services/flightday/unregister_integration", method: "POST", body: ["id": "sample"])
        let forbidden: [JSONValue] = [["type": "call_service", "domain": "script", "service": "turn_on"], ["type": "get_config"], ["type": "camera/stream"], ["type": "weather/subscribe_forecast"], ["type": "subscribe_events"], ["type": "subscribe_events", "event_type": "*"]]
        for payload in forbidden { await #expect(throws: FlightDayCommandError.self) { try await client.command(payload) } }
        let sent = await wire.messages
        EntityModelRecording.assertAllowed(sent)
        #expect(await rest.paths.allSatisfy { !$0.contains("services/") })
        #expect(sent.filter { $0["action"].string == "house_check_dismiss" }.count == 2)
    }
    @Test func auditAllowsOnlyStateChangedBusSubscription() {
        #expect(EntityModelRecording.allowed(["type": "subscribe_events", "event_type": "state_changed"]))
        #expect(!EntityModelRecording.allowed(["type": "subscribe_events"]))
        #expect(!EntityModelRecording.allowed(["type": "subscribe_events", "event_type": "flightday"]))
        #expect(!EntityModelRecording.allowed(["type": "weather/subscribe_forecast"]))
        #expect(!EntityModelRecording.allowed(["type": "config/entity_registry/list"]))
    }
    @Test func hintCopyPreservesReasonVocabulary() throws {
        var raw = try EntityModelRecording.model("room_screen").object
        for reason in ["scene_opaque", "group_member_out_of_scope", "domain", "hidden", "display_only", "unknown_future_reason"] {
            var infos = raw["entity_info"]!.object
            var scene = infos["scene.demo_evening"]!.object; scene["reason"] = .string(reason)
            infos["scene.demo_evening"] = .object(scene); raw["entity_info"] = .object(infos)
            let model = FlightDayModel(.object(raw))
            #expect(!model.canControlEntity("scene.demo_evening", pairedScreen: true))
            let expected = reason == "scene_opaque" ? "Run this scene from Home Assistant" : "View only on this screen"
            #expect(model.controlExplanation("scene.demo_evening") == expected)
        }
    }
    @Test func projectedSceneDenialSendsNoControl() async throws {
        let wire = try QuarantineRecordingWire(), client = FlightDayV3Client(EntityModelRecording.connection(), wire: wire)
        await #expect(throws: FlightDayCommandError.self) { try await client.control(domain: "scene", service: "turn_on", entityID: "scene.demo_evening", data: [:]) }
        #expect(await wire.messages.allSatisfy { $0["type"].string != "flightday/control" })
    }
    @Test(arguments: ["user", "admin"])
    func peopleUseFullProjectionAndCanRunOpaqueScene(_ principal: String) async throws {
        let wire = try QuarantineRecordingWire("person", principal: principal)
        let client = FlightDayV3Client(EntityModelRecording.connection(principal), wire: wire)
        let model = FlightDayModel(try await client.currentModel())
        #expect(model.entityInfo.values.allSatisfy { $0.controllable })
        #expect(model.entityInfo["scene.demo_evening"]?.sceneOpaque == true)
        #expect(model.entityInfo["light.other_demo"] != nil)
        _ = try await client.control(domain: "scene", service: "turn_on", entityID: "scene.demo_evening", data: [:])
        #expect(await wire.messages.filter { $0["type"].string == "call_service" }.count == 1)
    }
    @Test(arguments: ["screen", "user", "admin"])
    func setupRegistryReadsCannotRunUnderScreenToken(_ principal: String) async throws {
        let wire = try QuarantineRecordingWire(principal: principal)
        let client = FlightDayV3Client(EntityModelRecording.connection(principal), wire: wire)
        let reads = ["config/entity_registry/list", "config/device_registry/list", "config/area_registry/list"]
        for type in reads {
            if principal == "screen" {
                await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": .string(type)]) }
            } else { _ = try await client.command(["type": .string(type)]) }
        }
        let sent = await wire.messages
        #expect(sent.filter { reads.contains($0["type"].string ?? "") }.count == (principal == "screen" ? 0 : 3))
        if principal == "screen" { EntityModelRecording.assertAllowed(sent) }
    }
    @Test func discoveredScreenPrincipalAlsoBlocksRegistriesWithoutPairedFlag() async throws {
        let wire = try QuarantineRecordingWire(principal: "screen")
        let client = FlightDayV3Client(EntityModelRecording.connection("user"), wire: wire)
        for type in ["config/entity_registry/list", "config/device_registry/list", "config/area_registry/list", "config/scene/list"] {
            await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": .string(type)]) }
        }
        EntityModelRecording.assertAllowed(await wire.messages)
    }
    @Test func pairedFlagCannotBeReclassifiedAsPersonForRegistryDiscovery() async throws {
        let wire = try QuarantineRecordingWire(principal: "user")
        let client = FlightDayV3Client(EntityModelRecording.connection(), wire: wire)
        await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": "config/entity_registry/list"]) }
        #expect(await wire.messages.allSatisfy { $0["type"].string == "flightday/info" })
        let legacy = LegacyV2Client(EntityModelRecording.connection())
        await #expect(throws: FlightDayCommandError.self) { try await legacy.command(["type": "config/entity_registry/list"]) }
    }
    @Test @MainActor func pairedSetupUsesModelAndNeverRegistryDiscovery() async throws {
        let wire = try QuarantineRecordingWire(), client = FlightDayV3Client(EntityModelRecording.connection(), wire: wire)
        let defaults = try #require(UserDefaults(suiteName: "paired-entity-info-test-" + UUID().uuidString))
        let flow = FlightDayOnboarding(device: .tv, defaults: defaults)
        await flow.connect(client, clientID: "fixture-client", pairedScreen: true)
        #expect(flow.installed)
        EntityModelRecording.assertAllowed(await wire.messages)
    }
    @Test func nullAdapterAndAreaAreNotGuessed() throws {
        var raw = try EntityModelRecording.model("room_screen").object
        var infos = raw["entity_info"]!.object
        var lamp = infos["light.demo_lamp"]!.object; lamp["platform"] = .null; lamp["area_id"] = .null
        infos["light.demo_lamp"] = .object(lamp); raw["entity_info"] = .object(infos)
        let model = FlightDayModel(.object(raw))
        #expect(model.entityInfo["light.demo_lamp"]?.platform == nil)
        #expect(model.entityInfo["light.demo_lamp"]?.areaID == nil)
        #expect(model.entityRegistry.platform("light.demo_lamp").isEmpty)
        #expect(model.entityRegistry.area(of: "light.demo_lamp") == nil)
        #expect(model.entityRegistry.areas.keys.sorted() == ["demo_room"])
    }
    @Test(arguments: ["room_screen", "control_none_screen"])
    func rawStatesCannotExpandScreenProjection(_ shape: String) async throws {
        let wire = try QuarantineRecordingWire(shape), rest = QuarantineRESTSpy()
        let client = FlightDayV3Client(EntityModelRecording.connection(), wire: wire, rest: { path, method, body in await rest.request(path, method, body) })
        let raw = try await client.currentModel(), model = FlightDayModel(raw)
        let values = try await client.command(["type": "get_states"]).array.compactMap(HAEntity.init(json:))
        let mappedSettings = Set(model.raw["entities"].object.values.compactMap(\.string))
        let derivedAliases = Set(model.raw["entities"].object.keys.compactMap { FlightDayKeys.legacy[$0] })
        let launchAliases: Set<String> = ["input_select.launch_state", "input_datetime.launch_at", "input_datetime.launch_up_at", "input_datetime.launch_count_at", "input_text.launch_context", "input_boolean.back_to_bed"]
        #expect(values.allSatisfy { model.entityInfo[$0.id] != nil || mappedSettings.contains($0.id) || derivedAliases.contains($0.id) || launchAliases.contains($0.id) })
        #expect(model.displayEntities(values, pairedScreen: true).allSatisfy { model.entityInfo[$0.id] != nil })
        #expect(!values.contains { $0.id == "light.other_demo" || $0.id == "media_player.bedroom_speaker" || $0.id == "sensor.unlisted" })
        #expect(model.entityInfo["climate.hallway"] == nil)
        #expect(!model.canControlEntity("climate.hallway", pairedScreen: true))
        if shape == "control_none_screen" { #expect(raw["lists"].object.values.allSatisfy { $0.array.isEmpty }) }
        await #expect(throws: FlightDayCommandError.self) { try await client.send("states/sensor.unlisted", method: "GET", body: nil) }
        #expect(await rest.paths.isEmpty)
        EntityModelRecording.assertAllowed(await wire.messages)
    }
    @Test func missingEntityInfoNeverTriggersFallbackOrExpandsScope() async throws {
        var raw = try EntityModelRecording.model("room_screen").object; raw["entity_info"] = nil
        let wire = try QuarantineRecordingWire(model: .object(raw)), client = FlightDayV3Client(EntityModelRecording.connection(), wire: wire)
        let model = FlightDayModel(try await client.currentModel())
        #expect(!model.canControlEntity("light.demo_lamp", pairedScreen: true))
        #expect(model.displayEntities(try EntityModelRecording.states(), pairedScreen: true).isEmpty)
        for type in ["config/entity_registry/list", "config/device_registry/list", "config/area_registry/list", "config/scene/list"] {
            await #expect(throws: FlightDayCommandError.self) { try await client.command(["type": .string(type)]) }
        }
        EntityModelRecording.assertAllowed(await wire.messages)
    }
    @Test func modelPushReDerivesScopeNameAdapterAndControllability() async throws {
        let wire = try QuarantineRecordingWire(), client = FlightDayV3Client(EntityModelRecording.connection(), wire: wire)
        let stream = try await client.events(); var iterator = stream.makeAsyncIterator()
        while let event = try await iterator.next() { if case .snapshot = event { break } }
        var update = try EntityModelRecording.model("control_none_screen").object
        var infos = update["entity_info"]!.object
        var weather = infos["weather.demo"]!.object; weather["name"] = "Updated weather"; weather["platform"] = .null
        infos["weather.demo"] = .object(weather); update["entity_info"] = .object(infos); update["revision"] = 43
        await wire.pushModel(.object(update))
        var received = false, emptyAdapter = false
        while let event = try await iterator.next() {
            if case .registry(let registry) = event { emptyAdapter = registry.platform("weather.demo").isEmpty }
            if case .snapshot(let values) = event {
                #expect(values.first { $0.id == "weather.demo" }?.name == "Updated weather")
                #expect(!values.contains { $0.id == "light.demo_lamp" || $0.id == "light.other_demo" })
                received = true; break
            }
        }
        #expect(received && emptyAdapter)
        EntityModelRecording.assertAllowed(await wire.messages)
        await client.close()
    }
    @Test func policyChangeAfterLastModelIsSurfacedWithoutRetryOrRefusalCache() async throws {
        let failure = FlightDayCommandError("policy_denied", reason: "hidden")
        let wire = try QuarantineRecordingWire(controlError: failure)
        let client = FlightDayV3Client(EntityModelRecording.connection(), wire: wire)
        // Simulate policy changing after the last delivered model. No retry or cached override follows.
        for attempt in 1...2 {
            do { _ = try await client.control(domain: "light", service: "toggle", entityID: "light.demo_lamp", data: [:]); Issue.record("Expected server denial") }
            catch let error as FlightDayCommandError { #expect(error.code == "policy_denied" && error.reason == "hidden") }
            #expect(await wire.messages.filter { $0["type"].string == "flightday/control" }.count == attempt)
        }
        let model = FlightDayModel(try await client.currentModel())
        #expect(model.canControlEntity("light.demo_lamp", pairedScreen: true))
        EntityModelRecording.assertAllowed(await wire.messages)
    }
    @Test(arguments: ["comfort_schedule", "smart_comfort", "room_sensors", "cameras", "vacuum"])
    func moduleOffOnOffPushesAddThenRemoveDisplayOnlyTiles(_ module: String) async throws {
        let fixture = try EntityModelRecording.h6e()
        let record = try #require(fixture["module_cases"].array.first { $0["module"].string == module })
        let steps = record["steps"].array
        #expect(steps.count == 3 && steps.map { $0["enabled"].bool } == [false, true, false])
        let first = try EntityModelRecording.moduleModel(steps[0], module: module)
        let wire = try QuarantineRecordingWire(model: first, rawStates: EntityModelRecording.moduleRawStates())
        let client = FlightDayV3Client(EntityModelRecording.connection(), wire: wire)
        let stream = try await client.events(); var iterator = stream.makeAsyncIterator()
        let gated = record["gated_entities"].array.compactMap(\.string)
        let core = fixture["core_entities"].array.compactMap(\.string)
        let neverDisplay = fixture["action_only_entities"].array.compactMap(\.string) + Array(fixture["bedroom_entities"].object.keys)
        for (index, step) in steps.enumerated() {
            let enabled = step["enabled"].bool == true
            if index > 0 { await wire.pushModel(try EntityModelRecording.moduleModel(step, module: module)) }
            var observedModel = false, observedSnapshot = false
            while let event = try await iterator.next() {
                if case .model(let raw) = event {
                    let model = FlightDayModel(raw)
                    #expect(raw["config"]["modules"][module].bool == enabled)
                    #expect(model.integrations.first { $0.id == module }?.enabled == enabled)
                    #expect(gated.allSatisfy { (model.entityInfo[$0] != nil) == enabled })
                    #expect(core.allSatisfy { model.entityInfo[$0]?.reason == "display_only" })
                    #expect(neverDisplay.allSatisfy { model.entityInfo[$0] == nil })
                    observedModel = true
                }
                if case .snapshot(let values) = event {
                    let visible = Set(values.map(\.id))
                    #expect(gated.allSatisfy { visible.contains($0) == enabled })
                    #expect(core.allSatisfy(visible.contains))
                    #expect(neverDisplay.allSatisfy { !visible.contains($0) })
                    observedSnapshot = true; break
                }
            }
            #expect(observedModel && observedSnapshot)
        }
        let sent = await wire.messages
        #expect(sent.filter { $0["type"].string == "get_states" }.count == 1)
        EntityModelRecording.assertAllowed(sent)
        await client.close()
    }
    @Test(arguments: [false, true])
    func bedroomAudioIsBedroomOnlyAndActionTargetsNeverAddDisplayScope(_ bedroom: Bool) throws {
        let fixture = try EntityModelRecording.h6e()
        let module = fixture["module_cases"][0]
        var raw = try EntityModelRecording.moduleModel(module["steps"][0], module: "comfort_schedule").object
        var config = raw["config"]!.object, roles = config["roles"]!.object
        var screen = config["screens"]!.array[0].object
        screen["area"] = .string(bedroom ? "bedroom" : "demo_room")
        config["screens"] = [.object(screen)]
        config["rooms"] = [["area": "demo_room", "kind": "living"], ["area": "bedroom", "kind": "bedroom"]]
        roles["bedroom"] = "bedroom"
        var info = raw["entity_info"]!.object
        if bedroom {
            roles["sleep_speaker"] = "media_player.sleep"; roles["alarm_speaker"] = "media_player.alarm"
            info.merge(fixture["bedroom_entities"].object) { _, new in new }
        }
        config["roles"] = .object(roles); raw["config"] = .object(config); raw["entity_info"] = .object(info)
        let model = FlightDayModel(.object(raw))
        let visible = Set(model.displayEntities(try EntityModelRecording.moduleRawStates(), pairedScreen: true).map(\.id))
        #expect(fixture["bedroom_entities"].object.keys.allSatisfy { visible.contains($0) == bedroom })
        #expect(fixture["action_only_entities"].array.compactMap(\.string).allSatisfy { !visible.contains($0) })
    }
    @Test(arguments: ["scene_opaque", "out_of_scope", "hidden", "domain", "group_member_out_of_scope", "rate_limited"])
    func everyNonDisplayHintEqualsRecordedControlDenial(_ reason: String) async throws {
        let fixture = try EntityModelRecording.h6e()
        let record = try #require(fixture["denial_cases"].array.first { $0["hint"]["reason"].string == reason })
        let id = try #require(record["entity_id"].string)
        let response = record["response"]
        #expect(response["success"].bool == false)
        #expect(response["error"]["code"].string == "policy_denied")
        #expect(record["hint"]["reason"] == response["error"]["reason"])
        var raw = try EntityModelRecording.model("room_screen").object
        var hints = raw["entity_info"]!.object; hints[id] = record["hint"]; raw["entity_info"] = .object(hints)
        if record["request"]["domain"].string == "climate" {
            var config = raw["config"]!.object, roles = config["roles"]!.object
            roles["thermostat"] = .string(id); config["roles"] = .object(roles); raw["config"] = .object(config)
        }
        let wire = try QuarantineRecordingWire(model: .object(raw))
        let client = FlightDayV3Client(EntityModelRecording.connection(), wire: wire)
        do {
            _ = try await client.control(domain: record["request"]["domain"].string!, service: record["request"]["service"].string!, entityID: id, data: record["request"]["data"], personTap: true)
            Issue.record("A denied hint was allowed")
        } catch let error as FlightDayCommandError {
            #expect(error.code == response["error"]["code"].string)
            #expect(error.reason == record["hint"]["reason"].string)
        }
        #expect(await wire.messages.allSatisfy { $0["type"].string != "flightday/control" })
        EntityModelRecording.assertAllowed(await wire.messages)
    }
    @Test func displayOnlyIsTheSoleHintOnlyReason() throws {
        let fixture = try EntityModelRecording.h6e(), row = fixture["hint_only_case"]
        #expect(row["hint"]["reason"].string == "display_only")
        #expect(row["response"].isNull)
        #expect(fixture["denial_cases"].array.allSatisfy { $0["hint"]["reason"].string != "display_only" })
    }

}
