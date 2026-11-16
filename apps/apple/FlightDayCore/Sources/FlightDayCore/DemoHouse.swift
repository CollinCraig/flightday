import Foundation
import os

/// Demo selection is separate from connection.v1. It is shared with extensions, never Keychain.
public enum DemoHouse {
    public enum Scenario: String, CaseIterable, Codable, Sendable {
        case alarmClock = "alarm-clock", clear, rainSoon = "rain-soon", stormAlert = "storm-alert", alarm, snoozed, briefing, night, doorbell
    }
    public enum SpaceMode: String, Codable, Sendable { case live, snapshot }
    public struct Selection: Codable, Sendable, Equatable {
        public var scenario: Scenario
        public var now: Date?
        public var space: SpaceMode
        public init(scenario: Scenario = .clear, now: Date? = nil, space: SpaceMode = .live) { self.scenario = scenario; self.now = now; self.space = space }
    }
    private static let previewClock = OSAllocatedUnfairLock<(Date, Date)?>(initialState: nil)
    private static let override = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    private static let cachedFixture = OSAllocatedUnfairLock<(Selection, String, DemoFixture, Date)?>(initialState: nil)
    private static let selectedPlatform = OSAllocatedUnfairLock<String>(initialState: {
        #if os(tvOS)
        "tvos"
        #elseif os(watchOS)
        "watchos"
        #elseif os(macOS)
        "macos"
        #else
        "ios"
        #endif
    }())
    public static func configurePlatform(_ platform: String) { selectedPlatform.withLock { $0 = platform } }
    public static var platform: String { selectedPlatform.withLock { $0 } }
    private static func argument(_ key: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: key), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }
    public static var enabled: Bool { override.withLock { $0 } ?? (argument("-FDDemo") == "YES" || SharedContainer.defaults.data(forKey: "flightday.demo.selection") != nil) }
    public static var selection: Selection {
        if argument("-FDDemo") == "YES", override.withLock({ $0 }) == nil {
            return Selection(scenario: Scenario(rawValue: argument("-FDScenario") ?? "clear") ?? .clear,
                             now: argument("-FDNow").flatMap { DemoTimeResolver.parse($0) }, space: SpaceMode(rawValue: argument("-FDSpace") ?? "live") ?? .live)
        }
        return SharedContainer.defaults.data(forKey: "flightday.demo.selection").flatMap { try? JSONDecoder().decode(Selection.self, from: $0) } ?? Selection()
    }
    public static var now: Date {
        guard enabled else { return .now }
        if let clock = previewClock.withLock({ $0 }) { return clock.0.addingTimeInterval(Date.now.timeIntervalSince(clock.1)) }
        guard let fixture = try? resolved() else { return .now }
        if selection.now != nil { return fixture.clock }
        return fixture.clock.addingTimeInterval(cachedFixture.withLock { Date.now.timeIntervalSince($0?.3 ?? .now) })
    }
    static func beginPreviewClock() {
        let current = now
        previewClock.withLock { value in if value == nil { value = (current, .now) } }
    }
    public static var cachePrefix: String { enabled ? "demo." + selection.space.rawValue + "." : "" }
    public static let connection = HAConnection(baseURL: URL(string: "https://demo.invalid")!, token: "sample", mode: .v3)
    public static var config: ConnectionConfig { ConnectionConfig(haURL: connection.baseURL.absoluteString, haToken: "sample", wallhubURL: "demo://hub", homeLatitude: 28.5244, homeLongitude: -80.6823, haMode: .v3, pairedScreen: platform == "tvos") }
    public static func select(_ value: Selection?) {
        override.withLock { $0 = value != nil }; cachedFixture.withLock { $0 = nil }; previewClock.withLock { $0 = nil }
        SharedContainer.defaults.removeObject(forKey: "flightday.demo.states")
        if let value, let data = try? JSONEncoder().encode(value) { SharedContainer.defaults.set(data, forKey: "flightday.demo.selection") }
        else { SharedContainer.defaults.removeObject(forKey: "flightday.demo.selection") }
    }
    public static func resolved(selection custom: Selection? = nil, platform customPlatform: String? = nil) throws -> DemoFixture {
        let choice = custom ?? selection, device = customPlatform ?? platform
        return try cachedFixture.withLock { cache in
            if let cache, cache.0 == choice, cache.1 == device { return cache.2 }
            let value = try DemoFixture.load(selection: choice, platform: device); cache = (choice, device, value, .now); return value
        }
    }
    public static func fixture() throws -> JSONValue { try resolved().value }
    public static func calendarRows(at now: Date, calendar: String? = nil) throws -> [JSONValue] {
        let f = try fixture()
        let calendarID = calendar ?? f["roles_config"]["roles"]["agenda_calendars"].array.first?.string ?? ""
        return f["calendar_rows"][calendarID]["events"].array.map { event in
            var value = event.object
            let allDay = event["all_day"].bool == true
            value["start"] = .object([allDay ? "date" : "dateTime": event["start"]])
            value["end"] = .object([allDay ? "date" : "dateTime": event["end"]])
            return .object(value)
        }
    }
    public static func agenda(at date: Date) throws -> [AgendaEvent] {
        let f = try fixture()
        return try f["calendars"].array.flatMap { cal in
            let id = cal["entity_id"].string ?? ""
            return HAClient.agendaEvents(try calendarRows(at: date, calendar: id), calendar: cal["name"].string ?? id, entityID: id)
        }.sorted { $0.start < $1.start }
    }
    public struct StateSnapshot: Codable, Sendable { public var selection: Selection; public var states: [HAEntity]; public var at: Date }
    public static func stateSnapshot() -> StateSnapshot? {
        guard enabled, let data = SharedContainer.defaults.data(forKey: "flightday.demo.states"), let value = try? JSONDecoder().decode(StateSnapshot.self, from: data), value.selection == selection else { return nil }; return value
    }
    static func publish(_ states: [HAEntity], selection: Selection) {
        guard enabled, self.selection == selection, let data = try? JSONEncoder().encode(StateSnapshot(selection: selection, states: states, at: .now)) else { return }
        SharedContainer.defaults.set(data, forKey: "flightday.demo.states")
    }
    public static let transport = DemoTransport()
}

/// Canonical in-memory HA. The v3 client above consumes this fake wire, including the screen control policy.
public actor DemoTransport {
    private var entities: [String: HAEntity] = [:]
    private var fixture: JSONValue = .null
    private var model: JSONValue = .null
    private var loaded: DemoHouse.Selection?
    private var loadedAt = Date.now
    private var fixtureClock = Date.now
    private var lastTick = Date.now
    private let selectionOverride: DemoHouse.Selection?
    private let platformOverride: String?
    private var alarmAt: Date?
    private var snoozeAt: Date?
    private var goodnightScope = "house"
    private var goodnightAt: Date?
    private var vacuumStarted: Date?
    private var vacuumReturnAt: Date?
    private var vacuumRoute: [String]?
    private var lastClimateWrite: Date?
    private var seq = 1
    private var wireListeners: [UUID: (String, AsyncThrowingStream<JSONValue, Error>.Continuation)] = [:]
    private var timer: Task<Void, Never>?
    private var prefs: JSONValue = [:]
    private var playCache = FlightDayPlayCache()
    private let now: @Sendable () -> Date
    public init(selection: DemoHouse.Selection? = nil, platform: String? = nil, now: @escaping @Sendable () -> Date = { .now }) { selectionOverride = selection; platformOverride = platform; self.now = now }
    private func load() throws {
        let selection = selectionOverride ?? DemoHouse.selection
        guard loaded != selection else { return }
        let resolved = try DemoHouse.resolved(selection: selection, platform: platformOverride)
        fixture = resolved.value; fixtureClock = resolved.clock
        var initial = fixture["model"].object
        for field in ["lines", "checks"] { initial[field] = fixture["extension_storage"][field] }
        model = .object(initial)
        entities = Dictionary(fixture["states"].array.compactMap(HAEntity.init(json:)).map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        loaded = selection; loadedAt = .now; lastTick = .now; alarmAt = nil; snoozeAt = nil; goodnightAt = nil; goodnightScope = "house"; vacuumStarted = nil; vacuumReturnAt = nil; prefs = [:]; vacuumRoute = nil; lastClimateWrite = nil; playCache = FlightDayPlayCache(); seq = 1
    }
    private var logicalNow: Date {
        selectionOverride == nil ? DemoHouse.now : fixtureClock.addingTimeInterval(loaded?.now == nil ? Date.now.timeIntervalSince(loadedAt) : 0)
    }
    private func projectedModel() -> JSONValue {
        FlightDayExtensions.project(model, now: logicalNow, personID: fixture["viewer_person"].string, screen: fixture["principal"].string == "screen")
    }
    private func publishModel() { broadcast(["kind": "model", "model": projectedModel(), "revision": model["revision"]], type: "flightday/subscribe") }
    private func entity(_ key: String) -> String? { model["entities"][key].string }
    private func resolve(_ id: String) -> String { FlightDayKeys.key(legacyID: id).flatMap(entity) ?? id }
    private func set(_ id: String, _ state: String, attributes: [String: JSONValue] = [:]) {
        let id = resolve(id)
        guard !id.isEmpty else { return }
        var value = entities[id] ?? HAEntity(entityID: id, state: state)
        value.state = state; value.attributes.merge(attributes) { _, new in new }; value.lastUpdated = logicalNow; entities[id] = value
        let compact: JSONValue = ["c": .object([id: ["+": ["s": .string(state), "a": .object(value.attributes), "lu": .number(logicalNow.timeIntervalSince1970)]]])]
        broadcast(compact, type: "subscribe_entities")
        if selectionOverride == nil, let loaded { DemoHouse.publish(Array(entities.values), selection: loaded) }
    }
    private func setting(_ key: String, _ state: String) { if let id = entity(key) { set(id, state) } }
    private func broadcast(_ value: JSONValue, type: String) { for (kind, continuation) in wireListeners.values where kind == type { continuation.yield(value) } }
    private func emit(_ action: String, fields: [String: JSONValue] = [:]) {
        seq += 1
        var launch = model["launch"].object
        launch.merge(fields) { _, new in new }; launch["seq"] = .number(Double(seq))
        var current = model.object; current["launch"] = .object(launch); model = .object(current)
        if let id = entity("launch_state") { set(id, launch["state"]?.string ?? "idle", attributes: launch) }
        var event = launch; event["v"] = 3; event["action"] = .string(action); event["by"] = fixture["this_screen"]
        if ["goodnight", "wake_now"].contains(action) { event["alarm_id"] = .null }
        broadcast(["kind": "event", "event": .object(event)], type: "flightday/subscribe")
        broadcast(["kind": "launch", "launch": .object(launch)], type: "flightday/subscribe")
    }
    private func startAlarm(at date: Date = .now, seconds: Double = 60) {
        let duration = max(10, min(600, seconds)); alarmAt = date.addingTimeInterval(duration); snoozeAt = nil
        if selectionOverride == nil { DemoHouse.beginPreviewClock() }
        let clock = selectionOverride == nil ? DemoHouse.now : date
        emit("launch_sequence", fields: ["state": "countdown", "alarm_id": .string(ISO.string(clock)), "launch_at": .string(ISO.string(clock.addingTimeInterval(duration))), "count_at": .string(ISO.string(clock)),
            "duration_s": .number(duration), "test": true, "deadline": .string(ISO.string(clock.addingTimeInterval(duration + 1800))), "next_wake": WakeDemoProjection.next(at: clock.addingTimeInterval(duration), source: "weekly", now: clock, calendar: wakeCalendar), "screens": [fixture["this_screen"]], "audio_screens": audioScreens(targets: [fixture["this_screen"]], goodnight: false), "can_snooze": true])
    }
    public func tick(at date: Date = .now) {
        let date = max(date, lastTick)
        let elapsed = max(0, date.timeIntervalSince(lastTick)); lastTick = date
        let thermostat = model["config"]["roles"]["thermostat"].string ?? ""
        if let value = entities[thermostat], ["heat", "cool"].contains(value.state), let current = value["current_temperature"].double, let target = value["temperature"].double {
            let step = min(abs(target - current), elapsed * (fixture["simulation"]["thermostat_drift_f_per_min"].double ?? 0.1) / 60)
            if step > 0 { set(thermostat, value.state, attributes: ["current_temperature": .number(current + (target > current ? step : -step))]) }
        }
        let media = Set((model["lists"]["speakers"].array + model["lists"]["tvs"].array).compactMap(\.string))
        for value in Array(entities.values) where value.domain == "media_player" && media.contains(value.id) && value.state == "playing" {
            set(value.id, value.state, attributes: ["media_position": .number((value["media_position"].double ?? 0) + elapsed)])
        }
        if let until = goodnightAt, date >= until { goodnightAt = nil; goodnight() }
        if let until = snoozeAt, date >= until { startAlarm(at: until, seconds: 60) }
        if let at = alarmAt {
            let fraction = min(1, max(0, 1 - at.timeIntervalSince(date) / 60))
            for id in model["config"]["roles"]["wake_lights"].array.compactMap(\.string) { warmLight(id, on: true, data: ["brightness_pct": .number(fraction * 100)]) }
            if date >= at { alarmAt = nil; setting("sleep_mode", "off"); emit("wake", fields: ["state": "ringing"]) }
        }
        let vacuum = model["config"]["roles"]["vacuum"].string ?? ""
        if let started = vacuumStarted, let value = entities[vacuum] {
            let seconds = date.timeIntervalSince(started), route = vacuumRoute ?? fixture["simulation"]["vacuum"]["route"].array.compactMap(\.string)
            let roomSeconds = (fixture["simulation"]["vacuum"]["minutes_per_room"].double ?? 2) * 60
            if seconds >= Double(route.count) * roomSeconds { vacuumStarted = nil; vacuumReturnAt = date.addingTimeInterval(60); set(vacuum, "returning", attributes: ["status": "Returning"]) }
            else if !route.isEmpty { let room = route[max(0, min(route.count - 1, Int(seconds / roomSeconds)))]; set(vacuum, "cleaning", attributes: ["status": .string("Cleaning · " + room.replacingOccurrences(of: "_", with: " ").capitalized), "battery_level": .number(max(0, (value["battery_level"].double ?? 100) - elapsed / 60))]) }
        }
        if let until = vacuumReturnAt, date >= until { vacuumReturnAt = nil; set(vacuum, "docked", attributes: ["status": "Docked"]) }
        for row in fixture["scenario"]["timeline"].array {
            if let at = row["at"].date, at <= DemoHouse.now.addingTimeInterval(date.timeIntervalSince(loadedAt)), lastTick.timeIntervalSince(loadedAt) <= 21, let id = row["fire"]["entity_id"].string { set(id, ISO.string(date), attributes: ["event_type": row["fire"]["event_type"]]) }
        }
    }
    private func warmLight(_ id: String, on: Bool, data: JSONValue) {
        var attributes: [String: JSONValue] = [:]
        if let brightness = data["brightness_pct"].double { attributes["brightness"] = .number(min(255, max(0, brightness / 100 * 255))) }
        if let minimum = entities[id]?["min_color_temp_kelvin"].double { attributes["color_temp_kelvin"] = .number(minimum) }
        set(id, on ? "on" : "off", attributes: attributes)
    }
    private func audioScreens(targets: [JSONValue], goodnight: Bool) -> JSONValue {
        let roles = model["config"]["roles"], mode = roles["sleep_sound_on"].string ?? "screens"
        if mode == "off" || mode == "speaker" { return [] }
        if mode.hasPrefix("screen:") { return [.string(String(mode.dropFirst(7)))] }
        if goodnight {
            let bedroom = roles["bedroom"].string
            let screens = model["config"]["screens"].array.filter { bedroom != nil && $0["area"].string == bedroom && $0["alarm"].bool == true }.compactMap { $0["id"].string }.map(JSONValue.string)
            return .array(screens.isEmpty ? [fixture["this_screen"]] : screens)
        }
        return .array(targets)
    }
    private func goodnight() {
        let roles = model["config"]["roles"], policy = roles["goodnight_off"]
        let except = Set(policy["except"].array.compactMap(\.string) + [roles["sleep_speaker"].string, roles["alarm_speaker"].string].compactMap { $0 })
        for value in Array(entities.values) where !except.contains(value.id) {
            let domain = value.domain
            let allowed = domain == "light" && policy["lights"].string == "all" || domain == "media_player" && policy["media"].string == "all"
                || policy["lights"].array.compactMap(\.string).contains(value.id) || policy["media"].array.compactMap(\.string).contains(value.id) || policy["switches"].array.compactMap(\.string).contains(value.id)
            let inScope = goodnightScope != "bedroom" || model["entity_info"][value.id]["area_id"].string == roles["bedroom"].string && roles["bedroom"].string != nil
            if allowed && inScope { set(value.id, "off") }
        }
        let sound = entity("sleep_sound").flatMap { entities[$0]?.state } ?? "Off"
        let volume = entity("sleep_volume").flatMap { entities[$0]?.state }.flatMap(Double.init) ?? 20
        if let speaker = roles["sleep_speaker"].string, sound != "Off" { set(speaker, "playing", attributes: ["media_title": .string(sound), "volume_level": .number(volume / 100), "is_volume_muted": false]) }
        setting("sleep_mode", "on"); setting("sleep_scope", goodnightScope)
        emit("goodnight", fields: ["state": "idle", "sound": .string(sound), "volume": .number(volume), "scope": .string(goodnightScope), "audio_screens": audioScreens(targets: [], goodnight: true), "sound_url": .string("demo-sound://sleep")])
    }
    public func action(_ name: String, data: JSONValue = [:]) throws -> JSONValue {
        try load()
        if name == "wake_delay" || name == "wake_cancel" { return try wakeAction(name, data: data) }
        switch name {
        case "set":
            guard let key = data["key"].string, let id = entity(key) else { throw FlightDayCommandError("invalid") }
            let value = data["value"]
            set(id, value.string ?? value.bool.map { $0 ? "on" : "off" } ?? value.double.map { String($0) } ?? "unknown")
            if key == "alarm_enabled" || key.hasPrefix("wake_") || key.hasPrefix("alarm_") { refreshNextWake() }
        case "set_override": setting("wake_override", data["at"].string ?? "unknown"); refreshNextWake()
        case "test_alarm": startAlarm(seconds: data["seconds"].double ?? 60)
        case "goodnight":
            let scope = data["scope"].string ?? "house"
            guard ["house", "bedroom"].contains(scope) else { throw FlightDayCommandError("invalid_args") }
            goodnightScope = scope
            if let sound = data["sound"].string { setting("sleep_sound", sound) }
            goodnightAt = Date.now.addingTimeInterval(fixture["simulation"]["goodnight_delay_s"].double ?? 3)
        case "snooze":
            alarmAt = nil; snoozeAt = Date.now.addingTimeInterval(60)
            let clock = (selectionOverride == nil ? DemoHouse.now : Date.now).addingTimeInterval(60)
            emit("snooze", fields: ["state": "snoozed", "until": .string(ISO.string(clock)), "count_at": .string(ISO.string(clock)), "launch_at": .string(ISO.string(clock.addingTimeInterval(60))), "note": fixture["simulation"]["snooze_note"]])
        case "up", "wake_now": alarmAt = nil; snoozeAt = nil; setting("sleep_mode", "off"); emit(name, fields: ["state": "up", "up_at": .string(ISO.string(.now))])
        case "scrub": alarmAt = nil; snoozeAt = nil; setting("sleep_mode", "on"); emit("scrub", fields: ["state": "scrubbed"])
        case "advance": if let at = alarmAt { let seconds = data["now"].bool == true ? 10.0 : max(60, at.timeIntervalSinceNow - (data["minutes"].double ?? 1) * 60); startAlarm(seconds: seconds) }
        case "back_to_bed": setting("sleep_mode", "on"); setting("sleep_scope", "bedroom"); emit("back_to_bed", fields: ["state": "up", "back_to_bed": true])
        default: throw FlightDayCommandError("invalid")
        }
        return ["result": "ok", "launch": model["launch"]]
    }
    private var wakeCalendar: Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = model["home"]["time_zone"].string.flatMap(TimeZone.init(identifier:)) ?? TimeZone(secondsFromGMT: 0)!; return c
    }
    private func refreshNextWake() {
        let armed = entity("alarm_enabled").flatMap { entities[$0] }?.isOn == true
        let override = entity("wake_override").flatMap { entities[$0]?.helperDate }.flatMap { $0 > logicalNow ? $0 : nil }
        var at = override
        if at == nil, armed {
            for offset in 0..<8 {
                guard let day = wakeCalendar.date(byAdding: .day, value: offset, to: logicalNow) else { continue }
                let key = HAClient.weekdays[wakeCalendar.component(.weekday, from: day) - 1].prefix(3)
                guard entity("alarm_" + key).flatMap({ entities[$0] })?.isOn == true,
                      let raw = entity("wake_" + key).flatMap({ entities[$0]?.state }), let time = ScheduleTime(raw),
                      let candidate = wakeCalendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: day), candidate > logicalNow else { continue }
                at = candidate; break
            }
        }
        let next = WakeDemoProjection.next(at: armed ? at : nil, source: override == nil ? "weekly" : "override", now: logicalNow, calendar: wakeCalendar)
        var launch = model["launch"].object, current = model.object
        launch["next_wake"] = next; current["launch"] = .object(launch); model = .object(current)
        broadcast(["kind": "launch", "launch": .object(launch)], type: "flightday/subscribe")
    }
    private func scheduledWake(after date: Date) -> Date? {
        guard entity("alarm_enabled").flatMap({ entities[$0] })?.isOn == true else { return nil }
        for offset in 1...7 {
            guard let day = wakeCalendar.date(byAdding: .day, value: offset, to: date) else { continue }
            let short = HAClient.weekdays[wakeCalendar.component(.weekday, from: day) - 1].prefix(3)
            guard entity("alarm_" + short).flatMap({ entities[$0] })?.isOn == true,
                  let raw = entity("wake_" + short).flatMap({ entities[$0]?.state }), let time = ScheduleTime(raw),
                  let at = wakeCalendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: day) else { continue }
            return at
        }
        return nil
    }
    private func wakeAction(_ name: String, data: JSONValue) throws -> JSONValue {
        let info = FlightDayInfo(contract: 3, principal: fixture["principal"].string == "screen" ? .screen : .user, screenID: fixture["this_screen"].string)
        guard WakeControlAccess.controlsVisible(info: info, model: model) else { throw FlightDayCommandError("unauthorized") }
        try WakeV3Request.validate(name, data: data)
        let launch = model["launch"], state = launch["state"].string ?? "idle"
        let running = ["countdown", "ringing", "snoozed"].contains(state)
        func refusal(_ code: String) -> JSONValue { ["ok": false, "code": .string(code), "message": ""] }
        guard launch["next_wake"]["armed"].bool == true, let previous = running ? launch["launch_at"].date : launch["next_wake"]["at"].date else { return refusal("no_wake") }
        let dry = data["dry_run"].bool ?? false
        if name == "wake_cancel" {
            guard wakeCalendar.isDate(previous, inSameDayAs: logicalNow) else { return refusal("no_wake") }
            let next = WakeDemoProjection.next(at: scheduledWake(after: previous), source: "weekly", now: logicalNow, calendar: wakeCalendar)
            let ran: [JSONValue] = dry ? [] : (running ? ["scrub", "bedroom_sleep"] : ["skip_today"])
            let result: JSONValue = ["ok": true, "cancelled": launch["alarm_id"].isNull ? .string(ISO.string(previous)) : launch["alarm_id"], "state_before": .string(state), "next_wake": next, "ran": .array(ran), "warnings": []]
            if !dry {
                alarmAt = nil; snoozeAt = nil
                if running { setting("sleep_mode", "on"); emit("scrub", fields: ["state": "scrubbed"]) }
                emit("wake_cancelled", fields: ["state": running ? "scrubbed" : .string(state), "state_before": .string(state), "date": launch["next_wake"]["date"], "next_wake": next])
            }
            return result
        }
        let at: Date
        if let minutes = data["minutes"].int { at = previous.addingTimeInterval(Double(minutes) * 60) }
        else if let value = data["at"].date { at = value }
        else if let raw = data["at"].string, let time = ScheduleTime(raw), let value = wakeCalendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: previous) { at = value }
        else { return refusal("invalid_args") }
        guard at > previous, wakeCalendar.isDate(at, inSameDayAs: previous) else { return refusal("invalid_args") }
        guard at >= logicalNow.addingTimeInterval(660) else { return refusal("too_soon") }
        guard at <= logicalNow.addingTimeInterval(43200) else { return refusal("too_far") }
        let upBy = launch["next_wake"]["delay"]["up_by"].date
        if let upBy, at > upBy, data["force"].bool != true { return refusal("after_up_by") }
        let next = WakeDemoProjection.next(at: at, source: "delayed", now: logicalNow, calendar: wakeCalendar, upBy: upBy)
        let ran: [JSONValue] = !dry && running ? ["bedroom_sleep"] : []
        if !dry {
            alarmAt = nil; snoozeAt = nil
            if running {
                setting("sleep_mode", "on")
                let roles = model["config"]["roles"]
                for id in (roles["wake_lights"].array + roles["ring_lights"].array).compactMap(\.string) { warmLight(id, on: false, data: [:]) }
            }
            setting("wake_override", ISO.string(at)); setting("next_liftoff", ISO.string(at))
            emit("wake_delayed", fields: ["state": running ? "idle" : .string(state), "state_before": .string(state), "wake_at": .string(ISO.string(at)), "previous": .string(ISO.string(previous)), "next_wake": next])
        }
        return ["ok": true, "wake_at": .string(ISO.string(at)), "previous": .string(ISO.string(previous)), "state_before": .string(state), "ran": .array(ran), "warnings": []]
    }
    private func service(_ domain: String, _ service: String, _ body: JSONValue) throws {
        let ids = body["entity_id"].string.map { [$0] } ?? body["entity_id"].array.compactMap(\.string)
        for raw in ids {
            let id = resolve(raw); guard let value = entities[id] else { throw HAError.http(404) }
            switch domain {
            case "light": warmLight(id, on: service == "toggle" ? !value.isOn : service != "turn_off", data: body)
            case "scene":
                for (target, state) in fixture["ha"]["scenes"][id]["states"].object {
                    if target.hasPrefix("light.") { warmLight(target, on: state["state"].string != "off", data: ["brightness_pct": .number((state["brightness"].double ?? 255) / 255 * 100)]) }
                    else { set(target, state["state"].string ?? "off") }
                }
            case "climate":
                if service == "set_temperature", let target = body["temperature"].double { set(id, value.state, attributes: ["temperature": .number(target)]) }
                if service == "set_hvac_mode", let mode = body["hvac_mode"].string { set(id, mode) }
            case "vacuum":
                if service == "pause" { vacuumStarted = nil; set(id, "paused") }
                else if service == "return_to_base" { vacuumStarted = nil; vacuumReturnAt = max(Date.now, lastTick).addingTimeInterval(60); set(id, "returning", attributes: ["status": "Returning"]) }
                else {
                    vacuumRoute = service == "clean_rooms" ? body["rooms"].array.compactMap { room in fixture["commands"]["flightday/vacuum/rooms"][id]["rooms"].array.first { $0["id"] == room }?["name"].string } : nil
                    vacuumStarted = .now
                    set(id, "cleaning", attributes: ["status": .string("Cleaning · " + (vacuumRoute?.first ?? "Kitchen"))])
                }
            case "media_player":
                let state = service == "media_pause" ? "paused" : service == "turn_off" ? "off" : service == "media_play_pause" && value.state == "playing" ? "paused" : "playing"
                var attrs: [String: JSONValue] = [:]
                for key in ["volume_level", "is_volume_muted", "media_content_id", "media_content_type"] where !body[key].isNull { attrs[key] = body[key] }
                set(id, ["volume_set", "volume_mute"].contains(service) ? value.state : state, attributes: attrs)
            default: set(id, service == "toggle" ? (value.isOn ? "off" : "on") : service == "turn_off" ? "off" : "on")
            }
        }
    }
    public func request(_ path: String, method: String = "GET", body: JSONValue = .null) throws -> Data {
        try load(); tick()
        let route = String(path.split(separator: "?").first ?? "")
        if route == "config" { return fixture["config"].data }
        if route == "states" { return FlightDayV3Client.wireStates(Array(entities.values)).data }
        if route.hasPrefix("states/"), let value = entities[resolve(String(route.dropFirst(7)))] { return FlightDayV3Client.wireStates([value])[0].data }
        if route == "calendars" { return fixture["calendars"].data }
        if route.hasPrefix("calendars/") {
            let id = String(route.dropFirst(10))
            let rows = fixture["calendar_rows"][id]["events"].array.map { row -> JSONValue in var r = row.object; let key = row["all_day"].bool == true ? "date" : "dateTime"; r["start"] = .object([key: row["start"]]); r["end"] = .object([key: row["end"]]); return .object(r) }
            return JSONValue.array(rows).data
        }
        if route == "services/todo/get_items" { let id = body["entity_id"].string ?? ""; return JSONValue.object(["service_response": .object([id: fixture["todo"][id]])]).data }
        if route.hasPrefix("camera_proxy/") {
            let id = String(route.dropFirst(13)), name = entities[id]?["still"].string ?? "stills/front-door.svg"
            return try still(name)
        }
        if route.hasPrefix("services/flightday/") { return try extensionService(String(route.dropFirst(19)), body).data }
        if route.hasPrefix("services/") { let parts = route.split(separator: "/").map(String.init); guard parts.count == 3 else { throw HAError.http(404) }; try service(parts[1], parts[2], body); return Data("[]".utf8) }
        throw HAError.http(404)
    }
    private func still(_ name: String) throws -> Data {
        guard ["stills/front-door.svg", "stills/driveway.svg", "stills/robot-map.svg"].contains(name),
              let root = Bundle.main.url(forResource: "DemoHouse", withExtension: nil) ?? Bundle.module.url(forResource: "DemoHouse", withExtension: nil) else { throw HAError.http(404) }
        return try Data(contentsOf: root.appendingPathComponent(name))
    }
    public func command(_ body: JSONValue) throws -> JSONValue {
        try load()
        switch body["type"].string {
        case "flightday/info": return ["contract": 3, "contract_minor": 0, "version": "demo", "principal": fixture["principal"], "screen_id": fixture["this_screen"], "min_client": ["apple": "0"], "legacy_v2": false]
        case "flightday/model": return projectedModel()
        case "auth/current_user": return ["id": fixture["viewer_user_id"], "is_admin": false]
        case "flightday/screen/rotate":
            guard fixture["principal"].string == "screen" else { throw FlightDayCommandError("unauthorized") }
            guard let id = body["rotate_id"].string, UUID(uuidString: id) != nil else { throw FlightDayCommandError("invalid") }
            return ["access_token": "sample-rot", "rotate_id": .string(id)]
        case "get_states": return FlightDayV3Client.wireStates(Array(entities.values))
        case "get_config": return fixture["config"]
        case "get_services": return fixture["ha"]["services"]
        case "config/area_registry/list": return fixture["ha"]["areas"]
        case "config/device_registry/list": return fixture["ha"]["devices"]
        case "config/entity_registry/list": return fixture["ha"]["entities"]
        case "flightday/media/browse", "flightday/media/favorites", "flightday/vacuum/rooms":
            let type = body["type"].string ?? "", id = body["entity_id"].string ?? ""
            guard body["screen_id"].isNull else { throw FlightDayCommandError("invalid") }
            if fixture["principal"].string == "screen" { try authorizeControl(id) }
            if type == "flightday/vacuum/rooms", id != model["config"]["roles"]["vacuum"].string { throw FlightDayCommandError("policy_denied") }
            let result = fixture["commands"][type][id]
            guard !result.isNull else { throw FlightDayCommandError("policy_denied") }
            if type != "flightday/vacuum/rooms" {
                if let requested = body["media_content_id"].string, !requested.isEmpty, requested != result["media_content_id"].string {
                    guard let item = result["children"].array.first(where: { $0["media_content_id"].string == requested }) else { throw FlightDayCommandError("invalid") }
                    playCache.record(item, player: id, favorites: false, now: now()); return item
                }
                playCache.record(result, player: id, favorites: type.hasSuffix("/favorites"), now: now())
            }
            return result
        case "flightday/action": return try action(body["action"].string ?? "", data: body["data"])
        case "flightday/control", "call_service":
            if body["type"].string == "call_service", body["domain"].string == "flightday" { return try extensionService(body["service"].string ?? "", body["service_data"]) }
            let id = body["target"]["entity_id"].string ?? ""
            if body["type"].string == "flightday/control" {
                guard fixture["principal"].string == "screen" else { throw FlightDayCommandError("unauthorized") }
                try authorizeControl(id)
                if body["domain"].string == "climate" {
                    guard id == model["config"]["roles"]["thermostat"].string else { throw FlightDayCommandError("policy_denied") }
                    let timestamp = now()
                    guard lastClimateWrite.map({ timestamp.timeIntervalSince($0) >= 5 }) ?? true else { throw FlightDayCommandError("policy_denied", reason: "rate_limited") }
                    lastClimateWrite = timestamp
                }
                if body["domain"].string == "media_player", body["service"].string == "play_media",
                   !playCache.permits(player: id, content: body["data"]["media_content_id"].string ?? "", now: now()) {
                    throw FlightDayCommandError("policy_denied", reason: "media_not_browsed")
                }
                if body["domain"].string == "scene", fixture["ha"]["scenes"][id]["states"].isNull { throw FlightDayCommandError("policy_denied", reason: "scene_opaque") }
            } else if fixture["principal"].string == "screen" { throw FlightDayCommandError("unauthorized") }
            if body["domain"].string == "vacuum" {
                if body["service"].string == "send_command" { throw FlightDayCommandError("policy_denied") }
                if body["service"].string == "clean_rooms" {
                    let response = fixture["commands"]["flightday/vacuum/rooms"][id]
                    let allowed = Set(response["rooms"].array.compactMap { $0["id"].string })
                    let rooms = (body["type"].string == "call_service" ? body["service_data"] : body["data"])["rooms"].array
                    guard !response["adapter"].isNull else { throw FlightDayCommandError("policy_denied", reason: "no_adapter") }
                    guard !rooms.isEmpty, rooms.allSatisfy({ $0.string.map(allowed.contains) == true }) else { throw FlightDayCommandError("policy_denied") }
                }
            }
            var data = (body["type"].string == "call_service" ? body["service_data"] : body["data"]).object; data["entity_id"] = body["target"]["entity_id"]
            try service(body["domain"].string ?? "", body["service"].string ?? "", .object(data))
            if body["service"].string == "turn_off" {
                var next = model.object
                next["checks"] = .array(model["checks"].array.filter { $0["action"]["target"]["entity_id"].string != id || entities[id]?.state != "off" })
                model = .object(next); publishModel()
            }
            return [:]
        case "flightday/screen/prefs/get": return ["prefs": prefs]
        case "flightday/screen/prefs/set": prefs = body["prefs"]; return ["prefs": prefs]
        case "flightday/screen/heartbeat": return [:]
        case "flightday/config/update":
            guard body["base_revision"].int == model["revision"].int else { throw FlightDayCommandError("revision_conflict") }
            var value = model.object; value["config"] = Self.merge(model["config"], patch: body["patch"])
            _ = try V3RolesSource(model: .object(value))
            value["revision"] = .number(Double((model["revision"].int ?? 0) + 1))
            for (id, enabled) in body["patch"]["modules"].object where enabled.bool == true {
                if let missing = FlightDayIntegrationPolicy.missingRequirement(id, model: .object(value), states: entities) { throw FlightDayCommandError("module_requirements", reason: missing) }
            }
            value["integrations"] = .array(model["integrations"].array.map { integration in
                var row = integration.object; let id = integration["id"].string ?? ""
                if let enabled = value["config"]?["modules"][id].bool { row["enabled"] = .bool(enabled); row["status"] = .string(enabled ? "on" : "off") }
                return .object(row)
            })
            model = .object(value); publishModel()
            return ["revision": model["revision"], "model": projectedModel()]
        case "flightday/history/mornings": return []
        default: throw FlightDayCommandError("unknown_command")
        }
    }
    public func subscribe(_ body: JSONValue) throws -> AsyncThrowingStream<JSONValue, Error> {
        try load(); let type = body["type"].string ?? ""
        guard ["flightday/subscribe", "subscribe_entities"].contains(type) else { throw FlightDayCommandError("unauthorized") }
        let id = UUID(), pair = AsyncThrowingStream<JSONValue, Error>.makeStream()
        wireListeners[id] = (type, pair.continuation)
        if type == "flightday/subscribe" { pair.continuation.yield(["kind": "snapshot", "model": projectedModel(), "launch": model["launch"]]) }
        pair.continuation.onTermination = { _ in Task { await self.remove(id) } }
        if timer == nil { timer = Task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(1)); if Task.isCancelled { return }; self.tick() } } }
        return pair.stream
    }
    private func remove(_ id: UUID) { wireListeners[id] = nil; if wireListeners.isEmpty { timer?.cancel(); timer = nil } }
    private func extensionService(_ name: String, _ data: JSONValue) throws -> JSONValue {
        guard fixture["principal"].string != "screen" else { throw FlightDayCommandError("unauthorized") }
        model = try FlightDayExtensions.apply(name, data: data, to: model, now: logicalNow, provider: "user")
        publishModel()
        if data["icon"].string != nil, FlightDayIcons.symbol(for: data["icon"].string) == nil { return ["result": "ok", "warnings": ["icon_unknown"]] }
        return ["result": "ok"]
    }
    private func authorizeControl(_ id: String) throws {
        guard let screenID = fixture["this_screen"].string, let screen = model["config"]["screens"].array.first(where: { $0["id"].string == screenID }),
              screen["control"].string != "none", !model["config"]["roles"]["hidden"].array.compactMap(\.string).contains(id) else { throw FlightDayCommandError("policy_denied") }
        let registry = RoleRegistry(entities: fixture["ha"]["entities"].array, devices: fixture["ha"]["devices"].array, areas: fixture["ha"]["areas"].array)
        if screen["control"].string == "room", registry.area(of: id) != screen["area"].string {
            let ownTV = model["config"]["roles"]["tvs"].array.filter { $0["media_player"].string == screen["tv"].string && screen["tv"].string != nil }.flatMap { [$0["media_player"].string, $0["remote"].string, $0["streamer"].string].compactMap { $0 } }
            let bedroom = screen["area"].string == model["config"]["roles"]["bedroom"].string
            let ownSpeakers = bedroom ? [model["config"]["roles"]["sleep_speaker"].string, model["config"]["roles"]["alarm_speaker"].string].compactMap { $0 } : []
            guard (ownTV + ownSpeakers).contains(id) else { throw FlightDayCommandError("policy_denied") }
        }
    }
    private static func merge(_ original: JSONValue, patch: JSONValue) -> JSONValue {
        guard case .object(let fields) = patch else { return patch }
        var value = original.object
        for (key, item) in fields { if item.isNull { value[key] = nil } else { value[key] = merge(value[key] ?? .null, patch: item) } }
        return .object(value)
    }
    public func hub(_ path: String, body: JSONValue? = nil) throws -> JSONValue {
        try load()
        if path == "prefs" { if let body { prefs = body }; return prefs }
        let value = fixture["hub"]["/v1/" + path]
        guard !value.isNull else { throw HAError.protocolError("Demo feed unavailable") }; return value
    }
    public func cachedPayload(_ key: String) throws -> Data {
        try load()
        if key == "nws-alerts" { return JSONValue.object(["features": .array(fixture["weather"]["alerts"].array.map { row in var value = row.object; value["severity"] = .string(row["severity"].string?.capitalized ?? "Unknown"); return ["id": row["id"], "properties": .object(value)] })]).data }
        let snapshot = try DemoFixture.read("space/space-snapshot.json")
        let feed = ["ll2-launches": "launches", "ll2-events": "events", "ll2-astronauts": "astronauts", "ll2-expeditions": "astronauts", "snapi-articles": "news", "iss": "iss"][key] ?? key
        guard !snapshot[feed]["data"].isNull else { throw HAError.protocolError("Space snapshot unavailable") }; return snapshot[feed]["data"].data
    }
    /// Compatibility for package consumers; applications use DemoFlightDayClient's same v3 event reducer.
    public func events() async throws -> AsyncThrowingStream<HAEvent, Error> { try await DemoFlightDayClient(transport: self).events() }
}

public actor DemoFixtureWire: FlightDayWire {
    private let transport: DemoTransport
    public init(_ transport: DemoTransport) { self.transport = transport }
    public func command(_ payload: JSONValue) async throws -> JSONValue { try await transport.command(payload) }
    public func subscribe(_ payload: JSONValue) async throws -> AsyncThrowingStream<JSONValue, Error> { try await transport.subscribe(payload) }
    public func close() {}
}
