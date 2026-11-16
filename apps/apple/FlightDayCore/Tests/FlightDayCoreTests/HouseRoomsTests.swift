import Foundation
import Testing
@testable import FlightDayCore

@Suite struct HouseRoomsTests {
    @Test func sharedWebVectorsAndHomes() throws {
        for file in ["vectors", "homes"] {
            let url = Bundle.module.url(forResource: file, withExtension: "json", subdirectory: "Fixtures/HouseRooms")!
            let input = try JSONValue.parse(Data(contentsOf: url))
            for vector in input["vectors"].array + input["homes"].array {
                let states = Dictionary(uniqueKeysWithValues: vector["states"].array.compactMap(HAEntity.init(json:)).map { ($0.id, $0) })
                let board = HouseRooms(model: vector["model"], states: states, areas: vector["areas"].array)
                let expected = vector["expected"]
                #expect(board.rooms.count == expected["rooms"].array.count)
                for (room, e) in zip(board.rooms, expected["rooms"].array) {
                    #expect(room.name == e["name"].string)
                    #expect(room.lights.map(\.shortName) == e["lights"].array.compactMap(\.string))
                    #expect(room.lit == e["lit"].bool)
                    #expect(room.strength == e["strength"].int)
                    #expect(room.readings.count == e["readings"].int)
                    #expect(room.cardLights.count <= 3 && room.cardDevices.count <= 2)
                    #expect(room.overflow + room.cardLights.count + room.cardDevices.count == room.devices.count)
                }
                #expect(board.rail.map(\.id) == expected["rail"].array.compactMap(\.string))
                #expect(board.scenes == expected["scenes"].array.compactMap(\.string))
            }
            for n in input["names"].array { #expect(HouseRooms.shortName(n[0].string!, room: n[1].string!, fallback: n[2].string!) == n[3].string!) }
        }
    }
    @Test func brightestQuarterAndPlug() {
        let model: JSONValue = ["lists": ["lights": ["light.dim", "light.bright", "switch.plug"]]]
        func project(_ brightness: Double, plug: String) -> HouseRooms.Room {
            HouseRooms(model: model, states: ["light.dim": HAEntity(entityID: "light.dim", state: "on", attributes: ["brightness": 0]), "light.bright": HAEntity(entityID: "light.bright", state: "on", attributes: ["brightness": .number(brightness)]), "switch.plug": HAEntity(entityID: "switch.plug", state: plug)]).rooms[0]
        }
        #expect(project(0, plug: "off").strength == 25)
        #expect(project(130, plug: "off").strength == 50)
        #expect(project(200, plug: "off").strength == 75)
        #expect(project(0, plug: "on").strength == 100)
    }
    @Test func safeReversibleFixesOnly() {
        for domain in ["light", "switch", "media_player", "climate", "lock", "alarm_control_panel", "scene", "group"] {
            for service in ["turn_off", "turn_on", "toggle", "media_stop", "unlock", "alarm_disarm"] {
                let raw: JSONValue = ["label": "Fix", "domain": .string(domain), "service": .string(service), "target": ["entity_id": .string(domain + ".test")]]
                let expected = (["light", "switch"].contains(domain) && service == "turn_off") || (domain == "media_player" && service == "media_stop")
                #expect(HouseRooms.safeFix(raw) == expected)
                if expected { #expect(FlightDayCheckAction(raw) != nil) }
            }
        }
    }
}
