import Foundation
import Testing
@testable import FlightDayCore

@Suite struct DemoControlVisibilityTests {
    /// Required merge gate, not a conditional test: no skip or invented hints if the fixture has not landed.
    @Test(arguments: ["ios", "ipados", "macos", "tvos", "watchos"])
    func canonicalDemoHasZeroHiddenOrDisabledDeviceTiles(_ platform: String) async throws {
        let baselineURL = try #require(Bundle.module.url(forResource: "demo-controls-baseline", withExtension: "json", subdirectory: "Fixtures/ha-v3"))
        let baseline = try JSONValue.parse(Data(contentsOf: baselineURL))
        let handoffURL = try #require(Bundle.module.url(forResource: "demo-fixture-handoff", withExtension: "json", subdirectory: "Fixtures/ha-v3"))
        let handoff = try JSONValue.parse(Data(contentsOf: handoffURL))
        // Read through the production bundled-resource loader, not a test copy of the model.
        let bundledModel = try DemoFixture.read("model.json")
        #expect(bundledModel["entity_info"].object.count == handoff["entity_count"].int)
        #expect(bundledModel["entity_info"].object.values.allSatisfy { $0["controllable"].bool == true && $0["reason"].isNull })
        #expect(bundledModel["lists"] == baseline["lists"])
        let referenceTime = try #require(DemoTimeResolver.parse("2026-11-16T08:12"))
        let transport = DemoTransport(selection: .init(scenario: .clear, now: referenceTime, space: .snapshot), platform: platform)
        let client = DemoFlightDayClient(transport: transport)
        let info = try await client.info()
        #expect((info.principal == .screen) == (platform == "tvos"))
        let raw = try await client.command(["type": "flightday/model"])
        let model = FlightDayModel(raw)
        try #require(model.hasEntityInfo, "Synced canonical demo entity_info is required before deleting the screen fallback")
        let rows = try await client.command(["type": "get_states"]).array.compactMap(HAEntity.init(json:))
        let states = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        let hiddenByConfig = Set(raw["config"]["roles"]["hidden"].array.compactMap(\.string))
        let surfaces = ["lights", "scenes", "speakers", "tvs"]
        var expectedIDs: Set<String> = []
        var visibleIDs: Set<String> = []
        var enabledIDs: Set<String> = []
        for surface in surfaces {
            let expected = Set(baseline["lists"][surface].array.compactMap(\.string))
            let delivered = Set(raw["lists"][surface].array.compactMap(\.string))
            #expect(delivered == expected, "Demo control list changed: \(surface) on \(platform)")
            #expect(expected.count == baseline["counts"][surface].int)
            expectedIDs.formUnion(expected)
            for id in delivered {
                // These are the state/hidden/metadata gates used by the device tiles.
                guard let entity = states[id], !entity.isUnavailable, !hiddenByConfig.contains(id),
                      let metadata = model.entityInfo[id] else { continue }
                visibleIDs.insert(id)
                #expect(metadata.controllable && metadata.reason == nil, "Demo hint disabled a sample control: \(id)")
                if metadata.controllable && model.canControlEntity(id, pairedScreen: info.principal == .screen) {
                    enabledIDs.insert(id)
                }
            }
        }
        #expect(expectedIDs.count == 15) // Today's 9 lights + 3 scenes + 2 speakers + 1 TV.
        let hiddenTiles = expectedIDs.subtracting(visibleIDs)
        let disabledTiles = expectedIDs.subtracting(enabledIDs)
        #expect(hiddenTiles.isEmpty, "Hidden demo tiles on \(platform): \(hiddenTiles.sorted())")
        #expect(disabledTiles.isEmpty, "Disabled demo tiles on \(platform): \(disabledTiles.sorted())")
        for id in baseline["lists"]["scenes"].array.compactMap(\.string) {
            #expect(model.entityInfo[id]?.controllable == true, "Demo scene must remain runnable: \(id)")
        }
    }
}
