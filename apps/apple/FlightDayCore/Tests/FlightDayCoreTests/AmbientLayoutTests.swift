import Foundation
import CoreGraphics
import Testing
@testable import FlightDayCore

@Suite struct AmbientLayoutTests {
    @Test func requiredTimesAndBackgroundModes() {
        let layout = AmbientLayout(width: 1194, height: 834)
        let times = [6.0, 12.0, 18.0, 20.0] // Last sample: launch at 20:30, T−30.
        let origin = layout.clockFrame(screenHeight: 834, at: Date(timeIntervalSince1970: 0), calm: false)
        for _ in ["still", "animated", "wallpaper", "stream"] {
            for hour in times {
                let frame = layout.clockFrame(screenHeight: 834, at: Date(timeIntervalSince1970: hour * 3600), calm: false)
                #expect(abs(frame.minX - origin.minX) <= 3)
                #expect(abs(frame.minY - origin.minY) <= 3)
                #expect(frame.size == origin.size)
            }
        }
    }
    @Test func physicalPixelDriftRate() {
        let layout = AmbientLayout(width: 390, height: 844)
        for scale in [1.0, 2.0, 3.0] {
            var previous = CGSize.zero
            for minute in stride(from: 0, through: 1440, by: 15) {
                let offset = layout.drift(at: Date(timeIntervalSince1970: Double(minute * 60)), calm: false, displayScale: scale)
                #expect(hypot(offset.width, offset.height) * scale <= 3)
                #expect(hypot(offset.width - previous.width, offset.height - previous.height) * scale <= 1.001)
                previous = offset
            }
        }
    }
    @Test func countdownWindowReservesSameFrame() {
        let net = Date(timeIntervalSince1970: 1_800_000_000)
        let launch = Launch(id: "layout", name: "Falcon 9 | Layout", rocket: "Falcon 9", mission: "Layout", provider: "Fixture", net: net)
        let layout = AmbientLayout(width: 1194, height: 834)
        for (seconds, visible) in [(-3601.0, false), (-3600, true), (-1800, true), (0, true), (1200, true), (1201, false)] {
            let now = net.addingTimeInterval(seconds)
            #expect(ParityRules.flightDirector(launch, now: now) == visible)
            #expect(layout.height == layout.clockHeight + layout.rowHeight * 10)
        }
    }
    @Test func fixedAcrossDayAndContent() {
        for screen in [CGSize(width: 390, height: 844), CGSize(width: 1194, height: 834), CGSize(width: 1440, height: 900), CGSize(width: 1920, height: 1080), CGSize(width: 844, height: 390)] {
            let layout = AmbientLayout(width: screen.width, height: screen.height)
            let origin = layout.clockFrame(screenHeight: screen.height, at: Date(timeIntervalSince1970: 0), calm: false)
            // Content is deliberately absent from the layout input: empty/long rows,
            // 9:59/10:00, LookUp and pre/post-launch all use this same frame.
            for minute in 0..<1440 {
                let date = Date(timeIntervalSince1970: Double(minute * 60))
                let frame = layout.clockFrame(screenHeight: screen.height, at: date, calm: false)
                #expect(abs(frame.minX - origin.minX) <= 3)
                #expect(abs(frame.minY - origin.minY) <= 3)
                #expect(frame.size == origin.size)
                #expect(layout.drift(at: date, calm: true) == .zero)
            }
            #expect(origin.minY >= 0)
            #expect(origin.maxX <= screen.width)
        }
    }
}
