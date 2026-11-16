import Foundation
import os

/// Complete Roles v1 API config; optional values encode as explicit null.
public struct Roles: Codable, Sendable, Equatable {
    public var version: Int
    public var home: Home
    public var people: [Person]
    public var rooms: [Room]
    public var roles: Bindings
    public var screens: [Screen]
    public var modules: Modules
    public var countdowns: [Countdown]
    private enum CodingKeys: String, CodingKey { case version, home, people, rooms, roles, screens, modules, countdowns }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(home, forKey: .home)
        try c.encode(people, forKey: .people)
        try c.encode(rooms, forKey: .rooms)
        try c.encode(roles, forKey: .roles)
        try c.encode(screens, forKey: .screens)
        try c.encode(modules, forKey: .modules)
        try c.encode(countdowns, forKey: .countdowns)
    }
    public struct Home: Codable, Sendable, Equatable {
        public var name: String
        public var zone: String
        private enum CodingKeys: String, CodingKey { case name, zone }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(name, forKey: .name)
            try c.encode(zone, forKey: .zone)
        }
    }
    public struct Person: Codable, Sendable, Equatable {
        public var id: String
        public var person: String
        public var notify: String?
        public var wakes: Bool
        public var legacy_key: String?
        public var private_sources: [String]
        public var builder_desk: Bool
        private enum CodingKeys: String, CodingKey { case id, person, notify, wakes, legacy_key, private_sources, builder_desk }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(person, forKey: .person)
            try c.encode(notify, forKey: .notify)
            try c.encode(wakes, forKey: .wakes)
            try c.encode(legacy_key, forKey: .legacy_key)
            try c.encode(private_sources, forKey: .private_sources)
            try c.encode(builder_desk, forKey: .builder_desk)
        }
    }
    public struct Room: Codable, Sendable, Equatable {
        public var area: String
        public var kind: String
        private enum CodingKeys: String, CodingKey { case area, kind }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(area, forKey: .area)
            try c.encode(kind, forKey: .kind)
        }
    }
    public struct TV: Codable, Sendable, Equatable {
        public var media_player: String
        public var remote: String?
        public var streamer: String?
        public var area: String?
        public var extras: [String]
        private enum CodingKeys: String, CodingKey { case media_player, remote, streamer, area, extras }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(media_player, forKey: .media_player)
            try c.encode(remote, forKey: .remote)
            try c.encode(streamer, forKey: .streamer)
            try c.encode(area, forKey: .area)
            try c.encode(extras, forKey: .extras)
        }
    }
    public struct Camera: Codable, Sendable, Equatable {
        public var entity: String
        public var slot: String
        public var last_event: String?
        public var battery: Bool
        private enum CodingKeys: String, CodingKey { case entity, slot, last_event, battery }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(entity, forKey: .entity)
            try c.encode(slot, forKey: .slot)
            try c.encode(last_event, forKey: .last_event)
            try c.encode(battery, forKey: .battery)
        }
    }
    public struct RoomSensor: Codable, Sendable, Equatable {
        public var temperature: String
        public var humidity: String?
        public var area: String
        public var weight: Double
        private enum CodingKeys: String, CodingKey { case temperature, humidity, area, weight }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(temperature, forKey: .temperature)
            try c.encode(humidity, forKey: .humidity)
            try c.encode(area, forKey: .area)
            try c.encode(weight, forKey: .weight)
        }
    }
    public struct GoodnightOff: Codable, Sendable, Equatable {
        public var lights: Selection
        public var switches: [String]
        public var media: Selection
        public var `except`: [String]
        private enum CodingKeys: String, CodingKey { case lights, switches, media, `except` }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(lights, forKey: .lights)
            try c.encode(switches, forKey: .switches)
            try c.encode(media, forKey: .media)
            try c.encode(`except`, forKey: .except)
        }
    }
    public struct Bindings: Codable, Sendable, Equatable {
        public var bedroom: String?
        public var sleep_speaker: String?
        public var alarm_speaker: String?
        public var sleep_sound_on: String
        public var wake_lights: [String]
        public var ring_lights: [String]
        public var goodnight_off: GoodnightOff
        public var thermostat: String?
        public var thermostat_sensor: String?
        public var indoor_temperature: [RoomSensor]
        public var weather: [String]
        public var weather_feels_like: String?
        public var agenda_calendars: [String]
        public var wake_rule_calendars: [String]
        public var wake_rule_due: Bool
        public var due: [String]
        public var vacuum: String?
        public var vacuum_map: String?
        public var cameras: [Camera]
        public var doorbell: String?
        public var security: String?
        public var tvs: [TV]
        public var ai: String?
        public var hidden: [String]
        private enum CodingKeys: String, CodingKey { case bedroom, sleep_speaker, alarm_speaker, sleep_sound_on, wake_lights, ring_lights, goodnight_off, thermostat, thermostat_sensor, indoor_temperature, weather, weather_feels_like, agenda_calendars, wake_rule_calendars, wake_rule_due, due, vacuum, vacuum_map, cameras, doorbell, security, tvs, ai, hidden }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(bedroom, forKey: .bedroom)
            try c.encode(sleep_speaker, forKey: .sleep_speaker)
            try c.encode(alarm_speaker, forKey: .alarm_speaker)
            try c.encode(sleep_sound_on, forKey: .sleep_sound_on)
            try c.encode(wake_lights, forKey: .wake_lights)
            try c.encode(ring_lights, forKey: .ring_lights)
            try c.encode(goodnight_off, forKey: .goodnight_off)
            try c.encode(thermostat, forKey: .thermostat)
            try c.encode(thermostat_sensor, forKey: .thermostat_sensor)
            try c.encode(indoor_temperature, forKey: .indoor_temperature)
            try c.encode(weather, forKey: .weather)
            try c.encode(weather_feels_like, forKey: .weather_feels_like)
            try c.encode(agenda_calendars, forKey: .agenda_calendars)
            try c.encode(wake_rule_calendars, forKey: .wake_rule_calendars)
            try c.encode(wake_rule_due, forKey: .wake_rule_due)
            try c.encode(due, forKey: .due)
            try c.encode(vacuum, forKey: .vacuum)
            try c.encode(vacuum_map, forKey: .vacuum_map)
            try c.encode(cameras, forKey: .cameras)
            try c.encode(doorbell, forKey: .doorbell)
            try c.encode(security, forKey: .security)
            try c.encode(tvs, forKey: .tvs)
            try c.encode(ai, forKey: .ai)
            try c.encode(hidden, forKey: .hidden)
        }
    }
    public struct Screen: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        public var kind: String
        public var platform: String
        public var area: String?
        public var tv: String?
        public var night: String
        public var alarm: Bool
        public var control: Control
        public var wakes_person: String?
        public var legacy_id: String?
        public enum Control: String, Codable, Sendable { case none, room, house }
        private enum CodingKeys: String, CodingKey { case id, name, kind, platform, area, tv, night, alarm, control, wakes_person, legacy_id }
        public init(id: String, name: String, kind: String, platform: String, area: String?, tv: String? = nil,
                    night: String, alarm: Bool, control: Control, wakes_person: String?, legacy_id: String?) {
            self.id = id; self.name = name; self.kind = kind; self.platform = platform; self.area = area; self.tv = tv
            self.night = night; self.alarm = alarm; self.control = control; self.wakes_person = wakes_person; self.legacy_id = legacy_id
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
            kind = try c.decode(String.self, forKey: .kind); platform = try c.decode(String.self, forKey: .platform)
            area = try c.decodeIfPresent(String.self, forKey: .area)
            // Required nullable: an explicit null turns the association off; absence is a contract error.
            tv = try c.decode(String?.self, forKey: .tv)
            night = try c.decode(String.self, forKey: .night); alarm = try c.decode(Bool.self, forKey: .alarm)
            control = try c.decode(Control.self, forKey: .control)
            wakes_person = try c.decodeIfPresent(String.self, forKey: .wakes_person)
            legacy_id = try c.decodeIfPresent(String.self, forKey: .legacy_id)
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(kind, forKey: .kind)
            try c.encode(platform, forKey: .platform)
            try c.encode(area, forKey: .area)
            try c.encode(tv, forKey: .tv)
            try c.encode(night, forKey: .night)
            try c.encode(alarm, forKey: .alarm)
            try c.encode(control, forKey: .control)
            try c.encode(wakes_person, forKey: .wakes_person)
            try c.encode(legacy_id, forKey: .legacy_id)
        }
    }
    public struct Modules: Codable, Sendable, Equatable {
        public var launch_alarm: Bool
        public var goodnight: Bool
        public var comfort_schedule: Bool
        public var smart_comfort: Bool
        public var space: Bool
        public var cameras: Bool
        public var vacuum: Bool
        public var countdowns: Bool
        public var builder_desk: Bool
        public var ai_brief: Bool
        public var flight_plan: Bool
        public var weather: Bool
        public var room_sensors: Bool
        public var house_check: Bool
        public var morrowdock: Bool
        public var extensions: [String: Bool] = [:]
        private struct Key: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            launch_alarm = try c.decode(Bool.self, forKey: Key(stringValue: "launch_alarm")!)
            goodnight = try c.decode(Bool.self, forKey: Key(stringValue: "goodnight")!)
            comfort_schedule = try c.decode(Bool.self, forKey: Key(stringValue: "comfort_schedule")!)
            smart_comfort = try c.decode(Bool.self, forKey: Key(stringValue: "smart_comfort")!)
            space = try c.decode(Bool.self, forKey: Key(stringValue: "space")!)
            cameras = try c.decode(Bool.self, forKey: Key(stringValue: "cameras")!)
            vacuum = try c.decode(Bool.self, forKey: Key(stringValue: "vacuum")!)
            countdowns = try c.decode(Bool.self, forKey: Key(stringValue: "countdowns")!)
            builder_desk = try c.decode(Bool.self, forKey: Key(stringValue: "builder_desk")!)
            ai_brief = try c.decode(Bool.self, forKey: Key(stringValue: "ai_brief")!)
            flight_plan = try c.decode(Bool.self, forKey: Key(stringValue: "flight_plan")!)
            weather = try c.decode(Bool.self, forKey: Key(stringValue: "weather")!)
            room_sensors = try c.decode(Bool.self, forKey: Key(stringValue: "room_sensors")!)
            house_check = try c.decode(Bool.self, forKey: Key(stringValue: "house_check")!)
            morrowdock = try c.decode(Bool.self, forKey: Key(stringValue: "morrowdock")!)
            for key in c.allKeys where key.stringValue.hasPrefix("x_") { extensions[key.stringValue] = try c.decode(Bool.self, forKey: key) }
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(launch_alarm, forKey: Key(stringValue: "launch_alarm")!)
            try c.encode(goodnight, forKey: Key(stringValue: "goodnight")!)
            try c.encode(comfort_schedule, forKey: Key(stringValue: "comfort_schedule")!)
            try c.encode(smart_comfort, forKey: Key(stringValue: "smart_comfort")!)
            try c.encode(space, forKey: Key(stringValue: "space")!)
            try c.encode(cameras, forKey: Key(stringValue: "cameras")!)
            try c.encode(vacuum, forKey: Key(stringValue: "vacuum")!)
            try c.encode(countdowns, forKey: Key(stringValue: "countdowns")!)
            try c.encode(builder_desk, forKey: Key(stringValue: "builder_desk")!)
            try c.encode(ai_brief, forKey: Key(stringValue: "ai_brief")!)
            try c.encode(flight_plan, forKey: Key(stringValue: "flight_plan")!)
            try c.encode(weather, forKey: Key(stringValue: "weather")!)
            try c.encode(room_sensors, forKey: Key(stringValue: "room_sensors")!)
            try c.encode(house_check, forKey: Key(stringValue: "house_check")!)
            try c.encode(morrowdock, forKey: Key(stringValue: "morrowdock")!)
            for (key, value) in extensions { try c.encode(value, forKey: Key(stringValue: key)!) }
        }
    }
    public struct Countdown: Codable, Sendable, Equatable {
        public var id: String
        public var title: String
        public var date: String
        public var show: [String]
        private enum CodingKeys: String, CodingKey { case id, title, date, show }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(title, forKey: .title)
            try c.encode(date, forKey: .date)
            try c.encode(show, forKey: .show)
        }
    }
    private static let emptyJSON = #"{"version":1,"home":{"name":"House","zone":"zone.home"},"people":[],"rooms":[],"roles":{"bedroom":null,"sleep_speaker":null,"alarm_speaker":null,"sleep_sound_on":"screens","wake_lights":[],"ring_lights":[],"goodnight_off":{"lights":"none","switches":[],"media":"none","except":[]},"thermostat":null,"thermostat_sensor":null,"indoor_temperature":[],"weather":["open_meteo"],"weather_feels_like":null,"agenda_calendars":[],"wake_rule_calendars":[],"wake_rule_due":false,"due":[],"vacuum":null,"vacuum_map":null,"cameras":[],"doorbell":null,"security":null,"tvs":[],"ai":null,"hidden":[]},"screens":[],"modules":{"launch_alarm":true,"goodnight":true,"comfort_schedule":false,"smart_comfort":false,"space":true,"cameras":false,"vacuum":false,"countdowns":true,"builder_desk":false,"ai_brief":false,"flight_plan":false,"weather":true,"room_sensors":false,"house_check":false,"morrowdock":false},"countdowns":[]}"#
    public static var empty: Roles { try! JSONDecoder().decode(Roles.self, from: Data(emptyJSON.utf8)) }
    public enum Selection: Codable, Sendable, Equatable {
        case all, none, entities([String])
        public init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let ids = try? c.decode([String].self) { self = .entities(ids) }
            else { switch try c.decode(String.self) {
            case "all": self = .all
            case "none": self = .none
            default: throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid selection")
            } }
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self { case .all: try c.encode("all"); case .none: try c.encode("none"); case .entities(let ids): try c.encode(ids) }
        }
    }
    public static func decode(_ data: Data) throws -> Roles {
        let value = try JSONValue.parse(data)
        guard value["version"] == 1 else { throw RoleError.invalid("Update Flight Day") }
        guard let url = Bundle.module.url(forResource: "roles.v1.schema", withExtension: "json") else { throw RoleError.invalid("Roles schema unavailable") }
        let schema = try JSONValue.parse(Data(contentsOf: url))
        try RoleSchema.validate(value, schema: schema, root: schema)
        var config = try JSONDecoder().decode(Roles.self, from: data)
        config.roles.weather = config.roles.weather.filter { $0 != "open_meteo" } + ["open_meteo"]
        if config.roles.sleep_sound_on == "speaker", config.roles.sleep_speaker == nil, config.roles.alarm_speaker == nil {
            config.roles.sleep_sound_on = "screens"
        }
        return config
    }
    public func screen(_ id: String) -> Screen? { screens.first { $0.id == id || $0.legacy_id == id } }
    public func isBedroomScreen(_ id: String) -> Bool {
        guard let bedroom = roles.bedroom else { return false }
        return screen(id)?.area == bedroom
    }
    public func crewIDs(_ wire: String?) -> Set<String> {
        guard let wire, !["both", "everyone"].contains(wire) else { return Set(people.filter(\.wakes).map(\.id)) }
        return Set(people.filter { $0.id == wire || $0.legacy_key == wire }.map(\.id))
    }
    public func privateSources(excluding crew: Set<String>) -> Set<String> { Set(people.filter { !crew.contains($0.id) }.flatMap(\.private_sources)) }
    public func showsBuilderDesk(crew: Set<String>?, quiet: Bool) -> Bool {
        #if FLIGHTDAY_HOUSE

        return modules.builder_desk && (!quiet || people.contains { $0.builder_desk && (crew ?? []).contains($0.id) })
    
    
        #else
        return false
        #endif
    }
    public func wakeLights(quiet: Bool, registry: RoleRegistry) -> [String] {
        roles.wake_lights.filter { !quiet || roles.bedroom == nil || registry.area(of: $0) != roles.bedroom }
    }
    public func ringLights(quiet: Bool) -> [String] { quiet ? [] : roles.ring_lights }
    public func alarmScreens(crew: Set<String>, quiet: Bool) -> [Screen] {
        screens.filter { screen in
            if quiet { return screen.wakes_person.map { crew.contains($0) } ?? false }
            return screen.alarm
        }
    }
}
public enum RoleError: Error { case invalid(String) }

/// The fields needed for exact Tier 1 scoring, including platform, device model and area inheritance.
public struct RoleRegistry: Sendable, Equatable {
    public var entities: [String: JSONValue] = [:]
    public var devices: [String: JSONValue] = [:]
    public var areas: [String: JSONValue] = [:]
    public init() {}
    public init(entities: [JSONValue], devices: [JSONValue], areas: [JSONValue]) {
        self.entities = Dictionary(entities.compactMap { v in v["entity_id"].string.map { ($0, v) } }, uniquingKeysWith: { _, b in b })
        self.devices = Dictionary(devices.compactMap { v in v["id"].string.map { ($0, v) } }, uniquingKeysWith: { _, b in b })
        self.areas = Dictionary(areas.compactMap { v in v["area_id"].string.map { ($0, v) } }, uniquingKeysWith: { _, b in b })
    }
    public func area(of id: String) -> String? { entities[id]?["area_id"].string ?? device(of: id)?["area_id"].string }
    public func device(of id: String) -> JSONValue? { entities[id]?["device_id"].string.flatMap { devices[$0] } }
    public func sameDevice(_ a: String, _ b: String) -> Bool {
        guard let id = entities[a]?["device_id"].string else { return false }
        return entities[b]?["device_id"].string == id
    }
    public func platform(_ id: String) -> String { entities[id]?["platform"].string ?? "" }
    public func eligible(_ id: String, hidden: Set<String>) -> Bool {
        guard !hidden.contains(id), platform(id) != "flightday" else { return false }
        let value = entities[id] ?? .null
        return ["disabled_by", "hidden_by", "entity_category"].allSatisfy { value[$0].isNull }
    }
}

/// Data only: FE-A3 will deliver v3 snapshots via flightday/subscribe, actions/control through its own transport.
public protocol RolesSource: Sendable {
    var config: Roles { get }
    var entityKeys: [String: String] { get }
    var lists: [String: [String]] { get }
    var labels: [String: String] { get }
}
public extension RolesSource { var labels: [String: String] { [:] } }
public struct LocalRolesSource: RolesSource {
    public let config: Roles
    public let entityKeys: [String: String]
    public let lists: [String: [String]]
    public let labels: [String: String]
    public init(config: Roles, entityKeys: [String: String] = [:], lists: [String: [String]] = [:], labels: [String: String] = [:]) {
        self.config = config; self.entityKeys = entityKeys; self.lists = lists; self.labels = labels
    }
}
public struct V3RolesSource: RolesSource {
    public let config: Roles
    public let entityKeys: [String: String]
    public let lists: [String: [String]]
    public let labels: [String: String]
    public init(model: JSONValue) throws {
        // Screen projections omit notify/legacy_key; restore explicit null, never a customer id.
        var c = model["config"].object
        c["people"] = .array((c["people"]?.array ?? []).map { p in
            var v = p.object
            if v["notify"] == nil { v["notify"] = .null }
            if v["legacy_key"] == nil { v["legacy_key"] = .null }
            return .object(v)
        })
        config = try Roles.decode(JSONValue.object(c).data)
        entityKeys = model["entities"].object.compactMapValues(\.string)
        lists = model["lists"].object.mapValues { $0.array.compactMap(\.string) }
        labels = Dictionary(config.people.compactMap { person in
            model["people"][person.id]["name"].string.map { (person.person, $0) }
        }, uniquingKeysWith: { _, new in new })
    }
}

/// Connection-scoped accepted config. Local suggestions never silently install themselves.
public enum RolesStore {
    @TaskLocal public static var scopedSource: (any RolesSource)?
    private static let state = OSAllocatedUnfairLock<any RolesSource>(initialState: LocalRolesSource(config: .empty))
    public static var usesV3Model: Bool { scopedSource.map { $0 is V3RolesSource } ?? state.withLock { $0 is V3RolesSource } }
    public static var current: Roles { scopedSource?.config ?? state.withLock { $0.config } }
    public static func entity(_ key: String) -> String? { if let source = scopedSource { return source.entityKeys[key] }; return state.withLock { $0.entityKeys[key] } }
    public static func list(_ key: String) -> [String]? { if let source = scopedSource { return source.lists[key] }; return state.withLock { $0.lists[key] } }
    public static func install(_ source: any RolesSource) { names.withLock { $0 = [:] }; state.withLock { $0 = source } }
    private static let privateMetadata = OSAllocatedUnfairLock<JSONValue>(initialState: .null)
    public static var legacyCrewKeys: [String] { scopedSource == nil && state.withLock({ $0 is LocalRolesSource }) ? privateMetadata.withLock { $0["legacy_labels"].object.keys.sorted() } : [] }
    public static func legacyLabel(_ key: String) -> String? { legacyCrewKeys.contains(key) ? privateMetadata.withLock { $0["legacy_labels"][key].string } : nil }
    public static func weatherName(_ key: String) -> String? { scopedSource?.labels[key] ?? privateMetadata.withLock { $0["weather_names"][key].string } }
    private static let names = OSAllocatedUnfairLock<[String: String]>(initialState: [:])
    public static func observe(_ values: [HAEntity]) { names.withLock { names in for value in values { names[value.entityID] = value.name } } }
    public static func personName(_ person: Roles.Person) -> String {
        if let scopedSource { return scopedSource.labels[person.person] ?? "Person" }
        let source = state.withLock { $0.labels[person.person] }
        return source ?? names.withLock { $0[person.person] } ?? "Person"
    }
    public static func demoConfig(fixture: JSONValue) throws -> Roles {
        if !fixture["model"]["config"].isNull { return try V3RolesSource(model: fixture["model"]).config }
        if !fixture["roles_config"].isNull { return try Roles.decode(fixture["roles_config"].data) }
        guard let url = Bundle.module.url(forResource: "roles-demo-provisional", withExtension: "json") else { return .empty }
        return try Roles.decode(Data(contentsOf: url))
    }
    public static func activate(origin: URL) {
        if origin.host == "demo.invalid" {
            let config = (try? DemoHouse.fixture()).flatMap { try? demoConfig(fixture: $0) } ?? .empty
            install(LocalRolesSource(config: config)); return
        }
        privateMetadata.withLock { $0 = .null }
        #if FLIGHTDAY_HOUSE
        let saved = Keychain.get("roles.v1")
        #else
        let saved: Data? = nil
        #endif
        #if FLIGHTDAY_HOUSE && FLIGHTDAY_BUNDLED_HOUSE_ROLES
        let bundled = Bundle.module.url(forResource: "house-roles.private", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
        #else
        let bundled: Data? = nil
        #endif
        guard let data = saved ?? bundled, let envelope = try? JSONValue.parse(data),
              envelope["origin"].string?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == origin.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
              let config = try? Roles.decode(envelope["config"].data) else { install(LocalRolesSource(config: .empty)); return }
        privateMetadata.withLock { $0 = envelope }
        install(LocalRolesSource(config: config))
    }
}
extension Dictionary where Key == String, Value == HAEntity {
    public subscript(role id: String?) -> HAEntity? { id.flatMap { self[$0] } }
}
