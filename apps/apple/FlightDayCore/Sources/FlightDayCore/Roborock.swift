import Foundation

public struct RoborockRoom: Identifiable, Sendable, Equatable {
    public let id: Int
    public let name: String
}

public struct Roborock: Sendable {
    public static var entityID: String { RolesStore.current.roles.vacuum ?? "" }
    public static var mapID: String { RolesStore.current.roles.vacuum_map ?? "" }
    public let entities: [String: HAEntity]
    public let connected: Bool
    public let rooms: [RoborockRoom]
    public let registry: RoleRegistry
    public init(entities: [String: HAEntity], connected: Bool, rooms: [RoborockRoom] = [], registry: RoleRegistry = RoleRegistry()) {
        self.entities = entities; self.connected = connected; self.rooms = rooms; self.registry = registry
    }
    public var available: Bool { RolesStore.current.modules.vacuum && connected && entities[Self.entityID].map { !$0.isUnavailable } == true }
    public func sensor(_ suffix: String) -> HAEntity? { entities.values.sorted { $0.entityID < $1.entityID }.first { $0.domain == "sensor" && registry.sameDevice(Self.entityID, $0.entityID) && $0.entityID.hasSuffix("_" + suffix) } }
    public var status: String { sensor("status").flatMap { $0.isUnavailable ? nil : $0.state } ?? entities[Self.entityID]?.state ?? "unavailable" }
    public var battery: Double? { entities[Self.entityID]?["battery_level"].double ?? sensor("battery").flatMap { $0.isUnavailable ? nil : Double($0.state) }.flatMap { (0...100).contains($0) ? $0 : nil } }
    public var errors: [String] {
        [sensor("vacuum_error"), sensor("dock_dock_error")].compactMap { item in
            guard let item, !item.isUnavailable, !["none", "ok", "0"].contains(item.state.lowercased()) else { return nil }
            return item.state.replacingOccurrences(of: "_", with: " ")
        }
    }
    public var homeLine: String? {
        guard available else { return nil }
        if !errors.isEmpty || status == "error" { return "Roborock · Stuck · " + (errors.isEmpty ? "Needs a hand" : errors.joined(separator: " · ")) }
        if status.contains("return") || entities[Self.entityID]?.state == "returning" { return "Roborock · Returning to dock…" }
        if ["cleaning", "mopping", "mapping", "going_to_target", "docking", "starting"].contains(where: status.contains) { return "Roborock · Cleaning…" }
        return nil
    }
    public var maintenance: [(id: String, label: String, hours: Double?)] {
        [("main_brush_time_left", "Main brush"), ("side_brush_time_left", "Side brush"), ("filter_time_left", "Filter"), ("sensor_time_left", "Sensors"), ("dock_strainer_time_left", "Strainer")].map { id, label in
            guard let item = sensor(id), !item.isUnavailable, let value = Double(item.state), value.isFinite else { return (id, label, nil) }
            let divisor: Double?
            switch item["unit_of_measurement"].string { case "h": divisor = 1; case "min": divisor = 60; case "s": divisor = 3600; default: divisor = nil }
            return (id, label, divisor.map { value / $0 })
        }
    }
    public static func readRooms(_ response: JSONValue) -> [RoborockRoom] {
        let root = response["response"].isNull ? response : response["response"]
        guard let map = root[entityID]["maps"].array.first(where: { $0["flag"].double == 0 }) else { return [] }
        let values = map["rooms"].object.compactMap { key, value -> (Int, String)? in
            guard !key.isEmpty, key.allSatisfy(\.isNumber), let id = Int(key), id > 0, let name = value.string, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (id, name)
        }
        return values.map { id, name in RoborockRoom(id: id, name: values.filter { $0.1 == name }.count > 1 ? "\(name) · room \(id)" : name) }.sorted { $0.id < $1.id }
    }
    public func command(_ action: String, room: Int? = nil) -> HAServiceCall? {
        let routes: [String: (String, Int)] = ["start": ("start", 8192), "pause": ("pause", 4), "dock": ("return_to_base", 16), "room": ("send_command", 256)]
        guard available, let route = routes[action], let features = entities[Self.entityID]?["supported_features"].double,
              features.isFinite, (0...Double(Int32.max)).contains(features), Int(features) & route.1 != 0 else { return nil }
        var data: [String: JSONValue] = [:]
        if action == "room" {
            guard let room, rooms.contains(where: { $0.id == room }) else { return nil }
            data = ["command": "app_segment_clean", "params": [["segments": [.number(Double(room))], "repeat": 1]]]
        }
        return HAServiceCall(domain: "vacuum", service: route.0, entity: Self.entityID, data: data)
    }
}
