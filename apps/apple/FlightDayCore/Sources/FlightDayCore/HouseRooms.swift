import Foundation

/// Pure HC-W1 projection. Cameras without an area remain rail-only; readings are never inferred.
public struct HouseRooms: Sendable {
    public struct Device: Identifiable, Sendable {
        public let id: String
        public let kind: String
        public let name: String
        public let shortName: String
        public let state: String?
        public let on: Bool
        public let level: Double
    }
    public struct Reading: Sendable {
        public let temperature: String?
        public let humidity: String?
        public let atThermostat: Bool
    }
    public struct Room: Identifiable, Sendable {
        public var id: String { area ?? "whole-house" }
        public let area: String?
        public let name: String
        public let outdoor: Bool
        public var devices: [Device] = []
        public var lights: [Device] = []
        public var readings: [Reading] = []
        public var lit = false
        public var strength = 0
        public var cardLights: [Device] { Array(lights.prefix(3)) }
        public var cardDevices: [Device] { Array(devices.filter { !["light", "switch"].contains($0.kind) }.prefix(2)) }
        /// Climate and security already have dedicated vitals above the room cards.
        public var boardDevices: [Device] { devices.filter { !["light", "switch", "climate", "alarm_control_panel"].contains($0.kind) } }
        public var boardReadings: [Reading] { readings.filter { !$0.atThermostat } }
        public var overflow: Int { devices.count - cardLights.count - cardDevices.count }
    }
    public let rooms: [Room]
    public let rail: [Device]
    public let scenes: [String]

    public static func shortName(_ name: String, room: String, fallback: String) -> String {
        guard !room.isEmpty else { return name.first.map { String($0).uppercased() + name.dropFirst() } ?? fallback }
        let pattern = "(^|[^\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: room) + "(?=$|[^\\p{L}\\p{N}])"
        let stripped = name.replacingOccurrences(of: pattern, with: "$1", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n:–—-"))
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return stripped.first.map { String($0).uppercased() + stripped.dropFirst() } ?? fallback
    }

    public init(model: JSONValue, states: [String: HAEntity], areas: [JSONValue] = []) {
        let c = model["config"].isNull ? model : model["config"], info = model["entity_info"]
        let roles = c["roles"]
        var rooms: [Room] = []
        for r in c["rooms"].array {
            guard let area = r["area"].string, !area.isEmpty, !rooms.contains(where: { $0.area == area }) else { continue }
            let label = r["name"].string ?? model["rooms"][area]["name"].string ?? areas.first(where: { $0["area_id"].string == area })?["name"].string ?? area.replacingOccurrences(of: "_", with: " ").prefix(1).uppercased() + area.replacingOccurrences(of: "_", with: " ").dropFirst()
            rooms.append(Room(area: area, name: label, outdoor: r["kind"].string == "outdoor"))
        }
        var whole = Room(area: nil, name: "Whole house", outdoor: false), rail: [Device] = []
        var inventory: [(String, String)] = [], seen: Set<String> = []
        func add(_ id: String?, _ kind: String) {
            guard let id, id.contains("."), seen.insert(id).inserted else { return }; inventory.append((id, kind))
        }
        for id in model["lists"]["lights"].array.compactMap(\.string) {
            let domain = String(id.prefix { $0 != "." }); if ["light", "switch"].contains(domain) { add(id, domain) }
        }
        for (list, kind) in [("speakers", "speaker"), ("tvs", "tv")] { for id in model["lists"][list].array { add(id.string, kind) } }
        add(roles["vacuum"].string, "vacuum")
        for camera in roles["cameras"].array { add(camera.string ?? camera["entity"].string ?? camera["camera"].string, "camera") }
        add(roles["thermostat"].string, "climate"); add(roles["security"].string, "alarm_control_panel")
        let types = ["light": "Light", "switch": "Plug", "speaker": "Speaker", "tv": "TV", "vacuum": "Vacuum", "camera": "Camera", "climate": "Thermostat", "alarm_control_panel": "Alarm"]
        for (id, kind) in inventory {
            let index = rooms.firstIndex { $0.area == info[id]["area_id"].string }
            let s = states[id], fallback = types[kind] ?? kind
            let name = info[id]["name"].string ?? s?["friendly_name"].string ?? fallback
            let on = s?.state == "on"
            var level = 0.0
            if on {
                if kind == "switch" { level = 100 }
                else if case .number(let b) = s?["brightness"], b.isFinite { level = max(0, min(100, b / 255 * 100)) }
                else { level = 100 }
            }
            let device = Device(id: id, kind: kind, name: name, shortName: Self.shortName(name, room: index.map { rooms[$0].name } ?? "", fallback: fallback), state: s?.state, on: on, level: level)
            if kind == "camera" { rail.append(device); if index == nil { continue } }
            func append(_ room: inout Room) {
                room.devices.append(device)
                if ["light", "switch"].contains(kind) {
                    room.lights.append(device)
                    if on { room.lit = true; room.strength = max(room.strength, max(25, Int((level / 25).rounded()) * 25)) }
                }
            }
            if let index { append(&rooms[index]) } else { append(&whole) }
        }
        for reading in roles["indoor_temperature"].array {
            let area = reading["area"].string ?? reading["temperature"].string.flatMap { info[$0]["area_id"].string }
            if let index = rooms.firstIndex(where: { $0.area == area }) { rooms[index].readings.append(Reading(temperature: reading["temperature"].string, humidity: reading["humidity"].string, atThermostat: false)) }
        }
        if let thermostat = roles["thermostat"].string, let index = rooms.firstIndex(where: { $0.area == info[thermostat]["area_id"].string }) {
            rooms[index].readings.insert(Reading(temperature: thermostat, humidity: nil, atThermostat: true), at: 0)
        }
        if !whole.devices.isEmpty { rooms.append(whole) }
        let order = ["speaker", "tv", "vacuum", "camera", "climate", "alarm_control_panel"]
        for i in rooms.indices {
            rooms[i].lights.sort { $0.on && !$1.on }
            rooms[i].devices.sort { (order.firstIndex(of: $0.kind) ?? -1) < (order.firstIndex(of: $1.kind) ?? -1) }
        }
        self.rooms = rooms; self.rail = rail; scenes = model["lists"]["scenes"].array.compactMap(\.string)
    }

    /// House fixes never run scenes, climate, security, or ambiguous group targets.
    public static func safeFix(_ action: JSONValue) -> Bool {
        let domain = action["domain"].string, service = action["service"].string
        guard let domain, let id = action["target"]["entity_id"].string, id.hasPrefix(domain + "."), action["data"].object.isEmpty else { return false }
        return (["light", "switch"].contains(domain) && service == "turn_off") || (domain == "media_player" && service == "media_stop")
    }
}
