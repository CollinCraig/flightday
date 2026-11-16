import SwiftUI
import FlightDayCore

/// No network, timers or house actions in a scene. Paused scenes use this same deterministic drawing at a frozen time.
struct WallpaperCanvas: View {
    let scene: String
    let now: Date
    let home: GeoPoint?
    let weather: Weather?
    let fresh: Bool
    let night: Bool
    var cloudCover: Double? = nil
    var wetNow = false
    var telemetry: WallpaperFrameTelemetry? = nil
    var body: some View {
        Canvas { context, size in
            let started = ProcessInfo.processInfo.systemUptime
            defer { telemetry?.record(duration: ProcessInfo.processInfo.systemUptime - started) }
            guard size.width > 0, size.height > 0 else { return }
            let bounds = CGRect(origin: .zero, size: size)
            let sun = home.map { WallpaperAstronomy.sun(now, home: $0) }
            let day = max(0, min(1, ((sun?.elevation ?? -18) + 18) / 50))
            let top = night ? Color.black : Color(red: 0.015 + day*0.035, green: 0.02 + day*0.08, blue: 0.045 + day*0.17)
            let bottom = night ? Color.black : Color(red: 0.035 + day*0.16, green: 0.025 + day*0.08, blue: 0.07 + day*0.12)
            context.fill(Path(bounds), with: .linearGradient(Gradient(colors: [top, bottom]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            let seconds = now.timeIntervalSince1970
            if scene == "stars", let home {
                // Faint galactic equator, projected from the J2000 north galactic pole.
                for index in 0..<120 {
                    let ra = Double(index)*3
                    let dec = atan(-cos((ra-192.85948)*Double.pi/180)/tan(27.12825*Double.pi/180))*180/Double.pi
                    let h = WallpaperAstronomy.horizontal(ra: ra, dec: dec, at: now, home: home)
                    if h.elevation > 0 {
                        let p = point(h, size)
                        context.fill(Path(ellipseIn: CGRect(x: p.x-16, y: p.y-10, width: 32, height: 20)), with: .color((night ? Color.red : Color.blue).opacity(night ? 0.008 : 0.012)))
                    }
                }
                for star in WallpaperStarCatalogue.bundled.stars {
                    let h = WallpaperAstronomy.horizontal(ra: star.ra, dec: star.dec, at: now, home: home)
                    guard h.elevation > 0 else { continue }
                    let p = point(h, size), radius = max(0.45, (5.5-star.mag)*0.33)
                    let ci = max(-0.4, min(2, star.ci ?? 0.5))
                    let color = night ? Color(red: 0.14, green: 0.055, blue: 0.008) : Color(red: 0.55 + ci*0.07, green: 0.60, blue: 0.69-ci*0.10)
                    context.fill(Path(ellipseIn: CGRect(x: p.x, y: p.y, width: radius*2, height: radius*2)), with: .color(color))
                }
                let moon = WallpaperAstronomy.moon(now)
                let h = WallpaperAstronomy.horizontal(ra: moon.ra, dec: moon.dec, at: now, home: home)
                if h.elevation > 0 {
                    let p = point(h, size), r = 9.0
                    let color = night ? Color(red: 0.13, green: 0.06, blue: 0.01) : Color(white: 0.42)
                    for row in -18...18 {
                        let y = Double(row)/2, edge = sqrt(max(0, r*r-y*y))
                        let terminator = edge*cos(moon.phase*2*Double.pi)
                        let left = moon.phase <= 0.5 ? terminator : -edge
                        let right = moon.phase <= 0.5 ? edge : -terminator
                        context.fill(Path(CGRect(x: p.x+left, y: p.y+y, width: max(0, right-left), height: 0.5)), with: .color(color))
                    }
                }
            } else if scene == "sky", let sun, sun.elevation > -18 {
                let p = point(sun, size)
                context.fill(Path(ellipseIn: CGRect(x: p.x-18, y: p.y-18, width: 36, height: 36)), with: .color(Color(red: 0.48, green: 0.27, blue: 0.10)))
            }
            if scene == "stars" && (!WallpaperStarCatalogue.bundled.verified || home == nil) {
                for index in 0..<360 {
                    let x = (Double(index)*137.508 + seconds*0.13).truncatingRemainder(dividingBy: size.width)
                    let y = (Double(index)*83.117 + sin(seconds/600 + Double(index))*2).truncatingRemainder(dividingBy: size.height)
                    let color = night ? Color(red: 0.14, green: 0.055, blue: 0.008) : Color(red: 0.55, green: 0.60, blue: 0.69)
                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: index%9 == 0 ? 2 : 1, height: index%9 == 0 ? 2 : 1)), with: .color(color))
                }
            }
            if !night && (scene == "sky" || scene == "weather") {
                let wet = scene == "weather" && ((fresh && weather?.isWet == true) || wetNow)
                let cloudy = scene == "weather" && ((fresh && (weather?.condition.lowercased().contains("cloud") == true || (cloudCover ?? 0) >= 50)) || wet)
                let count = scene == "weather" && !fresh && !wetNow ? 0 : cloudy ? max(4, Int((cloudCover ?? 90)/7)) : 4
                for i in 0..<count {
                    let x = (Double(i)*173 + seconds*1.5).truncatingRemainder(dividingBy: size.width+300)-150
                    let y = size.height*(0.1+Double(i%5)*0.13)
                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 310, height: cloudy ? 80 : 18)), with: .color(.gray.opacity(cloudy ? 0.075 : 0.035)))
                }
                if wet {
                    let snow = fresh && weather?.condition.lowercased().contains("snow") == true
                    for i in 0..<100 {
                        let x = (Double(i)*137.7+seconds*(snow ? 8 : 30)).truncatingRemainder(dividingBy: size.width)
                        let y = (Double(i)*93.3+seconds*(snow ? 25 : 160)).truncatingRemainder(dividingBy: size.height)
                        let rect = CGRect(x: x, y: y, width: snow ? 2 : 1, height: snow ? 2 : 10)
                        context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.14)))
                    }
                }
            }
        }.accessibilityHidden(true)
    }
    private func point(_ h: (elevation: Double, azimuth: Double), _ size: CGSize) -> CGPoint {
        CGPoint(x: h.azimuth/360*size.width, y: (1-h.elevation/90)*size.height)
    }
}
