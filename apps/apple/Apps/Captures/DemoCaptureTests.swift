import XCTest

/// The five platforms run this matrix serially inside one granted capture slot. No credentials or house endpoints.
final class DemoCaptureTests: XCTestCase {
    @MainActor func testHouseBoard() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        defer { app.terminate() }
        #if os(iOS)
        if ProcessInfo.processInfo.environment["FD_HOUSE_IPAD"] == "1" { XCUIDevice.shared.orientation = .landscapeLeft }
        #endif
        app.launchArguments = ["-FDDemo", "YES", "-FDScenario", ProcessInfo.processInfo.environment["FD_HOUSE_SCENARIO"] ?? "clear", "-FDNow", "2026-11-16T14:00", "-FDSpace", "snapshot"]
        app.launchEnvironment = ["OW_OPEN": "omarchywall://house", "OW_PAGE": "2", "OMARCHY_CAPTURE_READ_ONLY": "1", "OW_REDUCE_MOTION": "1"]
        app.launch()
        XCTAssertTrue(app.buttons["demo-house-chip"].firstMatch.waitForExistence(timeout: 20))
        #if os(watchOS)
        XCTAssertTrue(app.descendants(matching: .any)["house-watch-vitals"].firstMatch.waitForExistence(timeout: 15))
        let vitals = app.descendants(matching: .any)["house-watch-vitals"].firstMatch
        XCTAssertGreaterThanOrEqual(vitals.frame.minY, app.buttons["demo-house-chip"].firstMatch.frame.maxY, "Demo label must not cover vitals")
        XCTAssertLessThanOrEqual(vitals.frame.maxY, app.frame.maxY, "All four vitals must fit on Watch")
        if let directory = ProcessInfo.processInfo.environment["CAP_DIR"] {
            try app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent(ProcessInfo.processInfo.environment["FD_HOUSE_SCENARIO"] == "night" ? "house-night.png" : "house-board.png"))
        }
        #else
        XCTAssertTrue(app.descendants(matching: .any)["house-room-board"].firstMatch.waitForExistence(timeout: 15))
        for id in ["house-vital-climate", "house-vital-controls", "house-vital-checks", "house-room-bedroom"] {
            XCTAssertTrue(app.descendants(matching: .any)[id].firstMatch.exists, id)
        }
        if let directory = ProcessInfo.processInfo.environment["CAP_DIR"] {
            #if os(iOS)
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent((ProcessInfo.processInfo.environment["FD_HOUSE_SCENARIO"] == "night" ? "house-night.png" : "house-board.png")))
            #else
            try app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent((ProcessInfo.processInfo.environment["FD_HOUSE_SCENARIO"] == "night" ? "house-night.png" : "house-board.png")))
            #endif
        }
        #if os(tvOS)
        let room = app.buttons["house-room-bedroom"].firstMatch
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in room.hasFocus }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed, "Initial focus must be a room")
        XCUIRemote.shared.press(.select)
        #else
        let card = app.buttons["house-room-bedroom"].firstMatch
        if card.exists { card.tap() } else { app.buttons["house-room-open-bedroom"].firstMatch.tap() }
        #endif
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 5), "Room entry opens details")
        #endif
    }
    @MainActor func testDemoScenarios() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        let all = ["alarm-clock", "clear", "rain-soon", "storm-alert", "alarm", "snoozed", "briefing", "night", "doorbell"]
        let requested = ProcessInfo.processInfo.environment["FD_DEMO_SCENARIOS", default: ""].split(separator: ",").map(String.init)
        XCTAssertTrue(requested.allSatisfy { all.contains($0) }, "Unknown demo scenario")
        for scenario in requested.isEmpty ? all : requested {
            for (index, area) in ["home", "space", "house", "night", "status"].enumerated() {
                app.terminate()
                app.launchArguments = ["-FDDemo", "YES", "-FDScenario", scenario, "-FDNow", "2026-11-16T06:41", "-FDSpace", "snapshot"]
                app.launchEnvironment = ["OW_OPEN": "omarchywall://" + area, "OW_PAGE": String(index), "OMARCHY_CAPTURE_READ_ONLY": "1", "OW_REDUCE_MOTION": "1"]
                app.launch()
                XCTAssertTrue(app.buttons["demo-house-chip"].waitForExistence(timeout: 15), "Missing demo label: \(scenario)/\(area)")
                let shot = XCTAttachment(screenshot: app.screenshot())
                shot.name = "demo-\(scenario)-\(area)"; shot.lifetime = .keepAlways
                add(shot)
                if let directory = ProcessInfo.processInfo.environment["CAP_DIR"] {
                    let url = URL(fileURLWithPath: directory).appendingPathComponent((shot.name ?? "demo-capture") + ".png")
                    try app.screenshot().pngRepresentation.write(to: url)
                }
            }
        }
    }
    @MainActor func testDemoSmoke() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        defer { app.terminate() }
        #if os(tvOS)
        let scenarios = ["clear"]
        #else
        let scenarios = ["clear", "alarm", "night"]
        #endif
        func launch(_ scenario: String, route: String) {
            app.terminate()
            app.launchArguments = ["-FDDemo", "YES", "-FDScenario", scenario, "-FDNow", "2026-11-16T06:41", "-FDSpace", "snapshot"]
            app.launchEnvironment = ["OW_OPEN": "omarchywall://" + route, "OMARCHY_CAPTURE_READ_ONLY": "1", "OW_REDUCE_MOTION": "1",
                                     "OMARCHY_HA_URL": "http://127.0.0.1:9", "OMARCHY_HA_TOKEN": "offline-capture",
                                     "OMARCHY_WALLHUB_URL": "http://127.0.0.1:9", "OMARCHY_WALLHUB_TOKEN": "offline-capture"]
            app.launch()
        }
        func capture(_ name: String) throws {
            let screenshot = app.screenshot()
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
            if let path = ProcessInfo.processInfo.environment["CAP_DIR"] {
                try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
            }
        }
        for scenario in scenarios {
            launch(scenario, route: scenario == "night" ? "night" : "home")
            XCTAssertTrue(app.buttons["demo-house-chip"].firstMatch.waitForExistence(timeout: 15))
            try capture("smoke-" + scenario)
            #if os(iOS)
            if scenario == "clear" {
                launch(scenario, route: "settings")
                let toggle = app.buttons["demo-house-toggle"].firstMatch
                XCTAssertTrue(toggle.waitForExistence(timeout: 15))
                XCTAssertEqual(toggle.label, "Leave demo")
                try capture("smoke-settings-demo")
                toggle.tap()
                XCTAssertTrue(app.buttons["Try the demo house"].waitForExistence(timeout: 8))
                XCTAssertFalse(app.buttons["demo-house-chip"].firstMatch.exists)
                try capture("smoke-settings-exit")
                app.buttons["demo-house-toggle"].firstMatch.tap()
                XCTAssertTrue(app.buttons["Leave demo"].waitForExistence(timeout: 8))
                XCTAssertTrue(app.buttons["demo-house-chip"].firstMatch.exists)
                try capture("smoke-settings-enter")
            }
            #endif
        }
    }

}
