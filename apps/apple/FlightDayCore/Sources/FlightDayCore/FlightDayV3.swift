import Foundation

/// Keeps the high-water mark across reconnects. Unknown actions still consume their sequence number.
public struct FlightDayEventOrder: Sendable {
    private var highest: [String: Int] = [:]
    public init() {}
    public mutating func accept(_ event: JSONValue) -> Bool {
        guard event["v"].int == 3, let seq = event["seq"].int, seq >= 0 else { return false }
        let id = event["alarm_id"].string ?? "<no-alarm>"
        guard seq > (highest[id] ?? -1) else { return false }
        highest[id] = seq
        return true
    }
}

public actor FlightDayV3Client: FlightDayClient {
    public nonisolated let contract = 3
    private let connection: HAConnection
    private let wire: any FlightDayWire
    private let rest: @Sendable (String, String, JSONValue?) async throws -> Data
    private var metadata: FlightDayInfo?
    private var model = JSONValue.null
    private var states: [String: HAEntity] = [:]
    private var order = FlightDayEventOrder()
    private var playCache = FlightDayPlayCache()
    private var roomIDs: [String: Set<String>] = [:]
    private var lastClimateWrite: Date?
    private var wakeUnauthorized = false
    private let wakeGate: WakeCallGate
    private let now: @Sendable () -> Date
    public init(_ connection: HAConnection, wire: (any FlightDayWire)? = nil, rest: (@Sendable (String, String, JSONValue?) async throws -> Data)? = nil, now: @escaping @Sendable () -> Date = { .now }, wakeGate: WakeCallGate? = nil) {
        self.now = now; self.wakeGate = wakeGate ?? WakeCallGates.shared(connection)
        self.connection = connection; self.wire = wire ?? FlightDaySocket(connection)
        self.rest = rest ?? { path, method, body in try await HAClient(connection).restSend(path, method: method, body: body) }
    }
    public func info() async throws -> FlightDayInfo {
        if let metadata { return metadata }
        let value = try await wire.command(["type": "flightday/info"])
        guard value["contract"].int == 3, let principal = value["principal"].string.flatMap(FlightDayInfo.Principal.init(rawValue:)) else { throw FlightDayCommandError("update_required") }
        guard !connection.pairedScreen || principal == .screen else { throw FlightDayCommandError("unauthorized") }
        let info = FlightDayInfo(contract: 3, principal: principal, screenID: value["screen_id"].string,
                                 readOnly: !ClientCompatibility.supports(value["min_client_level"]), version: value["version"].string)
        metadata = info
        return info
    }
    public func close() async { await wire.close() }
    public func currentModel() async throws -> JSONValue {
        if model.isNull { try acceptModel(await wire.command(["type": "flightday/model"])) }
        return model
    }
    private func acceptModel(_ value: JSONValue) throws {
        guard value["contract"].int == 3 else { throw FlightDayCommandError("update_required") }
        guard case .object = value["entities"], case .object = value["lists"],
              ["lights", "scenes", "speakers", "tvs"].allSatisfy({ key in if case .array = value["lists"][key] { return true }; return false }) else { throw FlightDayCommandError("invalid") }
        if let metadata = value.object["entity_info"] {
            guard case .object = metadata else { throw FlightDayCommandError("invalid") }
        }
        _ = try V3RolesSource(model: value) // Fail closed on malformed/missing config; never replace Roles with invented defaults.
        if let old = model["revision"].int, let new = value["revision"].int, new < old { return }
        if WakeControlAccess.screenAlarm(info: metadata, model: model) != WakeControlAccess.screenAlarm(info: metadata, model: value) { wakeUnauthorized = false }
        model = value
    }
    private func writable() async throws -> FlightDayInfo {
        let info = try await info()
        guard !info.readOnly else { throw FlightDayCommandError("update_required") }
        #if DEBUG
        guard connection.baseURL.host == "demo.invalid" || ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1" else { throw HAError.protocolError("Read-only capture") }
        #endif
        return info
    }
    public func action(_ name: String, data: JSONValue = [:]) async throws -> JSONValue {
        let info = try await writable()
        let allowed = ["goodnight", "snooze", "up", "scrub", "advance", "back_to_bed", "wake_now", "set_override", "test_alarm", "set", "comfort_resume", "comfort_fresh_air_start", "comfort_fresh_air_end", "comfort_keep_open", "comfort_dismiss", "comfort_plan_skip", "house_check_dismiss", "wake_delay", "wake_cancel"]
        guard allowed.contains(name) else { throw FlightDayCommandError("invalid") }
        var clean = data.object
        clean["by"] = nil; clean["screen_id"] = nil; clean["client_id"] = nil
        if name == "wake_delay" || name == "wake_cancel" {
            let model = try await currentModel()
            guard !wakeUnauthorized, WakeControlAccess.controlsVisible(info: info, model: model) else { throw FlightDayCommandError("unauthorized") }
            let payload = JSONValue.object(clean)
            try WakeV3Request.validate(name, data: payload)
            do {
                let result = try await wakeGate.perform(consumesRateLimit: payload["dry_run"].bool != true, isRateLimited: { (value: JSONValue) in value["code"].string == "rate_limited" }) { [wire] in
                    try await wire.command(["type": "flightday/action", "action": .string(name), "data": payload])
                }
                if result["code"].string == "unauthorized" { wakeUnauthorized = true }
                return result
            } catch {
                if (error as? FlightDayCommandError)?.code == "unauthorized" { wakeUnauthorized = true }
                throw error
            }
        }
        if name.hasPrefix("comfort_") || name == "house_check_dismiss" {
            func integer(_ value: JSONValue?, range: ClosedRange<Int>) -> Bool {
                guard case .number(let number) = value, number.isFinite, number.rounded() == number else { return false }
                return number >= Double(range.lowerBound) && number <= Double(range.upperBound)
            }
            switch name {
            case "comfort_keep_open":
                guard Set(clean.keys).isSubset(of: ["minutes"]) else { throw FlightDayCommandError("invalid") }
                if clean["minutes"] == nil { clean["minutes"] = 60 }
                guard integer(clean["minutes"], range: 1...240) else { throw FlightDayCommandError("invalid") }
            case "comfort_dismiss":
                guard Set(clean.keys) == ["kind"], let kind = clean["kind"]?.string,
                      ["not_today", "just_off", "keep_off", "leave_it"].contains(kind) else { throw FlightDayCommandError("invalid") }
            case "house_check_dismiss":
                guard Set(clean.keys) == ["fid", "days"], let fid = clean["fid"]?.string,
                      (1...64).contains(fid.utf8.count), fid.range(of: "^[A-Za-z0-9_.:-]+$", options: .regularExpression) != nil,
                      integer(clean["days"], range: 1...30) else { throw FlightDayCommandError("invalid") }
            default:
                guard clean.isEmpty else { throw FlightDayCommandError("invalid") }
            }
        }
        if name == "set", info.principal == .screen {
            guard let key = clean["key"]?.string, Self.screenCanSet(key, screenID: info.screenID) else { throw FlightDayCommandError("policy_denied") }
        }
        // The explicit test target list is a requested target, never a claim about the caller's identity.
        return try await wire.command(["type": "flightday/action", "action": .string(name), "data": .object(clean)])
    }
    public static func screenCanSet(_ key: String, screenID: String?) -> Bool {
        if ["alarm_enabled", "sleep_sound", "sleep_timer", "sleep_volume", "alarm_max_volume", "briefing_hours", "time_format", "comfort_schedule", "temp_night", "temp_wake", "temp_day", "day_starts"].contains(key) { return true }
        if let screenID, ["screen_\(screenID)_night", "screen_\(screenID)_alarm"].contains(key) { return true }
        return HAClient.weekdays.contains { day in ["wake_", "alarm_", "bedtime_", "up_by_", "crew_"].contains { key == $0 + day.prefix(3) } }
    }
    public func personControl(domain: String, service: String, entityID: String, data: JSONValue) async throws -> JSONValue {
        try await control(domain: domain, service: service, entityID: entityID, data: data, personTap: true)
    }
    public func control(domain: String, service: String, entityID: String, data: JSONValue, personTap: Bool = false) async throws -> JSONValue {
        let info = try await writable()
        let model = try await currentModel()
        let config = try V3RolesSource(model: model).config
        guard !config.roles.hidden.contains(entityID) else { throw FlightDayCommandError("policy_denied") }
        var clean = data.object
        for key in ["by", "screen_id", "entity_id", "target", "area_id", "device_id", "personTap", "person_tap"] { clean[key] = nil }
        let domain = domain == "homeassistant" ? String(entityID.prefix { $0 != "." }) : domain
        let services: [String: Set<String>] = [
            "light": ["turn_on", "turn_off", "toggle"], "switch": ["turn_on", "turn_off", "toggle"], "scene": ["turn_on"],
            "media_player": ["media_stop", "media_play", "media_pause", "media_play_pause", "media_next_track", "media_previous_track", "volume_set", "volume_mute", "turn_on", "turn_off", "select_source", "play_media"],
            "remote": ["send_command", "turn_on"], "climate": ["set_temperature", "set_hvac_mode"],
            "vacuum": ["start", "pause", "return_to_base", "locate", "clean_rooms"]]
        guard services[domain]?.contains(service) == true else { throw FlightDayCommandError("policy_denied") }
        if domain == "light" {
            for key in ["color_temp", "color_temp_kelvin", "kelvin", "rgb_color", "rgbw_color", "rgbww_color", "xy_color", "hs_color", "color_name"] { clean[key] = nil }
            if let brightness = clean.removeValue(forKey: "brightness")?.double { clean["brightness_pct"] = .number(min(100, max(0, brightness / 255 * 100))) }
        }
        if domain == "climate" {
            guard personTap else { throw FlightDayCommandError("policy_denied") }
            if info.principal == .screen {
                guard entityID == config.roles.thermostat else { throw FlightDayCommandError("policy_denied") }
                let timestamp = now()
                guard lastClimateWrite.map({ timestamp.timeIntervalSince($0) >= 5 }) ?? true else {
                    throw FlightDayCommandError("policy_denied", reason: "rate_limited")
                }
                lastClimateWrite = timestamp
            }
        }
        if domain == "vacuum", service == "clean_rooms" {
            let rooms = clean["rooms"]?.array.compactMap(\.string) ?? []
            guard !rooms.isEmpty, rooms.count == clean["rooms"]?.array.count,
                  Set(rooms).isSubset(of: roomIDs[entityID] ?? []) else { throw FlightDayCommandError("policy_denied", reason: "no_adapter") }
            clean = ["rooms": .array(rooms.map(JSONValue.string))]
        }
        if info.principal == .screen {
            guard let screenID = info.screenID, let screen = config.screens.first(where: { $0.id == screenID }), screen.control != .none else { throw FlightDayCommandError("policy_denied") }
            if domain == "climate", entityID != config.roles.thermostat { throw FlightDayCommandError("policy_denied") }
            if domain == "vacuum", entityID != config.roles.vacuum { throw FlightDayCommandError("policy_denied") }
            if domain == "scene" {
                guard model["lists"]["scenes"].array.compactMap(\.string).contains(entityID) else { throw FlightDayCommandError("policy_denied") }
            }
            let projection = FlightDayModel(model)
            guard projection.canControlEntity(entityID, pairedScreen: true) else {
                throw FlightDayCommandError("policy_denied", reason: projection.entityInfo[entityID]?.reason)
            }
            // Home brain has not shipped these writes for paired screens yet.
            if domain == "vacuum", service == "clean_rooms" { throw FlightDayCommandError("policy_denied") }
            if domain == "media_player", service == "play_media" {
                guard playCache.permits(player: entityID, content: clean["media_content_id"]?.string ?? "", now: now()) else {
                    throw FlightDayCommandError("policy_denied", reason: "media_not_browsed")
                }
            }
            // Hints and execution share reason codes. Propagate policy_denied; do not cache or retry it.
            return try await wire.command(["type": "flightday/control", "domain": .string(domain), "service": .string(service),
                                            "target": ["entity_id": .string(entityID)], "data": .object(clean)])
        }
        if domain == "light", service != "turn_off" {
            if states[entityID] == nil {
                let current = try await wire.command(["type": "get_states"]).array.compactMap(HAEntity.init(json:))
                states.merge(Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })) { _, new in new }
            }
            if let minimum = states[entityID]?["min_color_temp_kelvin"].double { clean["color_temp_kelvin"] = .number(minimum) }
        }
        // Person device control uses HA context; Flight Day actions/settings always use flightday/action above.
        return try await wire.command(["type": "call_service", "domain": .string(domain), "service": .string(service),
                                        "target": ["entity_id": .string(entityID)], "service_data": .object(clean)])
    }
    private func controlRead(_ payload: JSONValue) async throws -> JSONValue {
        let type = payload["type"].string ?? ""
        guard let id = payload["entity_id"].string, !id.isEmpty else { throw FlightDayCommandError("invalid") }
        let model = try await currentModel()
        if try await info().principal == .screen {
            guard FlightDayModel(model).entityInfo[id] != nil else { throw FlightDayCommandError("policy_denied") }
        }
        if type == "flightday/vacuum/rooms" {
            guard id == model["config"]["roles"]["vacuum"].string else { throw FlightDayCommandError("policy_denied") }
        } else if !id.hasPrefix("media_player.") { throw FlightDayCommandError("invalid") }
        var request: [String: JSONValue] = ["type": .string(type), "entity_id": .string(id)]
        if type == "flightday/media/browse" {
            for key in ["media_content_type", "media_content_id"] where !payload[key].isNull {
                guard payload[key].string != nil else { throw FlightDayCommandError("invalid") }
                request[key] = payload[key]
            }
        }
        let result = try await wire.command(.object(request))
        if type == "flightday/vacuum/rooms" {
            roomIDs[id] = result["adapter"].isNull ? [] : Set(result["rooms"].array.compactMap { $0["id"].string })
        } else { playCache.record(result, player: id, favorites: type.hasSuffix("/favorites"), now: now()) }
        return result
    }
    public func command(_ payload: JSONValue) async throws -> JSONValue {
        let type = payload["type"].string ?? ""
        if type == "flightday/info" { _ = try await info(); return try await wire.command(payload) }
        if type == "flightday/model" { try acceptModel(await wire.command(["type": "flightday/model"])); return model }
        if type == "flightday/action" { return try await action(payload["action"].string ?? "", data: payload["data"]) }
        if type == "flightday/control" { return try await control(domain: payload["domain"].string ?? "", service: payload["service"].string ?? "", entityID: payload["target"]["entity_id"].string ?? "", data: payload["data"]) }
        let info = try await info()
        if type == "flightday/screen/rotate" {
            _ = try await writable()
            guard info.principal == .screen else { throw FlightDayCommandError("unauthorized") }
            guard let rawID = payload["rotate_id"].string, let rotateID = UUID(uuidString: rawID) else { throw FlightDayCommandError("invalid") }
            let result = try await wire.command(["type": "flightday/screen/rotate", "rotate_id": .string(rotateID.uuidString.lowercased())])
            guard let returnedID = result["rotate_id"].string.flatMap(UUID.init(uuidString:)), returnedID == rotateID,
                  let token = result["access_token"].string, !token.isEmpty,
                  !token.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) else { throw FlightDayCommandError("invalid") }
            return ["access_token": .string(token), "rotate_id": .string(rotateID.uuidString.lowercased())]
        }

        if ["flightday/media/browse", "flightday/media/favorites", "flightday/vacuum/rooms"].contains(type) {
            return try await controlRead(payload)
        }
        if type == "media_player/browse_media" {
            var request = payload.object; request["type"] = "flightday/media/browse"
            return try await controlRead(.object(request))
        }
        let personRegistryReads: Set<String> = ["config/entity_registry/list", "config/device_registry/list", "config/area_registry/list"]
        if personRegistryReads.contains(type) {
            // Setup/discovery compatibility is person-only, including when the model omits entity_info.
            guard info.principal != .screen, !connection.pairedScreen else { throw FlightDayCommandError("policy_denied") }
            return try await wire.command(["type": .string(type)])
        }
        let readCommands: Set<String> = ["auth/current_user", "get_states", "get_config", "camera/stream", "weather/subscribe_forecast", "flightday/history/mornings"]
        if readCommands.contains(type) {
            if info.principal == .screen {
                guard type == "get_states" || type.hasPrefix("flightday/") else { throw FlightDayCommandError("policy_denied") }
            }
            let result = try await wire.command(payload)
            if type == "get_states" {
                let value = try await currentModel()
                return Self.wireStates(FlightDayModel(value).clientStates(result.array.compactMap(HAEntity.init(json:)), pairedScreen: info.principal == .screen))
            }
            return result
        }
        if type == "flightday/screen/heartbeat" {
            let state = payload["state"].string ?? "day"
            guard ["day", "night", "alarm", "ambient"].contains(state) else { throw FlightDayCommandError("invalid") }
            var clean: [String: JSONValue] = ["type": .string(type), "state": .string(state), "app_version": payload["app_version"], "contract": 3]
            if !payload["foreground"].isNull {
                guard let foreground = payload["foreground"].bool else { throw FlightDayCommandError("invalid") }
                clean["foreground"] = .bool(foreground)
                if payload["last_input_s"].isNull { clean["last_input_s"] = .null }
                else {
                    guard let seconds = payload["last_input_s"].double, seconds.isFinite, seconds >= 0 else { throw FlightDayCommandError("invalid") }
                    clean["last_input_s"] = foreground ? .number(min(86400, floor(seconds))) : .null
                }
            } else if !payload["last_input_s"].isNull { throw FlightDayCommandError("invalid") }
            return try await wire.command(.object(clean))
        }
        if type == "flightday/screen/prefs/get" || type == "flightday/screen/prefs/set" {
            var clean = payload.object; clean["id"] = nil
            if let target = payload["screen_id"].string, target != info.screenID {
                guard info.principal == .admin else { throw FlightDayCommandError("not_admin") }
            } else { clean["screen_id"] = nil }
            if type.hasSuffix("/set") {
                _ = try await writable()
                guard payload["prefs"].data.count <= 16 * 1024 else { throw FlightDayCommandError("invalid") }
            }
            return try await wire.command(.object(clean))
        }
        if type == "flightday/screen/register" {
            _ = try await writable()
            guard info.principal != .screen else { throw FlightDayCommandError("unauthorized") }
            let keys = ["client_id", "name", "kind", "platform", "app_version", "area"]
            var clean: [String: JSONValue] = ["type": .string(type)]
            for key in keys where !payload[key].isNull { clean[key] = payload[key] }
            return try await wire.command(.object(clean))
        }
        // FE-A5: bounded admin setup commands, preserving revision conflict semantics.
        if type == "flightday/roles/suggest" || type == "flightday/config/update" {
            guard info.principal == .admin || type == "flightday/config/update" && connection.baseURL.host == "demo.invalid" else { throw FlightDayCommandError("not_admin") }
            _ = try await writable()
            var clean: [String: JSONValue] = ["type": .string(type)]
            if type == "flightday/config/update" {
                guard payload["base_revision"].int != nil, case .object = payload["patch"] else { throw FlightDayCommandError("invalid") }
                clean["base_revision"] = payload["base_revision"]; clean["patch"] = payload["patch"]
                if !payload["accepted"].isNull {
                    guard case .array(let names) = payload["accepted"], names.allSatisfy({ $0.string != nil }) else { throw FlightDayCommandError("invalid") }
                    clean["accepted"] = payload["accepted"]
                }
                if !payload["mark_setup_complete"].isNull {
                    guard payload["mark_setup_complete"].bool == true else { throw FlightDayCommandError("invalid") }
                    clean["mark_setup_complete"] = true
                }
            } else if !payload["roles"].isNull { clean["roles"] = payload["roles"] }
            let result = try await wire.command(.object(clean))
            if !result["model"].isNull { try acceptModel(result["model"]) }
            return result
        }
        // Never forward generic subscribe_events, raw service commands or an arbitrary admin command.
        throw FlightDayCommandError("policy_denied")
    }
    private func extensionCall(_ service: String, data: JSONValue) async throws -> JSONValue {
        let info = try await writable()
        guard info.principal != .screen else { throw FlightDayCommandError("unauthorized") }
        try FlightDayExtensions.validate(service, data: data)
        return try await wire.command(["type": "call_service", "domain": "flightday", "service": .string(service), "service_data": data])
    }
    public func send(_ path: String, method: String, body: JSONValue?) async throws -> Data {
        _ = try await info()
        let model = try await currentModel()
        let route = String(path.split(separator: "?").first ?? "")
        if method == "GET" {
            if route.hasPrefix("states/"), metadata?.principal == .screen {
                let requested = String(route.dropFirst(7))
                let actual = FlightDayKeys.key(legacyID: requested).flatMap { model["entities"][$0].string } ?? requested
                guard FlightDayModel(model).entityInfo[actual] != nil else { throw FlightDayCommandError("policy_denied") }
            }
            if route == "states" {
                let values = try await rest(path, method, nil)
                let raw = try JSONValue.parse(values).array.compactMap(HAEntity.init(json:))
                states = Dictionary(raw.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
                return Self.wireStates(projected(raw)).data
            }
            if route == "config" {
                let home = model["home"]
                return JSONValue.object(["location_name": home["name"], "latitude": home["latitude"], "longitude": home["longitude"], "time_zone": home["time_zone"]]).data
            }
            if route.hasPrefix("states/"), let key = FlightDayKeys.key(legacyID: String(route.dropFirst(7))) {
                guard let actual = model["entities"][key].string else { throw HAError.http(404) }
                let raw = try await rest("states/" + actual, "GET", nil)
                var value = try JSONValue.parse(raw).object; value["entity_id"] = .string(String(route.dropFirst(7)))
                return JSONValue.object(value).data
            }
            let allowed = route.hasPrefix("states/") || route == "calendars" || route.hasPrefix("calendars/") || route.hasPrefix("camera_proxy/") || route.hasPrefix("history/period/")
            guard allowed else { throw FlightDayCommandError("policy_denied") }
            return try await rest(path, method, nil)
        }
        guard let body else { throw FlightDayCommandError("invalid") }
        if route.hasPrefix("services/flightday/") {
            return try await extensionCall(String(route.dropFirst("services/flightday/".count)), data: body).data
        }
        if route.hasPrefix("services/") {
            let parts = route.split(separator: "/").map(String.init)
            guard parts.count == 3 else { throw FlightDayCommandError("invalid") }
            return try await legacyService(domain: parts[1], service: parts[2], body: body).data
        }
        if route == "events/omarchy_wall", body["action"].string == "wake" { return try await action("wake_now").data }
        throw FlightDayCommandError("policy_denied")
    }
    private func legacyService(domain: String, service: String, body: JSONValue) async throws -> JSONValue {
        let ids = body["entity_id"].string.map { [$0] } ?? body["entity_id"].array.compactMap(\.string)
        if domain == "script" {
            let script = ids.first?.replacingOccurrences(of: "script.", with: "") ?? service
            let scripts = ["goodnight": "goodnight", "launch_alarm_snooze": "snooze", "launch_alarm_up": "up", "launch_alarm_scrub": "scrub", "launch_alarm_advance": "advance", "back_to_bed": "back_to_bed", "launch_alarm_test": "test_alarm"]
            guard let actionName = scripts[script] else { throw FlightDayCommandError("policy_denied") }
            var data = body["variables"].object
            if actionName == "goodnight" {
                if !body["sound"].isNull { data["sound"] = body["sound"] }
                if !body["sleep_timer"].isNull { data["timer_min"] = body["sleep_timer"] }
                if !body["scope"].isNull { data["scope"] = body["scope"] }
            }
            if actionName == "test_alarm" {
                data["seconds"] = data["seconds"] ?? data["countdown_seconds"] ?? 60
                data["screens"] = data["screens"] ?? []
                data["countdown_seconds"] = nil
            }
            return try await action(actionName, data: .object(data))
        }
        var result: JSONValue = [:]
        guard !ids.isEmpty else { throw FlightDayCommandError("invalid") }
        let model = try await currentModel()
        for id in ids {
            if let key = FlightDayKeys.key(legacyID: id) ?? model["entities"].object.first(where: { $0.value.string == id })?.key {
                if key == "sleep_mode" { guard service == "turn_off" else { throw FlightDayCommandError("policy_denied") }; result = try await action("wake_now"); continue }
                let value: JSONValue
                if service == "toggle" { guard let actual = model["entities"][key].string, let state = states[actual] else { throw FlightDayCommandError("invalid") }; value = .bool(!state.isOn) }
                else if ["turn_on", "turn_off"].contains(service) { value = .bool(service == "turn_on") }
                else { value = body["value"].isNull ? (body["option"].isNull ? (body["time"].isNull ? body["datetime"] : body["time"]) : body["option"]) : body["value"] }
                if key == "wake_override" { result = try await action("set_override", data: ["at": value]) }
                else { result = try await action("set", data: ["key": .string(key), "value": value]) }
            } else { result = try await control(domain: domain, service: service, entityID: id, data: body) }
        }
        return result
    }
    static func wireStates(_ values: [HAEntity]) -> JSONValue {
        .array(values.map { ["entity_id": .string($0.id), "state": .string($0.state), "attributes": .object($0.attributes), "last_updated": .string(ISO.string($0.lastUpdated ?? .now))] })
    }
    public func events() async throws -> AsyncThrowingStream<HAEvent, Error> {
        let info = try await info()
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    continuation.yield(.contract(info))
                    let value = try await currentModel(); await self.emitModel(to: continuation)
                    let raw = try await wire.command(["type": "get_states"])
                    await self.snapshot(raw.array.compactMap(HAEntity.init(json:)), to: continuation)
                    await self.recoverLaunch(value["launch"], to: continuation)
                    let changes = try await wire.subscribe(["type": "subscribe_entities"])
                    let integration = try await wire.subscribe(["type": "flightday/subscribe", "include": ["model", "launch", "events"]])
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        group.addTask { for try await event in changes { await self.entityChanges(event, to: continuation) }; throw HAError.unreachable("State stream ended") }
                        group.addTask { for try await event in integration { try await self.delivery(event, to: continuation) }; throw HAError.unreachable("Flight Day stream ended") }
                        defer { group.cancelAll() }
                        _ = try await group.next()
                    }
                } catch { continuation.finish(throwing: error) }
                await wire.close()
            }
            continuation.onTermination = { _ in task.cancel(); Task { await self.wire.close() } }
        }
    }
    private func projected(_ values: [HAEntity]) -> [HAEntity] {
        return FlightDayModel(model).clientStates(values, pairedScreen: metadata?.principal == .screen || connection.pairedScreen)
    }
    private func emitModel(to continuation: AsyncThrowingStream<HAEvent, Error>.Continuation) async {
        continuation.yield(.model(model))
        let projection = FlightDayModel(model)
        let registry = projection.entityRegistry
        continuation.yield(.registry(registry))
    }
    private func snapshot(_ values: [HAEntity], to continuation: AsyncThrowingStream<HAEvent, Error>.Continuation) {
        states = Dictionary(values.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        continuation.yield(.snapshot(projected(values)))
    }
    /// HA subscribe_entities uses a compact representation (`a`, `c`, `r`), not bus events.
    private func entityChanges(_ event: JSONValue, to continuation: AsyncThrowingStream<HAEvent, Error>.Continuation) {
        let previous = Dictionary(projected(Array(states.values)).map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        for (id, row) in event["a"].object { states[id] = HAEntity(entityID: id, state: row["s"].string ?? "unknown", attributes: row["a"].object, lastUpdated: row["lu"].double.map(Date.init(timeIntervalSince1970:))) }
        for (id, delta) in event["c"].object {
            guard var value = states[id] else { continue }
            let plus = delta["+"]
            if let state = plus["s"].string { value.state = state }
            value.attributes.merge(plus["a"].object) { _, new in new }
            for key in delta["-"]["a"].array.compactMap(\.string) { value.attributes[key] = nil }
            value.lastUpdated = plus["lu"].double.map(Date.init(timeIntervalSince1970:)) ?? value.lastUpdated
            states[id] = value
        }
        for id in event["r"].array.compactMap(\.string) { states[id] = nil }
        let current = Dictionary(projected(Array(states.values)).map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        for (id, value) in current where previous[id] != value { continuation.yield(.changed(entityID: id, value)) }
        for id in previous.keys where current[id] == nil { continuation.yield(.changed(entityID: id, nil)) }
    }
    private func delivery(_ value: JSONValue, to continuation: AsyncThrowingStream<HAEvent, Error>.Continuation) async throws {
        switch value["kind"].string {
        case "snapshot":
            try acceptModel(value["model"]); var current = model.object; current["launch"] = value["launch"]; model = .object(current)
            await emitModel(to: continuation); recoverLaunch(model["launch"], to: continuation)
            continuation.yield(.snapshot(projected(Array(states.values))))
        case "model": try acceptModel(value["model"]); await emitModel(to: continuation); continuation.yield(.snapshot(projected(Array(states.values))))
        case "launch":
            var current = model.object; current["launch"] = value["launch"]; model = .object(current)
            continuation.yield(.launch(value["launch"])); recoverLaunch(value["launch"], to: continuation)
            continuation.yield(.snapshot(projected(Array(states.values))))
        case "event":
            let event = value["event"]
            if event["v"].int == 3, event["action"].string == "ready" {
                try acceptModel(await wire.command(["type": "flightday/model"]))
                await emitModel(to: continuation); return
            }
            guard order.accept(event) else { return }
            if ["wake_delayed", "wake_cancelled"].contains(event["action"].string ?? "") {
                let previousModel = model
                if let fresh = try? await wire.command(["type": "flightday/model"]) {
                    try acceptModel(fresh); await emitModel(to: continuation)
                }
                if let wall = Self.wallEvent(event, model: previousModel, base: connection.baseURL) {
                    model = WakeModelUpdate.applying(wall, to: model)
                    continuation.yield(.launch(model["launch"])); continuation.yield(.wall(wall))
                }
                return
            }
            if let wall = Self.wallEvent(event, model: model, base: connection.baseURL) { continuation.yield(.wall(wall)) }
        default: break
        }
    }
    private func recoverLaunch(_ launch: JSONValue, to continuation: AsyncThrowingStream<HAEvent, Error>.Continuation) {
        let actions = ["countdown": "launch_sequence", "ringing": "wake", "snoozed": "snooze", "up": "up", "scrubbed": "scrub"]
        guard let action = launch["state"].string.flatMap({ actions[$0] }) else { return }
        var value = launch.object; value["v"] = 3; value["action"] = .string(action)
        if action == "snooze" { value["until"] = launch["count_at"] }
        if action == "launch_sequence", let at = launch["launch_at"].date, let count = launch["count_at"].date { value["duration_s"] = .number(at.timeIntervalSince(count)) }
        let event = JSONValue.object(value)
        guard order.accept(event), let wall = Self.wallEvent(event, model: model, base: connection.baseURL) else { return }
        continuation.yield(.wall(wall))
    }
    public static func wallEvent(_ event: JSONValue, model: JSONValue, base: URL) -> WallEvent? {
        var value = event.object
        if event["action"].string == "wake_now" { value["action"] = ["countdown", "ringing", "snoozed"].contains(model["launch"]["state"].string ?? "") ? "up" : "wake" }
        if case .array(let people) = event["crew"] { value["crew"] = .string(people.compactMap(\.string).map { model["people"][$0]["name"].string ?? $0 }.joined(separator: " and ")) }
        if let kind = event["deadline_reason"]["kind"].string {
            let reason = event["deadline_reason"]
            let clock = (reason["at"].date ?? event["deadline"].date).map { ClockPreferences.time($0) } ?? ""
            value["deadline_reason"] = .string(kind == "event" ? (reason["title"].string ?? "Event") + " " + clock : kind == "window" ? "Snooze window" : "Up by " + clock)
        }
        if value["screens"] == nil, let eventID = event["alarm_id"].string, eventID == model["launch"]["alarm_id"].string { value["screens"] = model["launch"]["screens"] }
        if ["goodnight", "wake_now", "ping"].contains(event["action"].string ?? ""), value["screens"] == nil {
            value["screens"] = model["config"]["screens"].array.compactMap { $0["id"].string }.map(JSONValue.string).asJSON
        }
        var wall = WallEvent(data: .object(value), base: base)
        wall?.contract = 3
        if case .object = event["deadline_reason"] { wall?.deadlineReasonData = event["deadline_reason"] }
        wall?.sequence = event["seq"].int; wall?.quiet = event["quiet"].bool ?? false; wall?.bedroom = event["bedroom"].string
        return wall
    }
}

private extension Array { var nonEmpty: Self? { isEmpty ? nil : self } }
private extension Array where Element == JSONValue { var asJSON: JSONValue { .array(self) } }
