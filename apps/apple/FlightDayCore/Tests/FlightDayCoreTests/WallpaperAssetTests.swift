import Foundation
import Testing
import ImageIO
import CoreGraphics
@testable import FlightDayCore

@Suite struct WallpaperAssetTests {
    @Test func bundledHYGMatchesCanonicalBytes() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let canonical = root.appendingPathComponent("../omarchy-wall/fixtures/wallpaper/stars-hyg-v4-mag5.json").standardizedFileURL
        let resourceLink = root.appendingPathComponent("FlightDayCore/Sources/FlightDayCore/Resources/wallpaper")
        #expect(resourceLink.resolvingSymlinksInPath().standardizedFileURL.path == canonical.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path)
        let expected = try Data(contentsOf: canonical)
        let bundled = try Data(contentsOf: #require(WallpaperAssets.starDataURL()))
        #expect(WallpaperStarCatalogue.sha256(expected) == "7dc7c7985a91d01fb05df189174aef620f0c5f19a045655c6f314da2bfccfa8b")
        #expect(WallpaperStarCatalogue.sha256(expected) == WallpaperStarCatalogue.expectedSHA256)
        #expect(WallpaperStarCatalogue.sha256(bundled) == WallpaperStarCatalogue.sha256(expected))
        #expect(bundled == expected)
        let catalogue = try WallpaperStarCatalogue.decode(bundled)
        #expect(catalogue.verified && catalogue.stars.count == 1637)
        #expect(catalogue.credit == WallpaperAssets.starCredit)
    }
    @Test func changedCatalogueFailsClosed() {
        #expect(throws: WallpaperStarCatalogue.Failure.self) { try WallpaperStarCatalogue.decode(Data("{}".utf8)) }
        #expect(WallpaperAssets.fallbackStarCredit == "Generated · Star field (not the real sky)")
    }
    @Test(arguments: ["sky", "stars", "earth", "weather", "night"])
    func postersAreBundledAndBounded(_ scene: String) throws {
        let url = try #require(WallpaperAssets.posterURL(scene: scene))
        let data = try Data(contentsOf: url)
        #expect(data.count < 180_000)
        #expect(String(decoding: data.prefix(4), as: UTF8.self) == "RIFF")
        #expect(String(decoding: data.dropFirst(8).prefix(4), as: UTF8.self) == "WEBP")
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 1920 && image.height == 1080)
    }
    @Test func nightPosterPeakIsBelowFifteenPercent() throws {
        let url = try #require(WallpaperAssets.posterURL(scene: "night"))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: image.width*image.height*4)
        let peak = try bytes.withUnsafeMutableBytes { raw -> UInt8 in
            let context = try #require(CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width*4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
            let pixels = raw.bindMemory(to: UInt8.self)
            var peak: UInt8 = 0
            for offset in stride(from: 0, to: pixels.count, by: 4) { peak = max(peak, pixels[offset], pixels[offset+1], pixels[offset+2]) }
            return peak
        }
        #expect(Double(peak)/255 <= 0.15)
    }
}

@Suite struct WallpaperFrameGuardTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let slow = WallpaperFrameReport(count: 30, p95: 0.035, elapsed: 1)
    let good = WallpaperFrameReport(count: 15, p95: 0.020, elapsed: 1)
    @Test func continuousSlowWindowsAndRecovery() {
        var guardrail = WallpaperFrameGuard()
        for second in 0..<10 { let changed = guardrail.observe(slow, now: now.addingTimeInterval(Double(second))); #expect(!changed) }
        let slowed = guardrail.observe(slow, now: now.addingTimeInterval(10))
        #expect(slowed)
        #expect(guardrail.level == .scenes15)
        for second in 11..<611 { let changed = guardrail.observe(good, now: now.addingTimeInterval(Double(second))); #expect(!changed) }
        let recovered = guardrail.observe(good, now: now.addingTimeInterval(611))
        #expect(recovered)
        #expect(guardrail.level == .scenes30)
    }
    @Test func intermittentSlowFramesDoNotAccumulate() {
        var g = WallpaperFrameGuard()
        _ = g.observe(slow, now: now)
        _ = g.observe(good, now: now.addingTimeInterval(9))
        let changed = g.observe(slow, now: now.addingTimeInterval(10))
        #expect(!changed)
        #expect(g.level == .scenes30)
    }
    @Test func allFourLevelsAndNoDataRecovery() {
        var g = WallpaperFrameGuard()
        for second in 0...32 { _ = g.observe(slow, now: now.addingTimeInterval(Double(second))) }
        #expect(g.level == .still)
        _ = g.observe(WallpaperFrameReport(count: 0, p95: 0, elapsed: 700), now: now.addingTimeInterval(800))
        #expect(g.level == .still)
    }
    @Test func nightPlanHasNoBedroomFramesAndTenFPSCap() {
        #expect(WallpaperDisplayPlan.resolve(scene: "earth", night: true, bedroom: true, fps: 30, level: .scenes30) == .black)
        #expect(WallpaperDisplayPlan.resolve(scene: "earth", night: true, bedroom: false, fps: 30, level: .scenes30) == .scene(name: "stars", fps: 10))
        #expect(WallpaperDisplayPlan.resolve(scene: "earth", night: true, bedroom: false, fps: 0, level: .scenes30) == .poster(scene: "stars"))
        #expect(WallpaperDisplayPlan.resolve(scene: "earth", night: true, bedroom: false, fps: 30, level: .animated) == .poster(scene: "stars"))
    }
    @Test func telemetryUsesDrawCostAndBoundsStorage() {
        let telemetry = WallpaperFrameTelemetry()
        for index in 0..<1000 { telemetry.record(duration: index < 950 ? 0.020 : 0.100, at: Double(index)/15) }
        let report = telemetry.drain(at: 1000.0/15)
        #expect(report.count == 1000)
        #expect(abs(report.fps - 15) < 0.001)
        #expect(report.p95 == 0.100)
        #expect(telemetry.drain().count == 0)
    }
}
