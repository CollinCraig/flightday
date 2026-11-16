#if os(iOS)
import XCTest
final class WakeControlCaptureTests: XCTestCase {
    @MainActor func testWakeDelayQuietSheet() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-FDDemo", "YES", "-FDScenario", "clear", "-FDSpace", "snapshot"]
        app.launchEnvironment = ["FD_CAPTURE_WAKE_CONTROL": "1", "OMARCHY_CAPTURE_READ_ONLY": "1", "OW_OPEN": "omarchywall://status"]
        app.launch(); defer { app.terminate() }
        Thread.sleep(forTimeInterval: 3)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for alert in [springboard.alerts.firstMatch, app.alerts.firstMatch] where alert.exists {
            let decline = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Don")).firstMatch
            XCTAssertTrue(decline.exists); decline.tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        }
        let entry = app.buttons["wake-delay-open"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 25)); entry.tap()
        let delay = app.buttons["+15 minutes"]
        XCTAssertTrue(delay.waitForExistence(timeout: 10)); XCTAssertGreaterThanOrEqual(delay.frame.height, 44)
        delay.tap()
        let preview = app.staticTexts["wake-delay-preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["wake-delay-message"].exists, "Dry-run must not claim a moved wake")
        XCTAssertGreaterThanOrEqual(app.buttons["wake-delay-confirm"].frame.height, 44)
        app.buttons["wake-delay-confirm"].tap()
        let message = app.staticTexts["wake-delay-message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5)); XCTAssertTrue(message.label.hasPrefix("Wake delayed to"))
        let dir = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["CAP_DIR"]))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("wake-delay-demo.png"))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["next-wake-summary"].firstMatch.label.contains("changed for today"))
    }
}

#endif
