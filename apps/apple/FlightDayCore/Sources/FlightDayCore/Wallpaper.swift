import Foundation

public struct WallpaperPreferences: Codable, Sendable, Equatable {
    public var source = "auto"
    public var scene = "auto"
    public var pack: String?
    public init() {}
    private enum CodingKeys: String, CodingKey { case source, scene, pack }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "auto"
        scene = try c.decodeIfPresent(String.self, forKey: .scene) ?? "auto"
        pack = try c.decodeIfPresent(String.self, forKey: .pack)
    }
}

/// Pure policy; wall clock is injected so captures and power hooks are reproducible.
public struct WallpaperPower: Sendable {
    public var lowPower = false
    public var battery: Double? = nil
    public var unplugged = false
    public var thermal = 0 // ProcessInfo.ThermalState.rawValue
    public var reduceMotion = false
    public var visible = true
    public var phone = false
    public init() {}
}
public struct WallpaperGovernor: Sendable {
    public private(set) var paused = false
    private var clearSince: Date?
    private var unpluggedSince: Date?
    private var lowBattery = false
    public init() {}
    public mutating func update(_ p: WallpaperPower, now: Date, pauseOnBattery: Bool) -> Int {
        if p.unplugged && p.visible { if unpluggedSince == nil { unpluggedSince = now } } else { unpluggedSince = nil }
        if !p.unplugged { lowBattery = false }
        if let battery = p.battery {
            if p.unplugged && battery < 0.30 { lowBattery = true }
            if !p.unplugged || battery >= 0.35 { lowBattery = false }
        }
        let timeout = pauseOnBattery && unpluggedSince.map { now.timeIntervalSince($0) >= 1800 } == true
        let blocked = p.lowPower || lowBattery || timeout || p.thermal >= 2 || p.reduceMotion || !p.visible
        if blocked { paused = true; clearSince = nil }
        else if paused {
            if clearSince == nil { clearSince = now }
            if now.timeIntervalSince(clearSince!) >= 120 { paused = false; clearSince = nil }
        }
        return paused ? 0 : (p.thermal == 1 || (p.phone && p.unplugged) ? 15 : 30)
    }
}

public enum WallpaperAstronomy {
    static func rad(_ d: Double) -> Double { d * .pi / 180 }
    static func deg(_ r: Double) -> Double { r * 180 / .pi }
    static func wrap(_ d: Double) -> Double { (d.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }
    public static func sidereal(_ date: Date, longitude: Double) -> Double {
        let d = date.timeIntervalSince1970 / 86400 + 2440587.5 - 2451545
        return wrap(280.46061837 + 360.98564736629 * d + longitude)
    }
    public static func horizontal(ra: Double, dec: Double, at date: Date, home: GeoPoint) -> (elevation: Double, azimuth: Double) {
        let h = rad(sidereal(date, longitude: home.longitude) - ra), d = rad(dec), l = rad(home.latitude)
        let elevation = asin(max(-1, min(1, sin(l) * sin(d) + cos(l) * cos(d) * cos(h))))
        return (deg(elevation), wrap(deg(atan2(sin(h), cos(h) * sin(l) - tan(d) * cos(l))) + 180))
    }
    /// NOAA solar equations, geometric elevation (no local atmospheric refraction).
    public static func sun(_ date: Date, home: GeoPoint) -> (elevation: Double, azimuth: Double) {
        let t = (date.timeIntervalSince1970 / 86400 + 2440587.5 - 2451545) / 36525
        let l = wrap(280.46646 + t * (36000.76983 + t * 0.0003032))
        let m = rad(357.52911 + t * (35999.05029 - 0.0001537 * t))
        let c = sin(m) * (1.914602 - t * (0.004817 + 0.000014 * t)) + sin(2*m) * (0.019993 - 0.000101*t) + sin(3*m) * 0.000289
        let omega = rad(125.04 - 1934.136*t)
        let lambda = rad(l + c - 0.00569 - 0.00478*sin(omega))
        let e = rad(23 + (26 + (21.448 - t*(46.815 + t*(0.00059 - t*0.001813)))/60)/60 + 0.00256*cos(omega))
        return horizontal(ra: wrap(deg(atan2(cos(e)*sin(lambda), cos(lambda)))), dec: deg(asin(sin(e)*sin(lambda))), at: date, home: home)
    }
    /// Low precision geocentric lunar orbit, sufficient for the decorative Moon; not navigation.
    public static func moon(_ date: Date) -> (ra: Double, dec: Double, phase: Double) {
        let d = date.timeIntervalSince1970 / 86400 + 2440587.5 - 2451543.5
        let n = rad(wrap(125.1228 - 0.0529538083*d)), i = rad(5.1454), w = rad(wrap(318.0634 + 0.1643573223*d))
        let m = rad(wrap(115.3654 + 13.0649929509*d)), eccentricity = 0.0549
        var e = m
        for _ in 0..<6 { e -= (e - eccentricity*sin(e) - m)/(1 - eccentricity*cos(e)) }
        let v = atan2(sqrt(1-eccentricity*eccentricity)*sin(e), cos(e)-eccentricity)
        let x = cos(n)*cos(v+w)-sin(n)*sin(v+w)*cos(i)
        let y = sin(n)*cos(v+w)+cos(n)*sin(v+w)*cos(i), z = sin(v+w)*sin(i)
        let ob = rad(23.4393 - 0.0000003563*d)
        return (wrap(deg(atan2(y*cos(ob)-z*sin(ob), x))), deg(atan2(y*sin(ob)+z*cos(ob), hypot(x, y*cos(ob)-z*sin(ob)))), wrap((d - 6.76) / 29.530588853 * 360) / 360)
    }
    public static func automatic(at now: Date, home: GeoPoint?, weather: Weather?, fresh: Bool, wetNow: Bool = false, cloudCover: Double? = nil) -> String {
        if let home {
            let e = sun(now, home: home).elevation
            let before = sun(now.addingTimeInterval(-3600), home: home).elevation
            let after = sun(now.addingTimeInterval(3600), home: home).elevation
            if (before + 0.833) * (after + 0.833) <= 0 { return "sky" }
            if e < -6 { return "stars" }
        }
        if wetNow || (fresh && (cloudCover ?? 0) >= 80) { return "weather" }
        if fresh, let weather, weather.isWet || weather.condition.lowercased().contains("overcast") || weather.condition.lowercased() == "cloudy" { return "weather" }
        return "sky"
    }
}
