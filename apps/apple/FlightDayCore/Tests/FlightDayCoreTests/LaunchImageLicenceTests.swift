import Foundation
import Testing
@testable import FlightDayCore

/// Launch Library payloads with a chosen image licence and credit.
enum LaunchPayload {
    static func image(_ licence: String?, credit: String?, url: String = "https://example.org/launch.jpg") -> String {
        let lic = licence.map { #""license":{"id":0,"name":"\#($0)","priority":0,"link":null},"# } ?? ""
        let cred = credit.map { #""credit":"\#($0)","# } ?? ""
        return #"{\#(lic)\#(cred)"image_url":"\#(url)","thumbnail_url":"https://example.org/thumb.jpg"}"#
    }

    static func launch(image: String, config: String = "null") throws -> Launch {
        let json = #"""
        {"results":[{"id":"abc","name":"Rocket | Mission","net":"2026-11-30T12:00:00Z","status":{"abbrev":"Go"},
        "launch_service_provider":{"name":"Example"},"rocket":{"configuration":{"name":"Rocket","image":\#(config)}},
        "mission":{"name":"Mission"},"image":\#(image)}]}
        """#
        return try #require(try SpaceAPI.parseLaunches(Data(json.utf8)).first)
    }
}

/// Public track (FD-STORE-7): launches are text only. No Launch Library picture is kept, whatever its licence and credit,
/// so none reaches the rotation, the dashboard, Apple TV, Ambient or a launch-day takeover.
@Suite struct LaunchTextOnlyTests {
    @Test func noLaunchRocketOrEventPictureIsKept() throws {
        #expect(!SpaceAPI.launchPictures)
        for licence in ["NASA Image and Media Guidelines", "CC0 1.0", "CC BY 4.0", "CC BY-SA 4.0", "Unknown", "CC BY-NC 2.0"] {
            let l = try LaunchPayload.launch(image: LaunchPayload.image(licence, credit: "Example Photographer"),
                                             config: LaunchPayload.image(licence, credit: "Rocket Photographer", url: "https://example.org/rocket.jpg"))
            #expect(l.imageURL == nil && l.credit == "", "\(licence)")
        }
        let event = try JSONValue.parse(Data(#"{"id":"e1","name":"Spacewalk","date":"2026-11-30T12:00:00Z","image":\#(LaunchPayload.image("CC BY 4.0", credit: "NASA"))}"#.utf8))
        let mapped = try #require(SpaceAPI.mapEvent(event))
        #expect(mapped.imageURL == nil)
    }

    /// Even a Launch that carries a picture and a credit (an older cache, a hub copy) never becomes a backdrop, on any theme.
    @Test @MainActor func aLaunchNeverTakesOverTheBackdrop() {
        let launch = Launch(id: "l1", name: "Rocket | Mission", rocket: "Rocket", mission: "Mission", provider: "Example", net: .now.addingTimeInterval(600),
                            imageURL: URL(string: "https://example.org/launch.jpg"), credit: "Example Photographer · CC BY 4.0")
        for home in [Backdrop.themeColour, .dawn] {
            for ctx in [BackdropContext(focus: launch, themeBackdropID: home.id), BackdropContext(live: launch, themeBackdropID: home.id)] {
                let pool = BackgroundEngine.pool(for: ctx)
                #expect(!pool.items.contains { $0.id.hasPrefix("launch:") } && !["live", "launch day"].contains(pool.reason), "\(home.id)")
            }
            let engine = BackgroundEngine()
            engine.context = BackdropContext(themeBackdropID: home.id)
            engine.context = BackdropContext(focus: launch, themeBackdropID: home.id)
            engine.context = BackdropContext(live: launch, themeBackdropID: home.id)
            for _ in 0..<10 { engine.advance(); #expect(!engine.current.id.hasPrefix("launch:")) }
        }
    }

    /// The bundled demo snapshot shows every launch as text.
    @Test func demoSnapshotLaunchesHaveNoPicture() throws {
        let launches = try SpaceAPI.parseLaunches(DemoFixture.readSnapshot()["launches"]["data"].data)
        #expect(!launches.isEmpty)
        #expect(launches.allSatisfy { $0.imageURL == nil && $0.credit.isEmpty })
    }
}
