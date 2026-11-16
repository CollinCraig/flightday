import Foundation
import Testing
@testable import FlightDayCore

@Suite struct WallpaperLowPowerDefaultsTests {
    @Test func lowPowerBudgetStopsScenesAndVideo() {
        var governor = WallpaperGovernor()
        var power = WallpaperPower()
        power.lowPower = true
        let budget = governor.update(power, now: Date(timeIntervalSince1970: 1_800_000_000), pauseOnBattery: true)
        #expect(budget == 0)
        #expect(WallpaperDisplayPlan.resolve(scene: "sky", night: false, bedroom: false, fps: budget, level: .scenes30) == .poster(scene: "sky"))
        #expect(WallpaperVideoPolicy.presentation(feature: true, demo: false, verified: true, frameBudget: budget,
            night: false, bedroom: false, foreground: true, reduceMotion: false) == .scenes)
    }
}
