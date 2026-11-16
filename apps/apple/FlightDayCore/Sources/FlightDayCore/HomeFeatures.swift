import Foundation

public enum HouseCommand {
    public static func warmLight(_ entity: HAEntity, brightness: Int? = nil) -> HAServiceCall? {
        guard entity.domain == "light", !entity.isUnavailable else { return nil }
        var data: [String: JSONValue] = [:]
        if let kelvin = entity["min_color_temp_kelvin"].double, kelvin.isFinite, kelvin > 0 {
            data["color_temp_kelvin"] = .number(kelvin)
        } else if let mireds = entity["max_mireds"].double, mireds.isFinite, mireds > 0 {
            data["color_temp_kelvin"] = .number((1_000_000 / mireds).rounded())
        }
        if let brightness { data["brightness_pct"] = .number(Double(min(100, max(0, brightness)))) }
        return HAServiceCall(domain: "light", service: "turn_on", entity: entity.entityID, data: data)
    }
    public static func mode(_ mode: String, entity: HAEntity) -> HAServiceCall? {
        guard entity.domain == "climate", !entity.isUnavailable, ["off", "heat", "cool"].contains(mode), entity["hvac_modes"].array.compactMap(\.string).contains(mode) else { return nil }
        return HAServiceCall(domain: "climate", service: "set_hvac_mode", entity: entity.entityID, data: ["hvac_mode": .string(mode)])
    }
    public static func temperature(_ value: Double, entity: HAEntity) -> HAServiceCall? {
        guard entity.domain == "climate", !entity.isUnavailable, entity.state != "off", entity["temperature"].double != nil, value.isFinite,
              let minimum = entity["min_temp"].double, let maximum = entity["max_temp"].double, (minimum...maximum).contains(value) else { return nil }
        return HAServiceCall(domain: "climate", service: "set_temperature", entity: entity.entityID, data: ["temperature": .number(value)])
    }
    public static func vacuum(_ service: String, entity: HAEntity) -> HAServiceCall? {
        guard entity.domain == "vacuum", !entity.isUnavailable, ["start", "pause", "stop", "return_to_base"].contains(service) else { return nil }
        return HAServiceCall(domain: "vacuum", service: service, entity: entity.entityID, data: [:])
    }
}

/// These shared preferences are applied by HA's routines, never by an editor opening or changing them.
public enum ClimatePreference: String, CaseIterable, Identifiable, Sendable {
    case night, wake
    public var id: String { rawValue }
    public var title: String { self == .night ? "Night temperature" : "Wake temperature" }
    public var enabledID: String { "input_boolean.\(rawValue)_climate_enabled" }
    public var temperatureID: String { "input_number.\(rawValue)_temperature" }
    public func enabled(_ value: Bool, entities: [String: HAEntity]) -> HAServiceCall? {
        guard let helper = entities[enabledID], !helper.isUnavailable else { return nil }
        return HAServiceCall(domain: "input_boolean", service: value ? "turn_on" : "turn_off", entity: enabledID, data: [:])
    }
    public func target(_ value: Double, entities: [String: HAEntity]) -> HAServiceCall? {
        guard value.isFinite, let helper = entities[temperatureID], !helper.isUnavailable,
              let minimum = helper["min"].double, let maximum = helper["max"].double,
              (minimum...maximum).contains(value), (50...90).contains(value) else { return nil }
        return HAServiceCall(domain: "input_number", service: "set_value", entity: temperatureID, data: ["value": .number(value)])
    }
}

public enum AccuWeather {
    public static func locationURL(home: GeoPoint?) -> URL? {
        guard let home, home.latitude.isFinite, home.longitude.isFinite,
              (-90...90).contains(home.latitude), (-180...180).contains(home.longitude) else { return URL(string: "https://www.accuweather.com/") }
        var components = URLComponents(string: "https://www.accuweather.com/en/search-locations")
        components?.queryItems = [URLQueryItem(name: "query", value: "\(home.latitude),\(home.longitude)")]
        return components?.url
    }
}
