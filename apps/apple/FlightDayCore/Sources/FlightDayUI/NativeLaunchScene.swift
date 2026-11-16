import SwiftUI

struct NativeLaunchScene: View {
    let seconds: Double
    enum Layer { case all, sky, illustration }
    var layer: Layer = .all
    @Environment(\.theme) private var theme
    @Environment(\.calm) private var calm
    var body: some View {
        Canvas { graphics, size in
            let unit = min(size.width, size.height) / 420
            let lift = max(0, seconds)
            let climb = calm ? min(lift, 1) : lift * lift * 0.9
            let sky = min(1, climb / 14)
            graphics.opacity = min(1, max(0, (seconds + 600) / 180))
            if layer != .illustration {
                graphics.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(Gradient(colors: [Color(hex: "05060d"), Color(hex: "101a3a").opacity(1 - sky * 0.9), Color(hex: "3b2a4a").opacity(1 - sky)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                for index in 0..<110 {
                    let horizontal = noise(index, 1) * size.width
                    let vertical = (noise(index, 2) * size.height + climb * 24 * unit).truncatingRemainder(dividingBy: size.height)
                    let length = max(1.2, min(46, lift * lift * 2.2 * (0.4 + noise(index, 4)))) * unit
                    var star = Path()
                    star.move(to: CGPoint(x: horizontal, y: vertical))
                    star.addLine(to: CGPoint(x: horizontal, y: vertical - length))
                    graphics.stroke(star, with: .color(.white.opacity(0.25 + noise(index, 5) * 0.75)), lineWidth: unit)
                }
            }
            if layer != .sky {
                graphics.opacity *= min(1, max(0, (seconds + 420) / 240))
                let ground = size.height * 0.84 + climb * 90 * unit
                if ground < size.height + 40 {
                    graphics.fill(Path(CGRect(x: 0, y: ground, width: size.width, height: max(0, size.height - ground + 60))), with: .color(Color(hex: "0b0d16")))
                    graphics.fill(Path(CGRect(x: size.width / 2 - 58 * unit, y: ground - 150 * unit, width: 7 * unit, height: 150 * unit)), with: .color(Color(hex: "23283b")))
                    for arm in 0..<6 { graphics.fill(Path(CGRect(x: size.width / 2 - 58 * unit, y: ground - CGFloat(arm + 1) * 24 * unit, width: 22 * unit, height: 2 * unit)), with: .color(Color(hex: "23283b"))) }
                }
                let center = size.width / 2
                let base = size.height * 0.84 - 5 * unit - min(climb * 34, 70) * unit
                let width = 30 * unit, height = 128 * unit
                if seconds > -3 {
                    let flameLength = (60 + 150 * min(1, (seconds + 3) / 1.2) + min(lift, 4) * 30) * unit
                    var flame = Path()
                    flame.move(to: CGPoint(x: center - width * 0.42, y: base))
                    flame.addQuadCurve(to: CGPoint(x: center, y: base + flameLength), control: CGPoint(x: center - width, y: base + flameLength * 0.5))
                    flame.addQuadCurve(to: CGPoint(x: center + width * 0.42, y: base), control: CGPoint(x: center + width, y: base + flameLength * 0.5))
                    graphics.fill(flame, with: .linearGradient(Gradient(colors: [.white, Color(hex: "ffe3a8"), Color(hex: "ff6a3d")]), startPoint: CGPoint(x: center, y: base), endPoint: CGPoint(x: center, y: base + flameLength)))
                }
                for side: CGFloat in [-1, 1] {
                    var fin = Path()
                    fin.move(to: CGPoint(x: center + side * width / 2, y: base - 34 * unit))
                    fin.addLine(to: CGPoint(x: center + side * (width / 2 + 17 * unit), y: base + 2 * unit))
                    fin.addLine(to: CGPoint(x: center + side * width / 2, y: base - 4 * unit))
                    fin.closeSubpath()
                    graphics.fill(fin, with: .color(theme.acc))
                }
                var rocket = Path()
                rocket.move(to: CGPoint(x: center - width / 2, y: base))
                rocket.addLine(to: CGPoint(x: center - width / 2, y: base - height * 0.72))
                rocket.addQuadCurve(to: CGPoint(x: center, y: base - height), control: CGPoint(x: center - width / 2, y: base - height * 0.93))
                rocket.addQuadCurve(to: CGPoint(x: center + width / 2, y: base - height * 0.72), control: CGPoint(x: center + width / 2, y: base - height * 0.93))
                rocket.addLine(to: CGPoint(x: center + width / 2, y: base)); rocket.closeSubpath()
                graphics.fill(rocket, with: .linearGradient(Gradient(colors: [Color(hex: "aab3d6"), Color(hex: "f4f6ff"), Color(hex: "8f97bd")]), startPoint: CGPoint(x: center - width / 2, y: 0), endPoint: CGPoint(x: center + width / 2, y: 0)))
                graphics.fill(Path(CGRect(x: center - width / 2, y: base - height * 0.42, width: width, height: 3.5 * unit)), with: .color(Color(hex: "1a1b26")))
                let radius = 6.5 * unit
                graphics.fill(Path(ellipseIn: CGRect(x: center - radius, y: base - height * 0.66 - radius, width: radius * 2, height: radius * 2)), with: .color(theme.cyn))
            }
        }
        #if DEBUG && (os(iOS) || os(tvOS))
        .overlay {
            if ProcessInfo.processInfo.environment["FD_CAPTURE_ALARM_LAYOUT"] == "1" {
                GeometryReader { geometry in
                    if layer == .sky {
                        // Actual Canvas layout bounds, including its ignored safe-area insets.
                        AlarmLayoutProbe(id: "launch-scene-background-frame", label: "Launch sky background frame")
                            .frame(width: geometry.size.width, height: geometry.size.height)
                    } else {
                        let rect = illustrationBounds(in: geometry.size)
                        AlarmLayoutProbe(id: "launch-rocket-pad-frame", label: "Launch illustration frame")
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                    }

                }
            }
        }
        #endif
    }
    #if DEBUG && (os(iOS) || os(tvOS))
    /// Conservative union of the rendered pad and rocket/fins, clipped to the scene viewport.
    private func illustrationBounds(in size: CGSize) -> CGRect {
        let unit = min(size.width, size.height) / 420
        let lift = max(0, seconds)
        let climb = calm ? min(lift, 1) : lift * lift * 0.9
        let ground = size.height * 0.84 + climb * 90 * unit
        let base = size.height * 0.84 - 5 * unit - min(climb * 34, 70) * unit
        let pad = CGRect(x: size.width / 2 - 58 * unit, y: ground - 150 * unit, width: 22 * unit, height: 150 * unit)
        let rocket = CGRect(x: size.width / 2 - 32 * unit, y: base - 128 * unit, width: 64 * unit, height: 130 * unit)
        return pad.union(rocket).intersection(CGRect(origin: .zero, size: size))
    }
    #endif
    private func noise(_ index: Int, _ salt: Double) -> Double {
        let value = sin(Double(index) * 12.9898 + salt * 78.233) * 43758.5453
        return value - floor(value)
    }
}
