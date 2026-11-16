import XCTest

/// Only run after the coordinator grants MacBook SLOT GO. All images come from XCTest.
final class FootageV2CaptureTests: XCTestCase {
    @MainActor func testAlarmFootageV2() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let directory = URL(fileURLWithPath: try XCTUnwrap(env["CAP_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let app = XCUIApplication()
        defer { app.terminate() }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func dismissPermission() {
            for alert in [system.alerts.firstMatch, app.alerts.firstMatch] where alert.exists {
                let decline = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Don")).firstMatch
                XCTAssertTrue(decline.exists, "Unexpected alert; stop capture")
                #if os(tvOS)
                XCUIRemote.shared.press(.menu)
                #else
                decline.tap()
                #endif
                XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
            }
        }
        func launch(alarm: String?, snoozed: String? = nil) {
            // Clear has no fixed fixture clock. Omit FDNow so Demo advances with real time.
            // Every data source remains the bundled DemoHouse; never forward the runner's credentials.
            app.launchArguments = ["-FDDemo", "YES", "-FDScenario", "clear", "-FDSpace", "snapshot", "-FDCaptureAmbient", "still"]
            app.launchEnvironment = ["OMARCHY_CAPTURE_READ_ONLY": "1", "OW_REDUCE_MOTION": "0",
                "OMARCHY_HA_URL": "http://127.0.0.1:9", "OMARCHY_WALLHUB_URL": "http://127.0.0.1:9",
                "OMARCHY_HA_TOKEN": "offline-capture", "OMARCHY_WALLHUB_TOKEN": "offline-capture"]
            #if os(iOS) || os(tvOS) || os(watchOS)
            if env["FD_CAPTURE_ASSERT_ALARM_LAYOUT"] == "1" { app.launchEnvironment["FD_CAPTURE_ALARM_LAYOUT"] = "1" }
            #endif
            if let alarm { app.launchEnvironment["OW_ALARM"] = alarm }
            if let snoozed { app.launchEnvironment["OW_SNOOZE"] = snoozed }
            app.launch()
        }
        // Resolve first-launch notification authorization before the timed alarm run.
        launch(alarm: nil)
        Thread.sleep(forTimeInterval: 3)
        dismissPermission()
        XCTAssertTrue(app.buttons["demo-house-chip"].firstMatch.waitForExistence(timeout: 15), "Demo proof missing")
        app.terminate()
        // Stills are the default and the only route selected by the next slot runner.
        // Never wait for liftoff: LaunchSequence transitions to Briefing at T+5.
        if env["FD_CAPTURE_MODE", default: "stills"] == "stills" {
            #if os(iOS)
            XCUIDevice.shared.orientation = .portrait
            let version = env["FD_CAPTURE_STILL_VERSION", default: "v2"]
            XCTAssertTrue(["v2", "v3"].contains(version))
            let name = (env["FD_CAPTURE_DEVICE"] == "ipad" ? "ipad-alarm-" : "iphone-alarm-") + version + "-full"
            let scheme = "CapturesiOS"
            #elseif os(tvOS)
            let version = env["FD_CAPTURE_STILL_VERSION", default: "v2"]
            XCTAssertTrue(["v2", "v3"].contains(version))
            let name = "appletv-alarm-" + version + "-full"
            let scheme = "CapturesTV"
            #else
            let version = env["FD_CAPTURE_STILL_VERSION", default: "v2"]
            XCTAssertTrue(["v2", "v3"].contains(version))
            let prefix = env["FD_CAPTURE_DEVICE"] == "watch42" ? "watch42-alarm-" : "watch-alarm-"
            let name = prefix + version + "-full"
            let scheme = "CapturesWatch"
            #endif
            // Three minutes of countdown leaves launch/automation overhead far from T+5.
            launch(alarm: "180")
            dismissPermission()
            let countdown = app.staticTexts["launch-countdown"].firstMatch
            XCTAssertTrue(countdown.waitForExistence(timeout: 20), "Alarm countdown missing; do not capture Briefing")
            XCTAssertTrue(app.buttons["demo-house-chip"].firstMatch.exists, "Demo proof missing")
            #if os(tvOS)
            // TV intentionally hides the alarm strip until a directional remote input.
            // Down reveals it without advancing liftoff or activating Snooze.
            XCUIRemote.shared.press(.down)
            #endif
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Snooze")).firstMatch.waitForExistence(timeout: 5))
            #if os(iOS) || os(tvOS)
            var layoutFrames: [String: Any] = [:]
            func assertAlarmLayout() {
                guard env["FD_CAPTURE_ASSERT_ALARM_LAYOUT"] == "1" else { return }
                let rocket = app.descendants(matching: .any)["launch-rocket-pad-frame"].firstMatch
                let safe = app.descendants(matching: .any)["launch-countdown-safe-frame"].firstMatch
                let fittedCountdown = app.staticTexts["launch-countdown"].firstMatch
                XCTAssertTrue(rocket.waitForExistence(timeout: 5), "Missing rendered rocket/pad frame")
                XCTAssertTrue(safe.exists && fittedCountdown.exists, "Missing countdown geometry")
                guard rocket.exists && safe.exists && fittedCountdown.exists else { return }
                XCTAssertFalse(rocket.frame.isEmpty, "Rocket probe: \(rocket.frame); countdown: \(fittedCountdown.frame)")
                XCTAssertFalse(safe.frame.isEmpty)
                XCTAssertFalse(fittedCountdown.frame.isEmpty)
                XCTAssertTrue(safe.frame.insetBy(dx: -0.5, dy: -0.5).contains(fittedCountdown.frame), "Countdown exceeds safe area minus standard margins")
                func rect(_ frame: CGRect) -> [String: Double] { ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height] }
                layoutFrames["rocket_pad"] = rect(rocket.frame)
                layoutFrames["safe_area_minus_margins"] = rect(safe.frame)
                layoutFrames["countdown"] = rect(fittedCountdown.frame)
                #if os(tvOS)
                let background = app.descendants(matching: .any)["launch-scene-background-frame"].firstMatch
                XCTAssertTrue(background.waitForExistence(timeout: 5), "Missing full-bleed Canvas geometry")
                guard background.exists else { return }
                let screen = app.windows.firstMatch.frame
                XCTAssertFalse(background.frame.isEmpty)
                XCTAssertEqual(background.frame, screen, "TV sky background must cover the screen bounds")
                layoutFrames["scene_background"] = rect(background.frame)
                layoutFrames["screen_bounds"] = rect(screen)
                #endif
                for name in ["snooze", "scrub", "up", "advance", "now"] {
                    let button = app.buttons["launch-action-" + name].firstMatch
                    XCTAssertTrue(button.exists, "Missing alarm action: \(name)")
                    guard button.exists else { continue }
                    XCTAssertFalse(button.frame.isEmpty)
                    XCTAssertFalse(rocket.frame.intersects(button.frame), "Rocket/pad intersects \(name)")
                    layoutFrames[name] = rect(button.frame)
                }
            }
            assertAlarmLayout()
            #endif
            #if os(watchOS)
            var watchLayoutFrames: [String: Any] = [:]
            if env["FD_CAPTURE_ASSERT_ALARM_LAYOUT"] == "1" {
                let title = app.staticTexts["watch-launch-title"].firstMatch
                let timer = app.staticTexts["launch-countdown"].firstMatch
                let chip = app.buttons["demo-house-chip"].firstMatch
                XCTAssertTrue(title.exists && timer.exists)
                func assertNoAppClock() {
                    // Scope to app-owned alarm content: the watchOS system clock is outside it.
                    // Anchoring excludes T-minus and any contextual "Up by" deadline label.
                    let clocks = app.scrollViews["watch-alarm-scroll"].staticTexts.matching(
                        NSPredicate(format: "label MATCHES %@", "^[0-9]{1,2}:[0-9]{2}(?:[\\s\\u00a0\\u202f]*[AaPp][Mm])?$"))
                    let visible = clocks.allElementsBoundByIndex.filter {
                        !$0.frame.isEmpty && app.windows.firstMatch.frame.intersects($0.frame)
                    }
                    XCTAssertEqual(visible.count, 0, "watchOS provides the clock; alarm content must show no app time")
                    watchLayoutFrames["visible_app_time_count"] = visible.count
                }
                assertNoAppClock()
                XCTAssertEqual(chip.value as? String, "Demo", "Watch chip must use the non-truncating short form")
                XCTAssertFalse(app.buttons["Close"].exists, "Active Watch alarm must not have a sheet X")
                XCTAssertFalse(app.buttons["Dismiss"].exists, "Active Watch alarm must not have a sheet X")
                func rect(_ frame: CGRect) -> [String: Double] { ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height] }
                func assertVisibleControlSeparation() {
                    for key in ["snooze", "scrub", "advance", "now", "up"] {
                        let control = app.buttons["launch-action-" + key].firstMatch
                        guard control.exists && !control.frame.isEmpty else { continue }
                        if timer.exists && !timer.frame.isEmpty { XCTAssertFalse(control.frame.intersects(timer.frame), "Watch control intersects countdown: \(key)") }
                        if title.exists && !title.frame.isEmpty { XCTAssertFalse(control.frame.intersects(title.frame), "Watch control intersects title: \(key)") }
                        watchLayoutFrames[key] = rect(control.frame)
                    }
                }
                assertVisibleControlSeparation()
                watchLayoutFrames["title"] = rect(title.frame)
                watchLayoutFrames["countdown"] = rect(timer.frame)
                watchLayoutFrames["demo_chip"] = rect(chip.frame)
                watchLayoutFrames["demo_short_form"] = chip.value as? String
                let up = app.buttons["launch-action-up"].firstMatch
                // XCTest's Watch-specific Crown API verifies the same scroll path as the wrist.
                func crownReveal(_ element: XCUIElement, delta: CGFloat) {
                    let viewport = app.windows.firstMatch.frame
                    for _ in 0..<10 {
                        if element.isHittable && viewport.contains(element.frame) { return }
                        XCUIDevice.shared.rotateDigitalCrown(delta: delta)
                        Thread.sleep(forTimeInterval: 0.4)
                    }
                    XCTAssertTrue(element.isHittable && viewport.contains(element.frame), "Digital Crown must fully reveal \(element.identifier)")
                }
                // An upward gesture moves the content upward, revealing the lower actions.
                let scrub = app.buttons["launch-action-scrub"].firstMatch
                crownReveal(scrub, delta: 0.25)
                assertVisibleControlSeparation()
                crownReveal(up, delta: 0.25)
                assertVisibleControlSeparation()
                watchLayoutFrames["secondary_up_scrolled"] = rect(up.frame)
                crownReveal(chip, delta: -0.5)
                XCTAssertTrue(chip.frame.minY < timer.frame.minY)
                XCTAssertFalse(chip.frame.intersects(timer.frame))
                XCTAssertTrue(app.windows.firstMatch.frame.contains(timer.frame), "Watch countdown must fit the screen")
                assertVisibleControlSeparation()
                assertNoAppClock()
                watchLayoutFrames["crown_scroll_passed"] = true
                watchLayoutFrames["assertions_passed"] = true
            }
            #endif
            let countdownLabel = countdown.label
            XCTAssertTrue(countdownLabel.hasPrefix("T-"))
            let capturedAt = Date()
            let shot = XCUIScreen.main.screenshot()
            // Re-check after screenshot too; discard the capture if its state changed.
            XCTAssertTrue(countdown.exists && countdown.label.hasPrefix("T-"), "Alarm ended during screenshot")
            #if os(iOS) || os(tvOS)
            assertAlarmLayout()
            #endif
            let target = directory.appendingPathComponent(name + ".png")
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "Never overwrite a capture")
            try shot.pngRepresentation.write(to: target)
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
            var metadata: [String: Any] = ["captured_at": ISO8601DateFormatter().string(from: capturedAt),
                "demo": true, "state": "alarm", "countdown_label": countdownLabel, "scheme": scheme,
                "ambient": "still", "capture_route": "XCUIScreen.main.screenshot", "launch_arguments": app.launchArguments,
                "label": "Real app · sample data"]
            #if os(iOS) || os(tvOS)
            if env["FD_CAPTURE_ASSERT_ALARM_LAYOUT"] == "1" { metadata["alarm_layout_frames"] = layoutFrames }
            #endif
            #if os(watchOS)
            if env["FD_CAPTURE_ASSERT_ALARM_LAYOUT"] == "1" { metadata["watch_alarm_layout_frames"] = watchLayoutFrames }
            #endif
            try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("capture.json"))
            return
        }
        XCTFail("Only alarm stills are supported")
    }
}
