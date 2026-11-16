#if os(iOS) || os(watchOS)
import XCTest
import Darwin

/// Explicit fake route only; never forward house credentials or call a hub.
final class AgentControlCaptureTests: XCTestCase {
    #if os(iOS)
    @MainActor func testProductionAgentScreen() throws {
        continueAfterFailure = false
        let directory = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["CAP_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Same load gate as component captures; only the app's normal navigation is used below.
        var stable: Date?
        let deadline = Date().addingTimeInterval(600)
        while true {
            var loads = [Double](repeating: 0, count: 3)
            XCTAssertEqual(getloadavg(&loads, 3), 3)
            if loads[0] >= 20 { throw XCTSkip("Simulator load spiked; best-effort captures skipped") }
            stable = stable ?? Date()
            if let stable, Date().timeIntervalSince(stable) >= 60 { break }
            XCTAssertLessThan(Date(), deadline, "Simulator did not settle below load 20")
            Thread.sleep(forTimeInterval: 10)
        }
        let app = XCUIApplication()
        defer { app.terminate() }
        func launch(disabled: Bool, confirm: Bool = false) {
            app.launchArguments = ["-FDDemo", "YES", "-FDScenario", "clear", "-FDSpace", "snapshot", "-FDAgentProductionCapture", "YES"]
            if disabled { app.launchArguments += ["-FDAgentFeatureDisabled", "YES"] }
            if confirm { app.launchArguments += ["-FDAgentConfirmPending", "YES"] }
            app.launchEnvironment = ["OMARCHY_CAPTURE_READ_ONLY": "1", "OW_REDUCE_MOTION": "1",
                "OMARCHY_HA_URL": "http://127.0.0.1:9", "OMARCHY_WALLHUB_URL": "http://127.0.0.1:9",
                "OMARCHY_HA_TOKEN": "offline-capture", "OMARCHY_WALLHUB_TOKEN": "offline-capture"]
            app.launch()
        }
        func find(_ id: String) -> XCUIElement {
            let element = app.buttons[id].firstMatch
            for _ in 0..<12 {
                if element.exists && element.isHittable { return element }
                app.swipeUp()
            }
            return element
        }
        func openIntegrations() {
            let settings = app.buttons["open-settings"].firstMatch
            XCTAssertTrue(settings.waitForExistence(timeout: 25)); settings.tap()
            let manage = find("open-integrations")
            XCTAssertTrue(manage.exists && manage.isHittable); manage.tap()
            XCTAssertTrue(app.navigationBars["Integrations"].waitForExistence(timeout: 10))
        }
        launch(disabled: false)
        openIntegrations()
        let entry = app.buttons["integration-agents"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 15)); entry.tap()
        XCTAssertTrue(app.navigationBars["Agents"].waitForExistence(timeout: 10))
        let pair = find("agents.pair.open")
        XCTAssertTrue(pair.isHittable); pair.tap()
        let words = app.staticTexts["agents.pair.fingerprint"].firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 15))
        XCTAssertTrue(words.label == "maple, orbit, lantern, seven", "Four-word accessibility label changed")
        let raw = try XCTUnwrap(words.value as? String)
        XCTAssertTrue(Array(raw.utf8) == Array("maple·orbit·lantern·seven".utf8), "Canonical bytes changed")
        XCTAssertTrue(app.staticTexts["Approve this agent?"].exists)
        XCTAssertFalse(app.staticTexts["agents.pair.client-name"].exists, "Missing display name uses the generic heading")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "chatgpt-dot")).count, 0,
                       "Pairing UI must not expose a client identifier")
        XCTAssertTrue(app.textFields["agents.pair.name"].exists)
        XCTAssertTrue(app.buttons["agents.pair.approve"].isHittable)
        XCTAssertTrue(app.buttons["agents.pair.deny"].isHittable)
        XCTAssertTrue(app.staticTexts["agents.production.sample"].exists)
        XCTAssertFalse(app.staticTexts["Sample controls ready"].exists)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: directory.appendingPathComponent("agent-pairing-card.png"))
        // Relaunch the same production root and use its foreground banner to reach Status.
        app.terminate(); launch(disabled: false, confirm: true)
        let banner = app.buttons["agents.banner"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 25)); banner.tap()
        XCTAssertTrue(app.buttons["agents.confirm.allow"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["agents.confirm.deny"].exists)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: directory.appendingPathComponent("agent-confirm-card.png"))
        // Same Settings → Integrations route, with the fake hub's explicit disabled report.
        app.terminate(); launch(disabled: true); openIntegrations()
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(app.buttons["integration-agents"].exists)
        XCTAssertFalse(app.buttons["agents.banner"].exists)
        let metadata: [String: String] = ["route": "production Dashboard → Settings → Integrations → Agents; banner → Status",
            "transport": "DEBUG fake hub; enabled and disabled responses", "data": "sample-only",
            "device": ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "unavailable",
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "capturedAt": ISO8601DateFormatter().string(from: Date())]
        try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("capture-metadata.json"))
    }
    #endif

    @MainActor func testAgentCards() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let directory = URL(fileURLWithPath: try XCTUnwrap(env["CAP_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // XCTest has booted only this destination. Settle it before launching the app.
        var stableSince: Date?
        let deadline = Date().addingTimeInterval(600)
        var loads: [[String: Double]] = []
        while true {
            var averages = [Double](repeating: 0, count: 3)
            XCTAssertEqual(getloadavg(&averages, 3), 3)
            let now = Date()
            loads.append(["utc": now.timeIntervalSince1970, "load1": averages[0]])
            try JSONSerialization.data(withJSONObject: loads, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("load-settle.json"))
            if averages[0] < 20 { if stableSince == nil { stableSince = now } }
            else { stableSince = nil }
            if let since = stableSince, now.timeIntervalSince(since) >= 60 { break }
            XCTAssertLessThan(now, deadline, "Simulator did not settle below load 20")
            Thread.sleep(forTimeInterval: 10)
        }
        try JSONSerialization.data(withJSONObject: loads, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("load-settle.json"))
        let app = XCUIApplication()
        defer { app.terminate() }
        func launch(_ frame: String) {
            app.launchArguments = ["-FDAgentCapture", "YES", "-FDAgentCaptureFrame", frame, "-FDOnboardingFake", "YES"]
            app.launchEnvironment = ["OMARCHY_CAPTURE_READ_ONLY": "1", "OW_REDUCE_MOTION": "1",
                "OMARCHY_HA_URL": "http://127.0.0.1:9", "OMARCHY_WALLHUB_URL": "http://127.0.0.1:9",
                "OMARCHY_HA_TOKEN": "offline-capture", "OMARCHY_WALLHUB_TOKEN": "offline-capture"]
            app.launch()
            XCTAssertTrue(app.staticTexts["agents.capture.sample"].waitForExistence(timeout: 20))
            XCTAssertFalse(app.staticTexts["Sample controls ready"].exists)
        }
        func shot(_ name: String) throws {
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: directory.appendingPathComponent(name + ".png"))
        }
        #if os(iOS)
        XCUIDevice.shared.orientation = .portrait
        launch("pairing")
        let open = app.buttons["agents.capture.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10)); open.tap()
        let fingerprint = app.staticTexts["agents.pair.fingerprint"]
        XCTAssertTrue(fingerprint.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Approve this agent?"].exists)
        XCTAssertFalse(app.staticTexts["agents.pair.client-name"].exists, "Missing display name uses the generic heading")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "chatgpt-dot")).count, 0,
                       "Pairing UI must not expose a client identifier")
        // Bool assertions keep raw words out of logs, even when an assertion fails.
        XCTAssertTrue(fingerprint.label == "maple, orbit, lantern, seven", "Fingerprint must expose four separate spoken words")
        let raw = try XCTUnwrap(fingerprint.value as? String)
        XCTAssertTrue(Array(raw.utf8) == Array("maple·orbit·lantern·seven".utf8), "Fingerprint must preserve canonical UTF-8 bytes")
        XCTAssertTrue(app.buttons["agents.pair.approve"].exists)
        XCTAssertTrue(app.buttons["agents.pair.deny"].exists)
        XCTAssertTrue(app.textFields["agents.pair.name"].exists)
        XCTAssertTrue(app.buttons["agents.pair.approve"].isEnabled)
        XCTAssertTrue(app.descendants(matching: .any)["agents.pair.card"].exists)
        XCTAssertTrue(app.staticTexts["It can:"].exists)
        XCTAssertEqual(app.textFields["agents.pair.name"].value as? String, "Dot")
        XCTAssertGreaterThanOrEqual(app.textFields["agents.pair.name"].frame.height, 44)
        XCTAssertGreaterThanOrEqual(app.buttons["agents.pair.approve"].frame.height, 44)
        XCTAssertGreaterThanOrEqual(app.buttons["agents.pair.deny"].frame.height, 44)
        XCTAssertTrue(app.buttons["agents.pair.approve"].isHittable)
        XCTAssertTrue(app.buttons["agents.pair.deny"].isHittable)
        XCTAssertEqual(app.buttons.matching(identifier: "agents.pair.approve").count, 1)
        try shot("agent-pairing-card")
        app.terminate()
        launch("confirm")
        XCTAssertTrue(app.staticTexts["Dot wants to switch the thermostat to Cool"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["agents.confirm.allow"].exists && app.buttons["agents.confirm.deny"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["agents.confirm.card.sample-request"].exists)
        XCTAssertGreaterThanOrEqual(app.buttons["agents.confirm.allow"].frame.height, 44)
        XCTAssertGreaterThanOrEqual(app.buttons["agents.confirm.deny"].frame.height, 44)
        XCTAssertFalse(app.staticTexts["agents.pair.fingerprint"].exists)
        try shot("agent-confirm-card")
        app.terminate()
        // Exercise the same platform guard with the explicit TV device policy on the native host.
        launch("tv-check")
        XCTAssertFalse(app.staticTexts["agents.pair.fingerprint"].exists)
        XCTAssertFalse(app.buttons["agents.pair.approve"].exists)
        XCTAssertFalse(app.buttons["agents.capture.open"].exists)
        #else
        launch("count")
        let count = app.staticTexts["agents.watch.count"]
        XCTAssertTrue(count.waitForExistence(timeout: 15))
        XCTAssertEqual(count.label, "1 agent requests waiting")
        XCTAssertFalse(app.buttons["agents.pair.approve"].exists)
        XCTAssertFalse(app.staticTexts["agents.pair.fingerprint"].exists)
        XCTAssertEqual(app.buttons.count, 0, "Watch agent glance is read-only")
        try shot("agent-watch-count")
        #endif
        let platform: String
        #if os(iOS)
        platform = "ios"
        #else
        platform = "watch"
        #endif
        let metadata: [String: String] = ["platform": platform,
            "device": env["SIMULATOR_DEVICE_NAME"] ?? "unavailable",
            "model": env["SIMULATOR_MODEL_IDENTIFIER"] ?? "unavailable",
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "capturedAt": ISO8601DateFormatter().string(from: Date()),
            "route": "scripts/capture.sh → AgentControlCaptureTests/testAgentCards → XCUIScreen",
            "data": "sample-only", "voiceOver": "accessibility-label and element assertions; no speech claim"]
        try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("capture-metadata.json"))
    }
}
#endif
