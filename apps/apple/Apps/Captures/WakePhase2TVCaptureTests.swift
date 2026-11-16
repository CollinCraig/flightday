#if os(tvOS)
import XCTest
final class WakePhase2TVCaptureTests: XCTestCase {
    @MainActor func testPersonTVFocusAndNightSafety() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-FDDemo", "YES", "-FDScenario", "clear", "-FDSpace", "snapshot"]
        app.launchEnvironment = ["FD_CAPTURE_WAKE_CONTROL": "1", "FD_CAPTURE_WAKE_SHEET": "1", "OMARCHY_CAPTURE_READ_ONLY": "1", "OW_OPEN": "omarchywall://home"]
        app.launch(); defer { app.terminate() }
        let first = app.buttons["+15 minutes"]
        XCTAssertTrue(first.waitForExistence(timeout: 25))
        XCTAssertTrue(first.hasFocus)
        let sheet = app.scrollViews["wake-delay-sheet"]
        XCTAssertEqual(sheet.value as? String, "brightness:0;sound:0")
        for label in ["+30 minutes", "+60 minutes", "Pick a time", "Cancel today's wake"] {
            XCUIRemote.shared.press(.down)
            XCTAssertTrue(app.buttons[label].hasFocus, "TV focus order: " + label)
        }
        // Select sends only dry_run:true to the Demo fake; no cancellation can occur before Confirm.
        XCUIRemote.shared.press(.select)
        let preview = app.staticTexts.matching(NSPredicate(format: "identifier IN %@", ["wake-cancel-preview", "wake-cancel-error"])).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        if app.buttons["wake-cancel-confirm"].exists { XCTAssertTrue(app.buttons["wake-cancel-confirm"].hasFocus) }
        XCTAssertFalse(app.staticTexts["wake-cancel-result"].exists)
        XCTAssertEqual(sheet.value as? String, "brightness:0;sound:0")
        let dir = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["CAP_DIR"]))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("tv-wake-controls.png"))
    }
    @MainActor func testNonAlarmPairedScreenHidesWakeServiceControls() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-FDDemo", "YES", "-FDScenario", "clear", "-FDSpace", "snapshot"]
        app.launchEnvironment = ["OMARCHY_CAPTURE_READ_ONLY": "1", "OW_ALARM": "180"]
        app.launch(); defer { app.terminate() }
        XCTAssertTrue(app.buttons["demo-house-chip"].firstMatch.waitForExistence(timeout: 25))
        XCUIRemote.shared.press(.down)
        XCTAssertFalse(app.buttons["alarm-wake-delay-open"].exists)
        XCTAssertFalse(app.buttons["wake-delay-open"].exists)
        XCTAssertFalse(app.buttons["Cancel today's wake"].exists)
    }
}
#endif
