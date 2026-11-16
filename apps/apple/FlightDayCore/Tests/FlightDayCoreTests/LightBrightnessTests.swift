import Testing
@testable import FlightDayCore

@Suite struct LightBrightnessTests {
    private func entity(_ raw: JSONValue, id: String = "light.bedroom", state: String = "on") -> HAEntity {
        HAEntity(entityID: id, state: state, attributes: ["brightness": raw])
    }

    @Test func nearFullLightHasSunAndExplicitSpokenBrightness() throws {
        let level = try #require(LightBrightness(entity(254)))
        #expect(level.percent == 99)
        #expect(level.text == "99%")
        #expect(LightBrightness.symbol == "sun.max")
        #expect(level.accessibilityLabel == "Brightness 99 percent")
    }

    @Test func levelsStayInsideThePercentageRange() throws {
        for (raw, percent) in [(-10.0, 0), (0, 0), (128, 50), (255, 100), (300, 100)] {
            #expect(try #require(LightBrightness(entity(.number(raw)))).percent == percent)
        }
    }

    @Test func switchesAndOffOrUnavailableLightsNeverClaimBrightness() {
        #expect(LightBrightness(entity(254, id: "switch.porch")) == nil)
        for state in ["off", "unavailable", "unknown"] {
            #expect(LightBrightness(entity(254, state: state)) == nil)
        }
    }

    @Test func missingOrInvalidLevelsHaveNoPercentage() {
        for raw in [JSONValue.null, .string("unknown"), .number(.nan), .number(.infinity)] {
            #expect(LightBrightness(entity(raw)) == nil)
        }
    }
}
