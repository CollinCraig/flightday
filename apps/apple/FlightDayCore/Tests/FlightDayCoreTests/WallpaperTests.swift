import Foundation
import Testing
@testable import FlightDayCore

@Suite struct WallpaperTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    @Test(arguments: ["still", "animated", "live"])
    func migration(mode: String) throws {
        let p = try JSONDecoder().decode(ScreenPrefs.self, from: Data("{\"ambient\":\"\(mode)\"}".utf8))
        #expect(p.ambient == (mode == "live" ? "stream" : mode))
        let roundtrip = try JSONDecoder().decode(ScreenPrefs.self, from: JSONEncoder().encode(p))
        #expect(roundtrip == p)
        let json = try JSONValue.parse(JSONEncoder().encode(p))
        #expect(json["ambient"]["pause_on_battery"].bool == true)
    }
    @Test func batteryHysteresis() {
        var g = WallpaperGovernor(), p = WallpaperPower()
        p.unplugged = true; p.battery = 0.29
        #expect(g.update(p, now: now, pauseOnBattery: false) == 0)
        p.battery = 0.34
        #expect(g.update(p, now: now.addingTimeInterval(300), pauseOnBattery: false) == 0)
        p.battery = 0.35
        #expect(g.update(p, now: now.addingTimeInterval(301), pauseOnBattery: false) == 0)
        #expect(g.update(p, now: now.addingTimeInterval(420), pauseOnBattery: false) == 0)
        #expect(g.update(p, now: now.addingTimeInterval(421), pauseOnBattery: false) == 30)
    }
    @Test(arguments: [0, 1, 2, 3]) func immediatePause(condition: Int) {
        var g = WallpaperGovernor(), p = WallpaperPower()
        if condition == 0 { p.lowPower = true }
        if condition == 1 { p.thermal = 2 }
        if condition == 2 { p.reduceMotion = true }
        if condition == 3 { p.visible = false }
        #expect(g.update(p, now: now, pauseOnBattery: true) == 0)
        p = WallpaperPower()
        #expect(g.update(p, now: now.addingTimeInterval(1), pauseOnBattery: true) == 0)
        #expect(g.update(p, now: now.addingTimeInterval(121), pauseOnBattery: true) == 30)
    }
    @Test func unpluggedTimeoutAndCaps() {
        var g = WallpaperGovernor(), p = WallpaperPower()
        p.unplugged = true; p.phone = true
        #expect(g.update(p, now: now, pauseOnBattery: true) == 15)
        #expect(g.update(p, now: now.addingTimeInterval(1799), pauseOnBattery: true) == 15)
        #expect(g.update(p, now: now.addingTimeInterval(1800), pauseOnBattery: true) == 0)
    }
    @Test func backgroundEndsContinuousUnpluggedAmbient() {
        var g = WallpaperGovernor(), p = WallpaperPower()
        p.unplugged = true
        _ = g.update(p, now: now, pauseOnBattery: true)
        p.visible = false
        #expect(g.update(p, now: now.addingTimeInterval(1700), pauseOnBattery: true) == 0)
        p.visible = true
        #expect(g.update(p, now: now.addingTimeInterval(1800), pauseOnBattery: true) == 0)
        #expect(g.update(p, now: now.addingTimeInterval(1920), pauseOnBattery: true) == 30)
    }
    @Test func fairThermal() {
        var g = WallpaperGovernor(), p = WallpaperPower(); p.thermal = 1
        #expect(g.update(p, now: now, pauseOnBattery: false) == 15)
    }
    @Test func siderealRate() {
        let a = WallpaperAstronomy.sidereal(now, longitude: 0)
        let b = WallpaperAstronomy.sidereal(now.addingTimeInterval(3600), longitude: 0)
        #expect(abs((b-a+360).truncatingRemainder(dividingBy: 360)-15.04107) < 0.001)
    }
    @Test func nowcastOnlyAnimatesAtItsCurrentWetPoint() throws {
        let date = try #require(ISO8601DateFormatter().date(from: "2026-03-20T12:00:00Z"))
        let home = GeoPoint(latitude: 0, longitude: 0)
        #expect(WallpaperAstronomy.automatic(at: date, home: home, weather: nil, fresh: false, wetNow: false) == "sky")
        #expect(WallpaperAstronomy.automatic(at: date, home: home, weather: nil, fresh: false, wetNow: true) == "weather")
        #expect(WallpaperAstronomy.automatic(at: date.addingTimeInterval(12*3600), home: home, weather: nil, fresh: false, wetNow: true) == "stars")
    }
    @Test func equinoxNoon() throws {
        let date = try #require(ISO8601DateFormatter().date(from: "2026-03-20T12:00:00Z"))
        #expect(WallpaperAstronomy.sun(date, home: GeoPoint(latitude: 0, longitude: 0)).elevation > 87)
        #expect(WallpaperAstronomy.automatic(at: date, home: GeoPoint(latitude: 0, longitude: 0), weather: nil, fresh: false) == "sky")
    }
}
