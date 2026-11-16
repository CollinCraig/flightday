#if os(iOS) || os(tvOS)
import XCTest
import CoreGraphics

extension CaptureTests {
    @MainActor func captureWallpaperClockMatrix(app: XCUIApplication, directory: URL) throws {
        let platform = ProcessInfo.processInfo.environment["OW_A15_PLATFORM"] ?? "tv"
        let output = directory.appendingPathComponent("a15-" + platform).appendingPathComponent("clock")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        #if os(iOS)
        XCUIDevice.shared.orientation = platform == "ipad" ? .landscapeLeft : .portrait
        #endif
        let samples = [("0600", "2026-11-17T06:00:00-05:00"), ("1200", "2026-11-17T12:00:00-05:00"),
                       ("1800", "2026-11-17T18:00:00-05:00"), ("Tminus30", "2026-11-18T02:44:00Z")]
        var baseline: CGRect?, records: [[String: Any]] = [], assertions = 0
        func check(_ value: Bool, _ message: String) { assertions += 1; XCTAssertTrue(value, message) }
        for mode in ["still", "animated", "wallpaper", "stream"] {
            for (sample, now) in samples {
                app.terminate()
                app.launchArguments = ["-FDDemo", "YES", "-FDScenario", "clear", "-FDNow", now, "-FDSpace", "snapshot"]
                app.launchEnvironment = ["OW_OPEN": "omarchywall://ambient", "OW_AMBIENT": mode,
                    "OW_TRACK": "76617033-4dc0-4448-b50c-e5b0d5a18539", "OMARCHY_CAPTURE_READ_ONLY": "1", "OW_REDUCE_MOTION": "0"]
                app.launch()
                let clock = app.descendants(matching: .any)["ambient-clock"].firstMatch
                check(clock.waitForExistence(timeout: 20), "Missing clock: \(mode)/\(sample)")
                Thread.sleep(forTimeInterval: 2)
                let frame = clock.frame, shot = XCUIScreen.main.screenshot()
                let scale = Double(max(shot.image.cgImage?.width ?? 1, shot.image.cgImage?.height ?? 1))/max(app.frame.width, app.frame.height)
                if let first = baseline {
                    check(abs(frame.width-first.width)<0.01 && abs(frame.height-first.height)<0.01, "Clock resized: \(mode)/\(sample), \(first) -> \(frame)")
                    check(hypot(frame.minX-first.minX, frame.minY-first.minY)*scale <= 3.01, "Clock drift: \(mode)/\(sample)")
                } else { baseline = frame }
                if platform == "ipad" { check(abs(frame.width-900)<0.1 && abs(frame.height-157)<0.6, "iPad clock must remain 900 x 157") }
                check(app.buttons["Open Flight Director"].firstMatch.exists == (sample == "Tminus30"), "Countdown changed: \(mode)/\(sample)")
                check(!app.buttons["Close"].exists, "Flight Director opened without a tap")
                try shot.pngRepresentation.write(to: output.appendingPathComponent(mode + "-" + sample + ".png"))
                records.append(["mode": mode, "sample": sample, "frame": ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height, "scale": scale]])
                try JSONSerialization.data(withJSONObject: ["assertions": assertions, "records": records], options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("receipt.json"))
            }
        }
        print("A15 CLOCK PASS: \(platform), \(assertions) assertions, \(records.count) captures")
        app.terminate()
    }

    @MainActor func captureWallpaperAcceptance(app: XCUIApplication, directory: URL) throws {
        let platform = ProcessInfo.processInfo.environment["OW_A15_PLATFORM"] ?? "tv"
        let output = directory.appendingPathComponent("a15-" + platform)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var records: [[String: Any]] = []
        var assertions = 0
        func save() throws {
            try JSONSerialization.data(withJSONObject: ["platform": platform, "assertions": assertions, "records": records], options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("runtime.json"))
        }
        func check(_ value: Bool, _ message: String) { assertions += 1; XCTAssertTrue(value, message) }
        #if os(iOS)
        XCUIDevice.shared.orientation = platform == "ipad" ? .landscapeLeft : .portrait
        #endif
        func dismissPrompt() {
            #if os(iOS)
            let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
            if alert.waitForExistence(timeout: 2) {
                let decline = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Don")).firstMatch
                if decline.exists { decline.tap() }
                else if alert.buttons["Not Now"].exists { alert.buttons["Not Now"].tap() }
            }
            #endif
        }
        app.terminate()
        app.launchArguments = ["-FDDemo", "YES", "-FDScenario", "rain-soon", "-FDSpace", "snapshot"]
        app.launchEnvironment = ["OW_OPEN": "omarchywall://home", "OMARCHY_CAPTURE_READ_ONLY": "1", "OW_REDUCE_MOTION": "0"]
        app.launch()
        _ = app.buttons["demo-house-chip"].firstMatch.waitForExistence(timeout: 20)
        dismissPrompt()
        app.terminate()
        app.launchEnvironment["OW_OPEN"] = "omarchywall://ambient"
        app.launchEnvironment["OW_AMBIENT"] = "wallpaper"
        app.launchEnvironment["FD_A15_CAPTURE"] = "1"
        app.launch()
        dismissPrompt()
        let status = app.descendants(matching: .any)["a15-runtime"].firstMatch
        check(status.waitForExistence(timeout: 20), "Missing wallpaper runtime hook")
        func fields() -> [String: String] {
            let text = status.label
            return Dictionary(text.split(separator: ";").compactMap { part in
                let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
                return pair.count == 2 ? (pair[0], pair[1]) : nil
            }, uniquingKeysWith: { _, new in new })
        }
        func waitFor(_ key: String, _ value: String, timeout: TimeInterval = 2) -> Bool {
            let end = Date().addingTimeInterval(timeout)
            repeat {
                if fields()[key] == value { return true }
                Thread.sleep(forTimeInterval: 0.1)
            } while Date() < end
            return false
        }
        func sample(_ name: String) throws -> [String: Double] {
            let shot = XCUIScreen.main.screenshot()
            try shot.pngRepresentation.write(to: output.appendingPathComponent(name + ".png"))
            guard let image = shot.image.cgImage else { return [:] }
            let w = image.width, h = image.height
            var bytes = [UInt8](repeating: 0, count: w*h*4)
            return bytes.withUnsafeMutableBytes { raw in
                guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return [:] }
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                let data = raw.bindMemory(to: UInt8.self)
                var total = 0.0, peak: UInt8 = 0, count = 0
                for y in Int(Double(h)*0.22)..<Int(Double(h)*0.40) {
                    for x in Int(Double(w)*0.45)..<Int(Double(w)*0.95) {
                        let i = (y*w+x)*4
                        total += 0.2126*Double(data[i])+0.7152*Double(data[i+1])+0.0722*Double(data[i+2])
                        peak = max(peak, data[i], data[i+1], data[i+2]); count += 1
                    }
                }
                var bedroomPeak: UInt8 = 0
                for y in Int(Double(h)*0.20)..<Int(Double(h)*0.98) {
                    for x in Int(Double(w)*0.08)..<Int(Double(w)*0.92) {
                        let i = (y*w+x)*4
                        bedroomPeak = max(bedroomPeak, data[i], data[i+1], data[i+2])
                    }
                }
                return ["mean": total/Double(max(1,count)), "peak": Double(peak), "bedroom_peak": Double(bedroomPeak)]
            }
        }
        var baseline: CGRect?
        var transitionMeans: [Double] = []
        var resumeMeans: [Double] = []
        var endpoints: [Double] = []
        let paused: Set<Int> = [5,6,7,9,10,11,13,14,16,17,20,21,24]
        for step in 0...26 {
            let started = Date()
            if step > 0 {
                #if os(tvOS)
                XCUIRemote.shared.press(.select)
                #else
                app.buttons["a15-next"].firstMatch.tap()
                #endif
            }
            check(waitFor("step", String(step), timeout: 3), "Capture step did not advance: \(step)")
            let expected = paused.contains(step) ? 0 : step == 23 ? 10 : (platform == "ios" && [4,12,19].contains(step) ? 15 : 30)
            let capReady = waitFor("cap", String(expected), timeout: step == 0 ? 5 : 2)
            if !capReady {
                records.append(["step": step, "failure_state": fields()]); try save()
                try XCUIScreen.main.screenshot().pngRepresentation.write(to: output.appendingPathComponent("failure-\(step).png"))
            }
            check(capReady, "Expected cap \(expected) at step \(step): \(fields())")
            let triggerSeconds = Date().timeIntervalSince(started)
            if step == 5 || step == 8 {
                for index in 0..<7 {
                    let pixels = try sample("\(step == 5 ? "handoff" : "resume")-\(index)")
                    if let mean = pixels["mean"] {
                        if step == 5 { transitionMeans.append(mean) } else { resumeMeans.append(mean) }
                    }
                    Thread.sleep(forTimeInterval: 0.12)
                }
            }
            Thread.sleep(forTimeInterval: [0,1,2,3,4,23,24].contains(step) ? 4 : 2.2)
            let state = fields()
            var record: [String: Any] = ["step": step, "state": state, "trigger_seconds": triggerSeconds]
            if [0,1,2,3,4,5,8,9,12,13,15,16,18,20,22,23,24,26].contains(step) {
                let pixels = try sample("step-\(step)")
                record["background_roi"] = pixels
                if step == 4 || step == 5, let mean = pixels["mean"] { endpoints.append(mean) }
                if step == 24 { check((pixels["peak"] ?? 255) <= 1, "Bedroom wallpaper is not black") }
                if step == 24 { check((pixels["bedroom_peak"] ?? 255) <= 1, "Bedroom clock or scene remains visible") }
                if step == 23 { check((pixels["peak"] ?? 255) <= 38, "Night wallpaper exceeds 15% peak") }
            }
            if step == 1 {
                let credit = app.descendants(matching: .any)["ambient-wallpaper-credit"].firstMatch
                check(credit.label.contains("Tonight's sky, HYG star data"), "HYG scene credit did not reach Ambient: \(credit.label), state: \(state)")
            }
            if step != 24 {
                let clock = app.descendants(matching: .any)["ambient-clock"].firstMatch
                check(clock.exists, "Clock disappeared at step \(step)")
                let frame = clock.frame
                record["clock"] = ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height]
                if let original = baseline {
                    check(abs(frame.width-original.width)<0.1 && abs(frame.height-original.height)<0.1, "Clock resized")
                    check(hypot(frame.minX-original.minX,frame.minY-original.minY)<=1.5, "Clock drift exceeds 3 physical px")
                } else {
                    baseline = frame
                    if platform == "ipad" { check(abs(frame.width-900)<0.1 && abs(frame.height-157)<0.6, "Unexpected iPad clock size") }
                }
            }
            if paused.contains(step) { check(state["window"] == "0", "Wallpaper callbacks continue while paused at step \(step)") }
            if step == 24 {
                let before = state["frames"]
                Thread.sleep(forTimeInterval: 2)
                check(fields()["frames"] == before, "Bedroom rendered wallpaper frames")
            }
            records.append(record); try save()
        }
        let floor = max(0, (endpoints.min() ?? 0)*0.85-1)
        check(transitionMeans.count == 7 && transitionMeans.allSatisfy { $0 >= floor }, "Dark dip entering poster")
        check(resumeMeans.count == 7 && resumeMeans.allSatisfy { $0 >= floor }, "Dark dip entering scene")
        try JSONSerialization.data(withJSONObject: ["means": transitionMeans, "resume_means": resumeMeans, "floor": floor], options: [.prettyPrinted]).write(to: output.appendingPathComponent("handoff.json"))
        try save()
        print("A15 RUNTIME PASS: \(platform), \(assertions) assertions, \(records.count) steps")
        app.terminate()
    }
}
#endif
