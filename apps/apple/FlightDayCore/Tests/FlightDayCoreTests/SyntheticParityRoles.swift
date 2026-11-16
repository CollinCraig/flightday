import Foundation
@testable import FlightDayCore

/// Synthetic compatibility config for earlier device-behavior tests; no customer mapping dependency.
let syntheticParityRoles: LocalRolesSource = {
    var config = Roles.empty
    config.roles.thermostat = "climate.test_thermostat"
    config.roles.thermostat_sensor = "sensor.test_current_temperature"
    config.roles.vacuum = "vacuum.test_robot"
    config.roles.vacuum_map = "image.test_robot_map"
    config.roles.weather = ["weather.test_primary", "weather.test_secondary", "open_meteo"]
    config.roles.weather_feels_like = "sensor.test_feels_like"
    config.modules.smart_comfort = true; config.modules.vacuum = true
    config.roles.bedroom = "bedroom"
    config.people = [.init(id: "riley", person: "person.test_partner", notify: nil, wakes: true, legacy_key: "partner", private_sources: [], builder_desk: false)]
    config.screens = [.init(id: "scr_testbed", name: "Bedroom", kind: "tv", platform: "tvos", area: "bedroom", night: "dark", alarm: true, control: .house, wakes_person: nil, legacy_id: "tv-bedroom")]
    config.countdowns = [.init(id: "cd_test1", title: "Trip", date: "2030-01-24", show: ["night"])]
    return LocalRolesSource(config: config, labels: ["person.test_partner": "Riley", "weather.test_primary": "AccuWeather", "weather.test_secondary": "Apple Weather"])
}()
