import XCTest
#if os(iOS)
import UIKit
#endif

/// One XCTest entry per platform; every launch is labelled Demo, bundled space, and read-only for real HA.
final class GoodnightCaptureTests: XCTestCase {
    @MainActor func testGoodnightRedesign() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        defer { app.terminate() }
        func launch(_ scenario: String = "clear", accessible: Bool = false) {
            app.terminate()
            app.launchArguments = ["-FDDemo", "YES", "-FDScenario", scenario, "-FDNow", "2026-11-15T22:00", "-FDSpace", "snapshot"]
            if accessible { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
            app.launchEnvironment = ["OW_OPEN": "omarchywall://goodnight", "OW_PAGE": "0", "OW_REDUCE_MOTION": "1", "OMARCHY_CAPTURE_READ_ONLY": "1"]
            app.launch()
            #if os(iOS)
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            for alert in [springboard.alerts.firstMatch, app.alerts.firstMatch] where alert.waitForExistence(timeout: 1) {
                let decline = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Don")).firstMatch
                XCTAssertTrue(decline.exists); decline.tap()
            }
            #endif
            XCTAssertTrue(app.buttons["gn-go"].firstMatch.waitForExistence(timeout: 25))
            let offline = app.staticTexts["gn-offline"].firstMatch
            if offline.exists {
                let online = offline.waitForNonExistence(timeout: 25)
                if !online, let path = ProcessInfo.processInfo.environment["CAP_DIR"] {
                    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
                    try? app.debugDescription.write(toFile: path + "/offline-debug.txt", atomically: true, encoding: .utf8)
                }
                XCTAssertTrue(online)
            }
        }
        func node(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        func reveal(_ element: XCUIElement) {
            #if os(iOS)
            for _ in 0..<8 where !element.isHittable { app.swipeUp() }
            #elseif os(watchOS)
            for _ in 0..<12 where !element.isHittable {
                XCUIDevice.shared.rotateDigitalCrown(delta: 0.25)
                Thread.sleep(forTimeInterval: 0.3)
            }
            #endif
        }
        func activate(_ id: String) {
            let element = app.buttons[id].firstMatch
            reveal(element)
            XCTAssertTrue(element.exists, id)
            #if os(tvOS)
            for _ in 0..<14 where !element.hasFocus { XCUIRemote.shared.press(.down) }
            XCTAssertTrue(element.hasFocus, id); XCUIRemote.shared.press(.select)
            #else
            #if os(macOS)
            element.click()
            #else
            element.tap()
            #endif
            #endif
        }
        func shot(_ name: String) throws {
            let screen = app.screenshot(), attachment = XCTAttachment(screenshot: screen)
            attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
            let directory = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["CAP_DIR"]))
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try screen.pngRepresentation.write(to: directory.appendingPathComponent(name + ".png"))
        }
        launch()
        if let path = ProcessInfo.processInfo.environment["CAP_DIR"] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            try app.debugDescription.write(toFile: path + "/initial-accessibility.txt", atomically: true, encoding: .utf8)
            try app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: path).appendingPathComponent("goodnight-initial.png"))
        }
        XCTAssertTrue(node("gn-wake-block").exists)
        XCTAssertFalse(node("gn-more-content").exists, "GN-2: fresh open is collapsed")
        XCTAssertTrue(app.buttons["gn-alarm"].firstMatch.exists)
        XCTAssertTrue(app.buttons["gn-sound"].firstMatch.exists)
        #if os(watchOS)
        XCTAssertFalse(app.buttons["gn-power"].exists, "Watch has two preferences only")
        #else
        XCTAssertLessThanOrEqual(["gn-alarm", "gn-sound", "gn-power"].filter { app.buttons[$0].firstMatch.exists }.count, 3)
        #endif
        for id in ["gn-alarm", "gn-sound", "gn-go", "gn-more"] {
            XCTAssertGreaterThanOrEqual(app.buttons[id].firstMatch.frame.height, 44, id)
        }
        #if os(tvOS)
        XCTAssertTrue(app.buttons["gn-go"].hasFocus, "GN-14: Goodnight is the default focus")
        XCUIRemote.shared.press(.up); XCTAssertTrue(app.buttons["gn-power"].hasFocus)
        XCUIRemote.shared.press(.up); XCTAssertTrue(app.buttons["gn-sound"].hasFocus)
        XCUIRemote.shared.press(.up); XCTAssertTrue(app.buttons["gn-alarm"].hasFocus)
        XCUIRemote.shared.press(.up); XCTAssertTrue(app.buttons["gn-wake"].hasFocus)
        XCUIRemote.shared.press(.up); XCTAssertTrue(app.buttons["gn-wake"].hasFocus, "No wrap")
        #endif
        #if os(watchOS)
        let wake = app.buttons["gn-wake"].firstMatch, before = app.buttons["gn-wake"].firstMatch.label
        wake.tap(); Thread.sleep(forTimeInterval: 0.5)
        XCUIDevice.shared.rotateDigitalCrown(delta: 1.0)
        let changed = NSPredicate { _, _ in wake.label != before }
        expectation(for: changed, evaluatedWith: nil)
        waitForExpectations(timeout: 3)
        wake.tap() // End editing; Crown returns to scrolling the native list.
        #endif
        // Toggle twice: draft-only; opening and disclosure must neither play audio nor touch brightness.
        activate("gn-sound"); activate("gn-sound")
        try shot("goodnight-default")
        activate("gn-more")
        XCTAssertTrue(node("gn-more-content").waitForExistence(timeout: 5))
        #if os(tvOS)
        XCTAssertTrue(node("gn-second-column").exists)
        XCTAssertTrue(app.buttons["gn-first-event"].hasFocus || app.buttons["gn-weekday"].hasFocus || app.buttons["gn-weekly"].hasFocus)
        XCUIRemote.shared.press(.menu)
        XCTAssertFalse(node("gn-more-content").exists)
        XCTAssertTrue(app.buttons["gn-more"].hasFocus)
        XCUIRemote.shared.press(.select)
        #elseif os(macOS)
        XCTAssertFalse(node("gn-second-column").exists, "Mac expands options in place")
        #elseif os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad { XCTAssertTrue(node("gn-second-column").exists) }
        #endif
        for key in ["wake", "sound", "house", "screen", "try", "alarm_settings"] {
            let group = node("gn-group-" + key); reveal(group)
            XCTAssertTrue(group.exists, "GN-4: " + key)
        }
        try shot("goodnight-more")
        let state = node("goodnight-screen").value as? String ?? ""
        #if !os(watchOS)
        XCTAssertTrue(state.contains("brightness:0;sound:0"), "GN-12: " + state)
        #endif
        #if os(watchOS)
        // Crown scrolling is native; free wake editing explicitly opts into silent 5-minute Crown detents.
        XCTAssertTrue(node("gn-last-night").exists)
        #endif
        // Relaunch proves disclosure does not persist; no house action was submitted above.
        launch()
        XCTAssertFalse(node("gn-more-content").exists)
        #if os(iOS)
        launch(accessible: true)
        let primary = app.buttons["gn-go"].firstMatch
        XCTAssertTrue(primary.isHittable, "GN-16: primary remains visible at AX5")
        XCTAssertTrue(app.frame.contains(primary.frame))
        try shot("goodnight-accessibility")
        #endif
        // GN-13/17: climate choices live in a separate House editor; confirmation never holds.
        launch()
        activate("gn-go")
        XCTAssertTrue(node("gn-confirmation").waitForExistence(timeout: 2))
        XCTAssertLessThanOrEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "gn-confirm-line-")).count, 5)
        XCTAssertFalse(node("gn-climate-held").exists)
        XCTAssertTrue(node("gn-confirmation").waitForNonExistence(timeout: 3.2))
        launch("night")
        XCTAssertTrue(node("gn-next-wake").exists)
        XCTAssertTrue(app.buttons["gn-go"].label == "Wake up now")
        XCTAssertFalse(app.buttons["gn-earlier"].exists)
        XCTAssertFalse(app.buttons["gn-later"].exists)
        XCTAssertFalse(app.buttons["gn-alarm"].exists)
        try shot("goodnight-asleep")
        if app.buttons["gn-delay"].exists {
            activate("gn-delay")
            XCTAssertTrue(app.buttons["+15 minutes"].firstMatch.waitForExistence(timeout: 5))
            #if os(tvOS)
            XCUIRemote.shared.press(.select)
            #elseif os(macOS)
            app.buttons["+15 minutes"].firstMatch.click()
            #else
            app.buttons["+15 minutes"].firstMatch.tap()
            #endif
            XCTAssertTrue(app.staticTexts["wake-delay-preview"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["wake-delay-message"].exists)
            try shot("goodnight-wake-preview")
        }
    }
}
