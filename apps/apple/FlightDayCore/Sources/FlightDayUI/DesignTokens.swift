import SwiftUI

public enum OType: String, CaseIterable, Sendable {
    case clockHero, clockAmbient, clockAlarm, count, title, body, secondary, eyebrow, chip, button, bar
    public enum Context: Sendable { case television, handheld, watch }
    public func size(in context: Context) -> CGFloat {
        let sizes: [OType: [CGFloat]] = [
            .clockHero: [88, 64, 40], .clockAmbient: [150, 96, 40], .clockAlarm: [211, 96, 34],
            .count: [56, 34, 24], .title: [28, 20, 16], .body: [22, 15, 15],
            .secondary: [18, 13, 13], .eyebrow: [16, 11, 11], .chip: [16, 12, 11],
            .button: [22, 15, 15], .bar: [21.5, 15, 15]
        ]
        return sizes[self]![context == .television ? 0 : context == .watch ? 2 : 1]
    }
    public var mono: Bool { [.clockHero, .clockAmbient, .clockAlarm, .count].contains(self) }
    public var weight: Font.Weight { mono ? .bold : [.title, .eyebrow, .chip, .button].contains(self) ? .semibold : .medium }
}

public enum OSpace {
    public static let gap: CGFloat = 12
    public static let televisionGap: CGFloat = 17
    public static let tile: CGFloat = 16
    public static let televisionTile = CGSize(width: 27, height: 19)
    public static let row: CGFloat = 10
    public static let controlRadius: CGFloat = 10
    public static let chipRadius: CGFloat = 5
}

public enum OMotion {
    public static let press = 0.14
    public static let base = 0.22
    public static let state = 0.6
    public static let background = 1.2
    public static let burnInStep: TimeInterval = 900
    public static func standard(_ duration: Double = base) -> Animation { .timingCurve(0.2, 0.8, 0.2, 1, duration: duration) }
}

public enum ONight {
    public static let background = Color.black
    public static func clock(_ contrast: Bool) -> Color { Color(hex: contrast ? "9a4428" : "6b2d1e") }
    public static func label(_ contrast: Bool) -> Color { Color(hex: contrast ? "c2502e" : "9a4428") }
    public static func value(_ contrast: Bool) -> Color { Color(hex: contrast ? "e06a3c" : "c4512f") }
    public static func line(_ contrast: Bool) -> Color { Color(hex: contrast ? "5a2619" : "3a1811") }
    public static func focus(_ contrast: Bool) -> Color { Color(hex: contrast ? "9a4428" : "7d3522") }
}

private struct RoleFont: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.uiScale) private var scale
    let role: OType
    let weight: Font.Weight?
    let mono: Bool
    func body(content: Content) -> some View {
        #if os(tvOS)
        let size = max(16, role.size(in: .handheld) * scale)
        #elseif os(watchOS)
        let size = role.size(in: .watch) * max(1, scale)
        #else
        let size = role.size(in: .handheld) * scale
        #endif
        content.font(theme.font(size, weight ?? role.weight, mono: mono || role.mono))
    }
}

public extension View {
    func ofont(_ role: OType, _ weight: Font.Weight? = nil, mono: Bool = false) -> some View {
        modifier(RoleFont(role: role, weight: weight, mono: mono))
    }
}
