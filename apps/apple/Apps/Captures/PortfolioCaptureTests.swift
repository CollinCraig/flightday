#if !os(macOS)
import XCTest

private final class PortfolioFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [[String: Any]] = []
    private var failure: Error?
    private let done = DispatchSemaphore(value: 0)
    let directory: URL
    let duration: Double
    private(set) var started = 0.0
    init(directory: URL, duration: Double) { self.directory = directory; self.duration = duration }
    func begin() {
        started = ProcessInfo.processInfo.systemUptime
        let start = started
        Thread {
            var index = 0
            do {
                repeat {
                    let before = ProcessInfo.processInfo.systemUptime
                    let png = XCUIScreen.main.screenshot().pngRepresentation
                    let after = ProcessInfo.processInfo.systemUptime
                    let name = String(format: "frame-%04d.png", index)
                    try png.write(to: self.directory.appendingPathComponent(name), options: .withoutOverwriting)
                    self.lock.lock()
                    self.rows.append(["file": name, "timestamp": (before + after) / 2 - start, "capture_started": before - start, "capture_completed": after - start])
                    self.lock.unlock(); index += 1
                    Thread.sleep(forTimeInterval: 0.04) // Yield to actions; encoding uses measured times, never this interval.
                } while ProcessInfo.processInfo.systemUptime - start < self.duration
            } catch { self.failure = error }
            self.done.signal()
        }.start()
    }
    func finish(events: [[String: Any]], arguments: [String]) throws {
        done.wait()
        if let failure { throw failure }
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        lock.lock(); let captured = rows; lock.unlock()
        let manifest: [String: Any] = ["frames": captured, "duration": captured.last?["capture_completed"] as? Double ?? min(duration, elapsed), "requested_duration": duration, "events": events,
            "timestamp_basis": "monotonic screenshot request midpoint; start/end retained", "launch_arguments": arguments,
            "demo": true, "audio": "none", "route": "scripts/capture.sh → XCTest XCUIScreen.main.screenshot", "label": "Real app · sample data"]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("frames.json"))
    }
}
final class PortfolioCaptureTests: XCTestCase {
    @MainActor func testPortfolio() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        defer { app.terminate() }
        let directory = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["CAP_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func launch(_ alarm: String?) {
            app.launchArguments = ["-FDDemo", "YES", "-FDScenario", "clear", "-FDSpace", "snapshot", "-FDCaptureAmbient", "still", "-FDNow", ISO8601DateFormatter().string(from: .now)]
            app.launchEnvironment = ["OMARCHY_CAPTURE_READ_ONLY": "1", "OW_REDUCE_MOTION": "0", "FD_CAPTURE_PORTFOLIO": "1"]
            if let alarm { app.launchEnvironment["OW_ALARM"] = alarm }
            app.launch()
        }
        launch(nil)
        Thread.sleep(forTimeInterval: 3)
        #if os(iOS)
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for alert in [system.alerts.firstMatch, app.alerts.firstMatch] where alert.exists {
            let decline = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Don")).firstMatch
            XCTAssertTrue(decline.exists); decline.tap()
        }
        #endif
        XCTAssertTrue(app.buttons["demo-house-chip"].firstMatch.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 2)
        app.terminate()
        #if os(watchOS)
        let duration = 9.5, countdown = "10"
        #elseif os(tvOS)
        let duration = 11.5, countdown = "10"
        #else
        let duration = 14.5, countdown = "10"
        #endif
        launch(countdown)
        XCTAssertTrue(app.staticTexts["launch-countdown"].firstMatch.waitForExistence(timeout: 20))
        // Begin near T-3 so the real six-second ascent and briefing fit inside the requested clip.
        let timingLimit = Date.now.addingTimeInterval(12)
        while Date.now < timingLimit {
            let label = app.staticTexts["launch-countdown"].firstMatch.label
            if label.hasPrefix("T-"), let seconds = Double(label.split(separator: ":").last ?? ""), seconds <= 3 { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertTrue(app.staticTexts["launch-countdown"].firstMatch.label.hasPrefix("T-"), "Clip must begin before liftoff")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Calendar is not connected yet"].exists)
        let frames = PortfolioFrames(directory: directory, duration: duration)
        var events: [[String: Any]] = []
        func event(_ name: String) { events.append(["name": name, "timestamp": ProcessInfo.processInfo.systemUptime - frames.started]) }
        func waitForLiftoff() {
            while ProcessInfo.processInfo.systemUptime - frames.started < 6 {
                if app.staticTexts["launch-countdown"].firstMatch.label.hasPrefix("T+") { return }
                Thread.sleep(forTimeInterval: 0.15)
            }
            XCTFail("No liftoff within clip timing budget")
        }
        frames.begin(); event("countdown")
        #if os(watchOS)
        // Verify the live countdown while it is on screen; off-screen Watch text can retain an AX snapshot.
        waitForLiftoff(); event("liftoff")
        XCUIDevice.shared.rotateDigitalCrown(delta: 1.3)
        event("scroll-to-scene"); Thread.sleep(forTimeInterval: 0.4)
        let up = app.buttons["launch-action-up"].firstMatch
        for _ in 0..<5 where !up.isHittable { XCUIDevice.shared.rotateDigitalCrown(delta: -0.2) }
        XCTAssertTrue(up.isHittable); up.tap(); event("im-up")
        #elseif os(tvOS)
        // Full native scene, with no layout/debug probes or remote-hint overlay.
        waitForLiftoff(); event("liftoff")
        let greeting = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "GOOD ")).firstMatch
        XCTAssertTrue(greeting.waitForExistence(timeout: 6)); event("briefing")
        #else
        waitForLiftoff(); Thread.sleep(forTimeInterval: 0.4)
        event("liftoff")
        let up = app.buttons["launch-action-up"].firstMatch
        if up.exists { up.tap() }
        event("briefing")
        Thread.sleep(forTimeInterval: 1)
        let done = app.buttons.matching(NSPredicate(format: "label == %@", "Done")).firstMatch
        if done.waitForExistence(timeout: 2) { done.tap() }
        let house = app.buttons["House"].firstMatch
        XCTAssertTrue(house.waitForExistence(timeout: 3)); house.tap(); event("house")
        Thread.sleep(forTimeInterval: 1)
        let night = app.buttons["Night"].firstMatch
        XCTAssertTrue(night.exists); night.tap()
        XCTAssertTrue(app.buttons["gn-go"].firstMatch.waitForExistence(timeout: 3)); event("goodnight")
        #endif
        XCTAssertFalse(app.staticTexts["Calendar is not connected yet"].exists)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - frames.started, duration, "Every requested beat must occur inside the clip")
        try frames.finish(events: events, arguments: app.launchArguments)
    }
}
#endif
