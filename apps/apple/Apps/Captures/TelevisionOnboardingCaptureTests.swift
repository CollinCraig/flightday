#if os(tvOS)
import XCTest

/// Fake HTTP and WebSocket recordings only. Does not read household credentials or persist a connection.
final class TelevisionOnboardingCaptureTests: XCTestCase {
    @MainActor func testPlatformSetup() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        defer { app.terminate() }
        func launch(_ frame: String, scenario: String = "tv-second") {
            app.terminate()
            app.launchArguments = ["-FDOnboardingFake", "YES", "-FDOnboardingFrame", frame]
            app.launchEnvironment = ["OMARCHY_CAPTURE_READ_ONLY": "1", "FD_ONBOARDING_SCENARIO": scenario, "OW_REDUCE_MOTION": "1"]
            app.launch()
        }
        // tvOS has no tap(): move focus with the remote until the element has it, then press Select.
        func select(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 8))
            let path: [XCUIRemote.Button] = [.down, .down, .down, .right, .right, .up, .up, .up, .up, .up, .left, .left, .down, .down]
            for direction in path where !element.hasFocus { XCUIRemote.shared.press(direction) }
            XCTAssertTrue(element.hasFocus, "Could not focus " + element.identifier)
            XCUIRemote.shared.press(.select)
        }
        func screenshot(_ name: String) throws {
            let image = app.screenshot(), attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
            let tree = XCTAttachment(string: app.debugDescription); tree.name = name + "-tree"; tree.lifetime = .keepAlways; add(tree)
            if let directory = ProcessInfo.processInfo.environment["CAP_DIR"] {
                try image.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
            }
        }
        for frame in ["welcome", "handoff", "find", "signIn", "backoff", "screen", "integration", "wake", "done", "removed", "repair", "too_many_screens"] {
            launch(frame, scenario: frame == "backoff" ? "crowded" : frame == "too_many_screens" ? "too_many_screens" : "tv-second")
            let step = frame == "handoff" ? "find" : frame == "removed" ? "welcome" : ["backoff", "repair", "too_many_screens"].contains(frame) ? "signIn" : frame
            XCTAssertTrue(app.descendants(matching: .any)["onboarding-" + step].waitForExistence(timeout: 12))
            if frame == "signIn" {
                XCTAssertTrue(app.descendants(matching: .any)["onboarding-pair-code"].waitForExistence(timeout: 8))
                let qr = app.descendants(matching: .any)["onboarding-pair-qr"]
                XCTAssertGreaterThanOrEqual(qr.frame.width, 300)
                XCTAssertGreaterThanOrEqual(qr.frame.height, 300)
                XCTAssertTrue(app.buttons["onboarding-other-ways"].hasFocus)
            }
            if frame == "backoff" { XCTAssertTrue(app.descendants(matching: .any)["onboarding-pair-backoff"].waitForExistence(timeout: 8)) }
            if frame == "removed" { XCTAssertTrue(app.staticTexts["This screen was removed from Flight Day"].waitForExistence(timeout: 8)) }
            if frame == "repair" { XCTAssertTrue(app.staticTexts["Pair this screen again"].waitForExistence(timeout: 8)) }
            if frame == "too_many_screens" { XCTAssertTrue(app.descendants(matching: .any)["onboarding-screen-limit"].waitForExistence(timeout: 8)) }
            try screenshot("tv-setup-" + frame)
        }
        // Default Select on pairing returns to other ways; it cannot approve or send an action.
        launch("signIn")
        XCTAssertTrue(app.buttons["onboarding-other-ways"].waitForExistence(timeout: 8))
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["onboarding-find"].waitForExistence(timeout: 8))
        // Exercise actual fake pair/start + secret polling, then wait for the admin's separate session.
        launch("signIn", scenario: "tv-wait")
        let approve = app.buttons["onboarding-fake-approve"]
        select(approve)
        XCTAssertTrue(app.descendants(matching: .any)["onboarding-screen"].waitForExistence(timeout: 10))
        select(app.buttons["onboarding-primary"])
        XCTAssertTrue(app.descendants(matching: .any)["onboarding-integration"].waitForExistence(timeout: 8))
        try screenshot("tv-paired-waits-for-admin")
        select(app.buttons["onboarding-fake-admin-done"])
        XCTAssertTrue(app.descendants(matching: .any)["onboarding-done"].waitForExistence(timeout: 8))
        try screenshot("tv-paired-done")
        // The iCloud handoff uses shared onboarding registration, room confirmation and Done.
        launch("handoff", scenario: "handoff")
        select(app.buttons["onboarding-primary"])
        XCTAssertTrue(app.descendants(matching: .any)["onboarding-screen"].waitForExistence(timeout: 8))
        select(app.buttons["onboarding-primary"])
        XCTAssertTrue(app.descendants(matching: .any)["onboarding-done"].waitForExistence(timeout: 8))
        try screenshot("tv-handoff-done")
    }
}
#endif
