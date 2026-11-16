import XCTest

/// Drives the app for screenshots: `scripts/capture.sh` runs this one test with a list of steps.
///
/// Environment (set by the script through `TEST_RUNNER_…`):
///   CAP_DIR    folder on the Mac for the PNGs (the simulator's test runner can write there)
///   CAP_STEPS  steps separated by ";" — wait:<s> · shot:<name> · tap:<label> · press:<label>:<s> · swipeUp · swipeDown ·
///              swipeLeft · swipeRight · landscape · portrait · remote:<up|down|left|right|select|menu|playPause> ·
///              crown:<delta> · home · app:<bundle id> (later steps act on that app) · dump:<name> (accessibility tree) ·
///              tapAt:<x>,<y> · pressAt:<x>,<y>:<s> (fractions of the current app's size) ·
///              audit:<name> (Apple's accessibility audit of the screen → audit-<name>.txt) ·
///              type:<text> · tapIf:<label> (tap when present) · dragAt:<x1>,<y1>,<x2>,<y2> ·
///              launchBurst:<name> (14 frames of a cold start → <name>-01…14.png)
///   CAP_ARGS   launch arguments for the app (e.g. the Dynamic Type size)
///   OW_… / OMARCHY_…  passed on to the app as its launch environment
/// Screenshots collected on a second thread while the app is starting.
final class FrameBurst: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [Data] = []
    private let done = DispatchSemaphore(value: 0)
    func add(_ d: Data) { lock.lock(); frames.append(d); lock.unlock() }
    func finish() { done.signal() }
    func wait() { done.wait() }
    var all: [Data] { lock.lock(); defer { lock.unlock() }; return frames }
}

final class CaptureTests: XCTestCase {
    static func name(_ t: XCUIAccessibilityAuditType) -> String {
        var names: [String] = []
        if t.contains(.contrast) { names.append("contrast") }
        if t.contains(.elementDetection) { names.append("element detection") }
        if t.contains(.hitRegion) { names.append("hit region") }
        if t.contains(.sufficientElementDescription) { names.append("description") }
        if t.contains(.dynamicType) { names.append("dynamic type") }
        if t.contains(.textClipped) { names.append("text clipped") }
        if t.contains(.trait) { names.append("trait") }
        return names.isEmpty ? "other(\(t.rawValue))" : names.joined(separator: "+")
    }

    @MainActor func testCapture() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let dir = URL(fileURLWithPath: env["CAP_DIR"] ?? NSTemporaryDirectory())
        let app = XCUIApplication()
        defer { app.terminate() }
        for (k, v) in env where k.hasPrefix("OW_") || k.hasPrefix("OMARCHY_") { app.launchEnvironment[k] = v }
        // CAP_ARGS: launch arguments, e.g. "-UIPreferredContentSizeCategoryName UICTContentSizeCategoryXXL" for Dynamic Type.
        app.launchArguments += (env["CAP_ARGS"] ?? "").split(separator: " ").map(String.init)
        var target = app
        var launched = false
        func launchIfNeeded() { if !launched { app.launch(); launched = true } }

        for raw in (env["CAP_STEPS"] ?? "wait:10;shot:capture").split(separator: ";") {
            let parts = raw.trimmingCharacters(in: .whitespaces).split(separator: ":", maxSplits: 2).map(String.init)
            guard let verb = parts.first else { continue }
            let arg = parts.count > 1 ? parts[1] : ""
            switch verb {
            case "landscape", "portrait":
                #if os(iOS)
                XCUIDevice.shared.orientation = verb == "landscape" ? .landscapeLeft : .portrait
                #endif
            case "wait":
                launchIfNeeded()
                Thread.sleep(forTimeInterval: Double(arg) ?? 3)
            case "route":
                if launched { app.terminate() }
                app.launchEnvironment["OW_OPEN"] = parts.dropFirst().joined(separator: ":")
                app.launch(); launched = true
            case "env":
                app.launchEnvironment[arg] = parts.count > 2 ? parts.dropFirst(2).joined(separator: ":") : ""
            case "shot":
                launchIfNeeded()
                let png = XCUIScreen.main.screenshot().pngRepresentation
                try png.write(to: dir.appendingPathComponent("\(arg.isEmpty ? "capture" : arg).png"))
            case "wallpaperClock":
                #if os(iOS) || os(tvOS)
                try captureWallpaperClockMatrix(app: app, directory: dir)
                launched = false
                #endif
            case "wallpaperAcceptance":
                #if os(iOS) || os(tvOS)
                try captureWallpaperAcceptance(app: app, directory: dir)
                launched = false
                #endif
            case "ambientMatrix", "ambientGoldens":
                #if os(iOS)
                try captureAmbientMatrix(app: app, directory: dir, goldensOnly: verb == "ambientGoldens")
                launched = false
                #else
                break
                #endif
            case "ambientClock":
                launchIfNeeded()
                let clock = app.descendants(matching: .any)["ambient-clock"].firstMatch
                XCTAssertTrue(clock.waitForExistence(timeout: 10))
                let frame = clock.frame
                let record: [String: Double] = ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height]
                try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]).write(to: dir.appendingPathComponent("\(arg)-clock.json"))
                try XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("\(arg).png"))
            case "assert":
                launchIfNeeded()
                let deadline = Date().addingTimeInterval(arg == "demo-house-chip" ? 15 : 8)
                var found = false
                while !found && Date() < deadline {
                    let identifiers = [app.buttons[arg].firstMatch, app.staticTexts[arg].firstMatch,
                                       app.otherElements[arg].firstMatch, app.images[arg].firstMatch]
                    for element in identifiers {
                        let remaining = deadline.timeIntervalSinceNow
                        if remaining <= 0 { break }
                        if element.waitForExistence(timeout: min(0.25, remaining)) { found = true; break }
                    }
                    if !found {
                        let label = NSPredicate(format: "label == %@", arg)
                        for element in [app.buttons.matching(label).firstMatch, app.staticTexts.matching(label).firstMatch] {
                            let remaining = deadline.timeIntervalSinceNow
                            if remaining <= 0 { break }
                            if element.waitForExistence(timeout: min(0.25, remaining)) { found = true; break }
                        }
                    }
                }
                XCTAssertTrue(found, "Missing expected control: \(arg)")
            case "assertFocused":
                launchIfNeeded()
                #if os(tvOS)
                let element = app.buttons.matching(NSPredicate(format: "label == %@ OR identifier == %@", arg, arg)).firstMatch
                XCTAssertTrue(element.waitForExistence(timeout: 8) && element.hasFocus, "Expected default focus")
                #endif
            case "dump":
                launchIfNeeded()
                try target.debugDescription.write(to: dir.appendingPathComponent("\(arg.isEmpty ? "dump" : arg).txt"), atomically: true, encoding: .utf8)
            case "audit":
                // Apple's accessibility audit of what is on screen: missing labels, clipped text, contrast, small targets…
                launchIfNeeded()
                var lines: [String] = []
                do {
                    try target.performAccessibilityAudit { issue in
                        let el = issue.element
                        lines.append("\(Self.name(issue.auditType)) | \(issue.compactDescription) | \(el?.label ?? "") | \(el.map { "\(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "")")
                        return true
                    }
                } catch { lines.append("audit could not run: \(error.localizedDescription)") }
                try (lines.isEmpty ? "no issues\n" : lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("audit-\(arg.isEmpty ? "screen" : arg).txt"), atomically: true, encoding: .utf8)
            case "app":
                launchIfNeeded()
                target = arg.isEmpty ? app : XCUIApplication(bundleIdentifier: arg)
            case "tapButton":
                launchIfNeeded()
                let button = target.buttons[arg].firstMatch
                XCTAssertTrue(button.waitForExistence(timeout: 8), "Missing button: \(arg)")
                #if os(tvOS)
                XCTAssertTrue(button.hasFocus, "Button must have focus before Select: \(arg)")
                XCUIRemote.shared.press(.select)
                #else
                button.tap()
                #endif
            case "tap", "press":
                launchIfNeeded()
                let el = target.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR identifier == %@", arg, arg)).firstMatch
                XCTAssertTrue(el.waitForExistence(timeout: 8), "nothing labelled \(arg)")
                #if os(tvOS)
                XCUIRemote.shared.press(.select)
                #else
                if verb == "press" { el.press(forDuration: Double(parts.count > 2 ? parts[2] : "") ?? 1.5) } else { el.tap() }
                #endif
            case "type":
                launchIfNeeded()
                #if os(iOS)
                target.typeText(arg)
                #endif
            case "tapIf":
                // Like tap, but moves on quietly when nothing with that label shows up within 3 s.
                launchIfNeeded()
                #if !os(tvOS)
                let el = target.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR identifier == %@", arg, arg)).firstMatch
                if el.waitForExistence(timeout: 3) { el.tap() }
                #endif
            case "dragAt":
                // dragAt:0.1,0.0,0.1,0.6 — drag in the current app from one point to another (fractions of its size).
                launchIfNeeded()
                #if !os(tvOS)
                let v = arg.split(separator: ",").compactMap { Double($0) }
                if v.count == 4 {
                    let from = target.coordinate(withNormalizedOffset: CGVector(dx: v[0], dy: v[1]))
                    from.press(forDuration: 0.05, thenDragTo: target.coordinate(withNormalizedOffset: CGVector(dx: v[2], dy: v[3])))
                }
                #endif
            case "launchBurst":
                // Photographs the first second of a cold start (the launch screen is gone before a normal screenshot).
                app.terminate()
                let frames = FrameBurst()
                let burst = Thread { for _ in 0..<14 { frames.add(XCUIScreen.main.screenshot().pngRepresentation); usleep(60_000) } ; frames.finish() }
                burst.start()
                app.launch(); launched = true
                frames.wait()
                for (i, png) in frames.all.enumerated() { try png.write(to: dir.appendingPathComponent(String(format: "%@-%02d.png", arg.isEmpty ? "launch" : arg, i + 1))) }
            case "tapAt", "pressAt":
                // tapAt:0.5,0.8 · pressAt:0.5,0.5:1.5 — a point in the current app, as fractions of its width and height.
                launchIfNeeded()
                #if !os(tvOS)
                let xy = arg.split(separator: ",").compactMap { Double($0) }
                if xy.count == 2 {
                    let point = target.coordinate(withNormalizedOffset: CGVector(dx: xy[0], dy: xy[1]))
                    if verb == "pressAt" { point.press(forDuration: Double(parts.count > 2 ? parts[2] : "") ?? 1.5) } else { point.tap() }
                }
                #endif
            case "swipeUp", "swipeDown", "swipeLeft", "swipeRight":
                launchIfNeeded()
                #if !os(tvOS)
                switch verb {
                case "swipeUp": target.swipeUp()
                case "swipeDown": target.swipeDown()
                case "swipeLeft": target.swipeLeft()
                default: target.swipeRight()
                }
                #endif
            case "remote":
                #if os(tvOS)
                launchIfNeeded()
                let buttons: [String: XCUIRemote.Button] = ["up": .up, "down": .down, "left": .left, "right": .right, "select": .select, "menu": .menu, "playPause": .playPause]
                if let b = buttons[arg] { XCUIRemote.shared.press(b) }
                #endif
            case "crown":
                #if os(watchOS)
                launchIfNeeded()
                XCUIDevice.shared.rotateDigitalCrown(delta: Double(arg) ?? 1)
                #endif
            case "home":
                #if !os(tvOS)
                launchIfNeeded()
                XCUIDevice.shared.press(.home)
                #endif
            default:
                XCTFail("unknown step \(raw)")
            }
        }
    }

    /// Adds every Flight Day widget size to the Home Screen through the system's own widget gallery and photographs
    /// each one once it has loaded (`scripts/capture.sh ios widgets`). CAP_WIDGETS = how many gallery pages there are.
    #if os(iOS)
    /// Places the Lock Screen (accessory) widgets through the system's Lock Screen editor, a few at a time because the
    /// area only holds four small or two wide ones, and photographs the Lock Screen after each round
    /// (`scripts/capture.sh ios lockwidgets`). CAP_ROUND picks one round (1…3); default is all.
    @MainActor func testLockScreenWidgets() throws {
        let env = ProcessInfo.processInfo.environment
        let dir = URL(fileURLWithPath: env["CAP_DIR"] ?? NSTemporaryDirectory())
        let prefix = env["CAP_NAME"] ?? "lockwidget"
        let app = XCUIApplication()
        for (k, v) in env where k.hasPrefix("OW_") || k.hasPrefix("OMARCHY_") { app.launchEnvironment[k] = v }
        app.launch()
        Thread.sleep(forTimeInterval: 12)
        XCUIDevice.shared.press(.home)
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func point(_ x: Double, _ y: Double) -> XCUICoordinate { sb.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        func shot(_ name: String) throws { try XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("\(name).png")) }
        func dump(_ name: String) { try? sb.debugDescription.write(to: dir.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8) }

        // (page in the picker, widget name, size)
        let rounds: [[(Int, String, String)]] = [
            [(0, "Next Launch", "Circular"), (2, "Wake Time", "Circular"), (3, "Wake & Launch", "Circular")],
            [(0, "Next Launch", "Rectangular"), (3, "Wake & Launch", "Rectangular")],
            [(1, "Next Event", "Rectangular"), (2, "Wake Time", "Rectangular")],
        ]
        let only = Int(env["CAP_ROUND"] ?? "")
        for (r, round) in rounds.enumerated() where only == nil || only == r + 1 {
            Thread.sleep(forTimeInterval: 1.5)
            point(0.2, 0.0).press(forDuration: 0.05, thenDragTo: point(0.2, 0.7))          // pull the Lock Screen down
            Thread.sleep(forTimeInterval: 2)
            point(0.5, 0.45).press(forDuration: 1.8)
            XCTAssertTrue(sb.buttons["Customize"].waitForExistence(timeout: 6), "Lock Screen gallery did not open")
            sb.buttons["Customize"].tap()
            Thread.sleep(forTimeInterval: 2)
            let lock = sb.descendants(matching: .any).matching(NSPredicate(format: "label == 'Lock Screen'")).firstMatch
            if lock.waitForExistence(timeout: 2) { lock.tap() }
            let area = sb.buttons["grouped-widgets-reticle-view"]
            XCTAssertTrue(area.waitForExistence(timeout: 6), "Lock Screen editor did not open")
            area.tap()
            Thread.sleep(forTimeInterval: 2)
            // Clear what an earlier round left in the area.
            for _ in 0..<4 {
                let remove = sb.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove' AND NOT (label CONTAINS 'Flashlight') AND NOT (label CONTAINS 'Camera')")).firstMatch
                guard remove.waitForExistence(timeout: 1) else { break }
                remove.tap()
                Thread.sleep(forTimeInterval: 0.6)
            }
            dump("\(prefix)-editor-\(r + 1)")
            sb.swipeUp()
            let cell = sb.cells["Flight Day"]
            XCTAssertTrue(cell.waitForExistence(timeout: 6), "Flight Day is not in the Lock Screen widget list")
            cell.tap()
            Thread.sleep(forTimeInterval: 3)
            var page = 0
            for (target, name, size) in round {
                while page < target { point(0.85, 0.72).press(forDuration: 0.05, thenDragTo: point(0.15, 0.72)); page += 1; Thread.sleep(forTimeInterval: 0.9) }
                try shot("\(prefix)-picker-\(name.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "&", with: "and"))")
                let b = sb.buttons.matching(NSPredicate(format: "label == %@ AND value CONTAINS %@", "Flight Day, \(name)", size)).firstMatch
                XCTAssertTrue(b.waitForExistence(timeout: 4), "\(name) \(size) is not offered")
                b.tap()
                Thread.sleep(forTimeInterval: 1)
            }
            if sb.buttons["close"].waitForExistence(timeout: 2) { sb.buttons["close"].tap() }
            Thread.sleep(forTimeInterval: 1)
            point(0.5, 0.1).tap()                                                          // outside the app list: closes it
            Thread.sleep(forTimeInterval: 1.5)
            try shot("\(prefix)-editor-\(r + 1)")
            sb.buttons["editing-done"].tap()
            Thread.sleep(forTimeInterval: 2)
            let pair = sb.buttons.matching(NSPredicate(format: "label CONTAINS 'Wallpaper Pair' OR label CONTAINS 'Set as'")).firstMatch
            if pair.waitForExistence(timeout: 2) { pair.tap() }
            Thread.sleep(forTimeInterval: 2)
            point(0.5, 0.4).tap()                                                          // leave the gallery: back to the Lock Screen
            Thread.sleep(forTimeInterval: 8)                                               // the widgets load their timelines
            try shot("\(prefix)-lockscreen-\(r + 1)")
            XCUIDevice.shared.press(.home)
        }
    }

    @MainActor func testPlaceWidgets() throws {
        let env = ProcessInfo.processInfo.environment
        let dir = URL(fileURLWithPath: env["CAP_DIR"] ?? NSTemporaryDirectory())
        let prefix = env["CAP_NAME"] ?? "widget"
        let app = XCUIApplication()
        for (k, v) in env where k.hasPrefix("OW_") || k.hasPrefix("OMARCHY_") { app.launchEnvironment[k] = v }
        app.launch()                                   // lets the app store its settings and fill the shared caches
        Thread.sleep(forTimeInterval: 14)
        XCUIDevice.shared.press(.home)
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func shot(_ name: String) throws { try XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("\(name).png")) }

        for page in 0..<(Int(env["CAP_WIDGETS"] ?? "") ?? 9) {
            Thread.sleep(forTimeInterval: 1.5)
            sb.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.86)).press(forDuration: 1.6)
            if sb.buttons["Edit Home Screen"].waitForExistence(timeout: 1.5) { sb.buttons["Edit Home Screen"].tap() }
            XCTAssertTrue(sb.buttons["Edit"].waitForExistence(timeout: 5), "Home Screen did not enter edit mode")
            sb.buttons["Edit"].tap()
            sb.buttons["Add Widget"].firstMatch.tap()
            let search = sb.searchFields["Search Widgets"]
            XCTAssertTrue(search.waitForExistence(timeout: 6))
            search.tap(); sb.typeText("Flight Day")
            let cell = sb.cells["Flight Day"]
            XCTAssertTrue(cell.waitForExistence(timeout: 6), "Flight Day is not in the widget gallery")
            cell.tap()
            Thread.sleep(forTimeInterval: 2)
            for _ in 0..<page { sb.swipeLeft(); Thread.sleep(forTimeInterval: 0.7) }
            Thread.sleep(forTimeInterval: 1.5)
            try shot("\(prefix)-gallery-\(page + 1)")
            let add = sb.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Add Widget'")).firstMatch
            XCTAssertTrue(add.waitForExistence(timeout: 5))
            add.tap()
            Thread.sleep(forTimeInterval: 1)
            if sb.buttons["Done"].waitForExistence(timeout: 4) { sb.buttons["Done"].tap() }
            Thread.sleep(forTimeInterval: 7)           // the widget loads its real timeline
            try shot("\(prefix)-home-\(page + 1)")
        }
    }
    #endif
}

#if os(iOS)
extension CaptureTests {
    /// Real local provider and local preferences; no HA transport, credential writes or scheduled system alarms.
    @MainActor func testStandalone() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        defer { app.terminate() }
        app.launchEnvironment = ["OMARCHY_CAPTURE_READ_ONLY": "1", "OW_REDUCE_MOTION": "1"]
        func shot(_ name: String) throws {
            let screenshot = app.screenshot()
            let attachment = XCTAttachment(screenshot: screenshot); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
            if let directory = ProcessInfo.processInfo.environment["CAP_DIR"] {
                try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
            }
        }
        // Maintainer regression: choosing demo must leave setup and reveal its dashboard/chip.
        app.launchArguments = ["-FDOnboardingFake", "YES", "-FDOnboardingFrame", "welcome"]
        app.launch()
        XCTAssertTrue(app.buttons["Try the demo house"].waitForExistence(timeout: 15))
        app.buttons["Try the demo house"].tap()
        XCTAssertTrue(app.buttons["demo-house-chip"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.descendants(matching: .any)["onboarding-find"].exists)
        try shot("fe-a5-demo-entry")
        app.terminate()
        app.launchArguments = ["-FDOnboardingFake", "YES", "-FDOnboardingFrame", "integrations", "-FDOnboardingTimer", "YES"]
        app.launch()
        let title = app.staticTexts["Your house, set up"].firstMatch
        let timer = app.descendants(matching: .any)["onboarding-timer"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        XCTAssertTrue(timer.waitForExistence(timeout: 8))
        XCTAssertFalse(title.frame.intersects(timer.frame), "G3 timer covers the title")
        try shot("fe-a5-iphone-timer-fixed")
        app.terminate()
        app.launchArguments = ["-FDStandaloneCapture", "YES", "-FDOnboardingFake", "YES", "-FDOnboardingFrame", "find", "-FDOnboardingTimer", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["onboarding-standalone"].waitForExistence(timeout: 15))
        try shot("standalone-s2")
        app.buttons["onboarding-standalone"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["onboarding-wake"].waitForExistence(timeout: 8))
        try shot("standalone-wake")
        app.buttons["onboarding-primary"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["onboarding-done"].waitForExistence(timeout: 8))
        try shot("standalone-done")
        app.buttons["onboarding-primary"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["standalone-home"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["standalone-next"].exists)
        XCTAssertFalse(app.tabBars.buttons["House"].exists)
        try shot("standalone-home")
        app.buttons["standalone-schedule"].tap()
        XCTAssertTrue(app.buttons["standalone-save"].waitForExistence(timeout: 8))
        try shot("standalone-editor")
        app.buttons["standalone-save"].tap()
        app.terminate()
        app.launchArguments = ["-FDStandaloneCapture", "YES"]
        app.launch()
        XCTAssertTrue(app.staticTexts["standalone-next"].waitForExistence(timeout: 15))
        try shot("standalone-restored")
        app.buttons["standalone-preview"].tap()
        XCTAssertTrue(app.buttons["standalone-alarm-stop"].waitForExistence(timeout: 8))
        try shot("standalone-dawn")
        Thread.sleep(forTimeInterval: 51)
        XCTAssertTrue(app.staticTexts["Good morning"].waitForExistence(timeout: 3))
        try shot("standalone-liftoff")
        if app.buttons["standalone-alarm-stop"].exists { app.buttons["standalone-alarm-stop"].tap() }
        XCTAssertTrue(app.buttons["standalone-goodnight"].waitForExistence(timeout: 8))
        app.buttons["standalone-goodnight"].tap()
        XCTAssertTrue(app.buttons["standalone-night-stop"].waitForExistence(timeout: 8))
        try shot("standalone-night")
        app.buttons["standalone-night-stop"].tap()
    }

    /// Isolated recordings only; no real connection, permissions, or Keychain saves.
    @MainActor func testOnboardingFrames() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        defer { app.terminate() }
        let coreOnly = ProcessInfo.processInfo.environment["FD_ONBOARDING_CAPTURE_SCOPE"] == "core"
        let frames = coreOnly ? ["integrations", "wake", "done"] : ["welcome", "find", "signIn", "integration", "screen", "integrations", "wake", "done"]
        for frame in frames {
            app.terminate()
            app.launchArguments = ["-FDOnboardingFake", "YES", "-FDOnboardingTimer", "YES", "-FDOnboardingFrame", frame] + (ProcessInfo.processInfo.environment["CAP_ARGS"] ?? "").split(separator: " ").map(String.init)
            app.launchEnvironment = ["OMARCHY_CAPTURE_READ_ONLY": "1", "FD_ONBOARDING_SCENARIO": "first", "OW_REDUCE_MOTION": "1"]
            app.launch()
            if !app.descendants(matching: .any)["onboarding-" + frame].waitForExistence(timeout: 15) {
                let tree = XCTAttachment(string: app.debugDescription); tree.name = "missing-" + frame; tree.lifetime = .keepAlways; add(tree)
                let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "missing-" + frame; screenshot.lifetime = .keepAlways; add(screenshot)
                XCTFail("Missing onboarding frame: " + frame); return
            }
            XCTAssertTrue(app.descendants(matching: .any)["onboarding-timer"].exists)
            let shot = app.screenshot()
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = "onboarding-" + frame; attachment.lifetime = .keepAlways; add(attachment)
            if let directory = ProcessInfo.processInfo.environment["CAP_DIR"] {
                try shot.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent("onboarding-" + frame + ".png"))
            }
        }
        for scenario in (coreOnly ? ["bare-minimum"] : ["first", "second", "non-admin", "missing", "bare-minimum"]) {
            app.terminate()
            app.launchArguments = ["-FDOnboardingFake", "YES", "-FDOnboardingTimer", "YES", "-FDOnboardingFrame", "signIn"]
            app.launchEnvironment["FD_ONBOARDING_SCENARIO"] = scenario
            app.launch()
            let primary = app.buttons["onboarding-primary"]
            XCTAssertTrue(primary.waitForExistence(timeout: 12))
            primary.tap()
            for _ in 0..<6 {
                if app.descendants(matching: .any)["onboarding-done"].exists { break }
                if scenario == "missing", app.buttons["Skip for now"].exists { app.buttons["Skip for now"].tap() }
                else { primary.tap() }
            }
            XCTAssertTrue(app.descendants(matching: .any)["onboarding-done"].waitForExistence(timeout: 8))
            if scenario == "bare-minimum" {
                let attachment = XCTAttachment(screenshot: app.screenshot())
                attachment.name = "g3-bare-minimum-done"; attachment.lifetime = .keepAlways; add(attachment)
                if let directory = ProcessInfo.processInfo.environment["CAP_DIR"] { try app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent("bare-minimum-done.png")) }
            }
        }
        app.terminate()
        app.launchArguments = ["-FDOnboardingFake", "YES", "-FDOnboardingTimer", "YES", "-FDOnboardingFrame", "find"]
        app.launch()
        XCTAssertTrue(app.buttons["onboarding-standalone"].waitForExistence(timeout: 8))
        app.buttons["onboarding-standalone"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["onboarding-wake"].waitForExistence(timeout: 8))
        app.buttons["onboarding-primary"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["onboarding-done"].waitForExistence(timeout: 8))
        let standalone = XCTAttachment(screenshot: app.screenshot()); standalone.name = "standalone-done"; standalone.lifetime = .keepAlways; add(standalone)
        if let directory = ProcessInfo.processInfo.environment["CAP_DIR"] { try app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent("standalone-done.png")) }
    }
}
#endif

#if os(iOS)
extension CaptureTests {
    /// Captures one screen through real app launches; no house endpoints or credential files.
    @MainActor private func captureAmbientMatrix(app: XCUIApplication, directory: URL, goldensOnly: Bool = false) throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let matrixDirectory = directory.appendingPathComponent("bugb-ipad")
        try FileManager.default.createDirectory(at: matrixDirectory, withIntermediateDirectories: true)
        var baseline: CGRect?
        var records: [[String: Any]] = []
        var assertions = 0
        func check(_ value: Bool, _ message: String) { assertions += 1; XCTAssertTrue(value, message) }
        let modes = ["still", "animated", "wallpaper", "stream"]
        let samples: [(String, String, Bool)] = [
            ("0600", "2026-11-17T06:00:00-05:00", false),
            ("1200", "2026-11-17T12:00:00-05:00", false),
            ("1800", "2026-11-17T18:00:00-05:00", false),
            ("Tminus30", "2026-11-18T02:44:00Z", true)
        ]
        func launch(_ mode: String, _ sample: String, _ now: String, countdown: Bool, calm: Bool = false) throws {
            app.terminate()
            app.launchArguments = ["-FDDemo", "YES", "-FDScenario", "clear", "-FDNow", now, "-FDSpace", "snapshot"]
            app.launchEnvironment = ["OW_OPEN": "omarchywall://ambient", "OW_AMBIENT": mode,
                "OW_TRACK": "76617033-4dc0-4448-b50c-e5b0d5a18539", "OMARCHY_CAPTURE_READ_ONLY": "1",
                "OW_REDUCE_MOTION": calm ? "1" : "0"]
            app.launch()
            let clock = app.descendants(matching: .any)["ambient-clock"].firstMatch
            check(clock.waitForExistence(timeout: 20), "Ambient clock missing: \(mode)/\(sample)")
            Thread.sleep(forTimeInterval: 2)
            let systemAlert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
            if systemAlert.exists {
                let decline = systemAlert.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Don")).firstMatch
                check(decline.exists, "Unexpected system dialog obscures Ambient")
                decline.tap()
            }
            check(!systemAlert.exists, "System permission dialog obscures capture")
            let frame = clock.frame
            check(frame.width > 0 && frame.height > 0, "Clock has no frame")
            let shot = XCUIScreen.main.screenshot()
            let image = shot.image
            let pixels = Double(max(image.cgImage?.width ?? 1, image.cgImage?.height ?? 1))
            let scale = pixels / max(app.frame.width, app.frame.height)
            if let origin = baseline {
                check(hypot(frame.minX-origin.minX, frame.minY-origin.minY) * scale <= 3.01, "Clock moved: \(mode)/\(sample) \(origin) -> \(frame)")
                check(abs(frame.width-origin.width) < 0.01 && abs(frame.height-origin.height) < 0.01, "Clock resized: \(mode)/\(sample)")
            } else { baseline = frame }
            let slotTexts = app.staticTexts.allElementsBoundByIndex.filter {
                $0.frame.minX >= frame.minX - 1 && $0.frame.maxX <= frame.maxX + 1 &&
                $0.frame.minY >= frame.maxY - 0.1 && $0.frame.minY < frame.maxY + 9 * 26
            }
            for text in slotTexts { check(text.frame.height <= 26.1, "Ambient line wrapped: \(text.label)") }
            let countdownButton = app.buttons["Open Flight Director"].firstMatch
            check(countdownButton.exists == countdown, "Countdown window mismatch: \(mode)/\(sample)")
            check(!app.buttons["Close"].exists, "Flight Director opened automatically")
            let name = mode + "-" + sample
            try shot.pngRepresentation.write(to: matrixDirectory.appendingPathComponent(name + ".png"))
            let fields: [String: Double] = ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height, "displayScale": scale]
            try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]).write(to: matrixDirectory.appendingPathComponent(name + "-clock.json"))
            records.append(["mode": mode, "sample": sample, "now": now, "frame": fields, "countdown": countdown, "calm": calm])
        }
        for mode in modes { for sample in samples { try launch(mode, sample.0, sample.1, countdown: sample.2) } }
        if goldensOnly {
            try JSONSerialization.data(withJSONObject: ["assertions": assertions, "captures": records.count, "records": records], options: [.sortedKeys, .prettyPrinted])
                .write(to: matrixDirectory.appendingPathComponent("receipt.json"))
            print("BUGB GOLDENS PASS: \(assertions) assertions, \(records.count) captures")
            app.terminate()
            return
        }
        // Digit-count changes and a 1-axis step at every quarter-hour.
        for sample in [("0959", "2026-11-17T09:59:00-05:00"), ("1000", "2026-11-17T10:00:00-05:00"),
                       ("1015", "2026-11-17T10:15:00-05:00"), ("1030", "2026-11-17T10:30:00-05:00"), ("1045", "2026-11-17T10:45:00-05:00")] {
            try launch("still", sample.0, sample.1, countdown: false)
        }
        let driftRecords = Array(records.suffix(4))
        for index in 1..<driftRecords.count {
            let a = driftRecords[index-1]["frame"] as! [String: Double], b = driftRecords[index]["frame"] as! [String: Double]
            check(hypot(a["x"]!-b["x"]!, a["y"]!-b["y"]!) * b["displayScale"]! <= 1.01, "Drift exceeds 1 px per 15 minutes")
        }
        for sample in [("Tminus60-outside", "2026-11-18T02:13:59Z", false), ("Tminus60", "2026-11-18T02:14:00Z", true),
                       ("Tplus20", "2026-11-18T03:34:00Z", true), ("Tplus20-outside", "2026-11-18T03:34:01Z", false)] {
            try launch("still", sample.0, sample.1, countdown: sample.2)
        }
        try launch("still", "calm", "2026-11-17T10:15:00-05:00", countdown: false, calm: true)
        try launch("still", "tap-only", "2026-11-18T02:44:00Z", countdown: true)
        app.buttons["Open Flight Director"].firstMatch.tap()
        check(app.buttons["Close"].firstMatch.waitForExistence(timeout: 10), "Tap did not open Flight Director")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: matrixDirectory.appendingPathComponent("director-after-tap.png"))
        try JSONSerialization.data(withJSONObject: ["assertions": assertions, "captures": records.count + 1, "records": records], options: [.sortedKeys, .prettyPrinted])
            .write(to: matrixDirectory.appendingPathComponent("receipt.json"))
        print("BUGB PASS: \(assertions) assertions, \(records.count + 1) captures")
        app.terminate()
    }
}
#endif
