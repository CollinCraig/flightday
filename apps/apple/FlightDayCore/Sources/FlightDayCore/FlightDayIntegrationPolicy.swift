import Foundation

/// A check can offer a bounded, explicit device gesture. It cannot call a script or control climate.
public struct FlightDayCheckAction: Sendable, Equatable {
    public let label: String
    public let domain: String
    public let service: String
    public let entityID: String
    public let data: JSONValue
    public init?(_ raw: JSONValue) {
        guard let label = raw["label"].string, !label.isEmpty, label.count <= 24,
              let domain = raw["domain"].string, let service = raw["service"].string,
              let entity = raw["target"]["entity_id"].string, entity.hasPrefix(domain + ".") else { return nil }
        let allowed: [String: Set<String>] = [
            "light": ["turn_on", "turn_off", "toggle"], "switch": ["turn_on", "turn_off", "toggle"],
            "scene": ["turn_on"],
            "media_player": ["media_stop", "media_play", "media_pause", "media_play_pause", "media_next_track", "media_previous_track", "volume_set", "volume_mute", "turn_on", "turn_off", "select_source", "play_media"],
            "vacuum": ["start", "pause", "return_to_base", "locate", "clean_rooms"]]
        guard allowed[domain]?.contains(service) == true else { return nil }
        self.label = FlightDayModel.Line.plain(label, limit: 24); self.domain = domain; self.service = service; entityID = entity
        var data = raw["data"].object
        for key in ["entity_id", "target", "by", "screen_id", "area_id", "device_id"] { data[key] = nil }
        self.data = .object(data)
    }
}

public enum FlightDayIntegrationPolicy {
    /// Core integrations never need a device role. This message is guidance; HA still validates each write.
    public static func missingRequirement(_ id: String, model: JSONValue, states: [String: HAEntity] = [:]) -> String? {
        let roles = model["config"]["roles"]
        switch id {
        case "comfort_schedule", "smart_comfort":
            guard let thermostat = roles["thermostat"].string else { return "Choose a thermostat" }
            if id == "smart_comfort", roles["indoor_temperature"].array.isEmpty, states[thermostat]?["current_temperature"].double == nil { return "Choose an indoor temperature reading" }
        case "cameras": if roles["cameras"].array.isEmpty { return "Add a camera" }
        case "vacuum": if roles["vacuum"].isNull { return "Add a vacuum" }
        case "room_sensors": if roles["indoor_temperature"].array.isEmpty { return "Add room readings" }
        case "ai_brief", "flight_plan": if roles["ai"].isNull { return "Choose an AI model in Home Assistant" }
        case "builder_desk": if model["hub"].isNull { return "Connect a hub with usage data" }
        default: break
        }
        return nil
    }
}
