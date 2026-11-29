import SwiftUI
import CoreText
import FlightDayCore

public extension Color {
    init(hex: String, opacity: Double = 1) {
        var v: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&v)
        self.init(.sRGB, red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255, opacity: opacity)
    }
}

/// Palette + type + surface treatment. Same four looks as the wall panel (`web/css/app.css`).
public struct Theme: Identifiable, Hashable, Sendable {
    public enum Surface: Sendable { case frosted, glass, console }

    public let id: String
    public let name: String
    public let bg: Color, bg2: Color, bg3: Color, bg4: Color, sel: Color
    public let line: Color, dim: Color, mut: Color, fg: Color, fg2: Color
    public var sub: Color { id == "tokyo-night" ? Color(hex: "7d88b0") : mut }
    public let acc: Color, red: Color, yel: Color, org: Color, grn: Color, cyn: Color, mag: Color
    public var lit: Color { Color(hex: id == "starship" ? "ffd8a8" : id == "liquid-glass" ? "ffcc80" : id == "console" ? "f0f7d4" : "ffcf8a") }
    public var onLit: Color { Color(hex: id == "console" ? "0a0700" : "1d1405") }
    public let onAcc: Color
    public let surface: Surface
    public let mono: Bool
    public let radius: CGFloat
    public let backdropID: String

    /// "Tokyo Night Ops" (approved direction, design/CRITIQUE-hydrogen.md): near-black canvas, 90% neutral, colour only as signal.
    public static let tokyoNight = Theme(
        id: "tokyo-night", name: "Tokyo Night",
        bg: Color(hex: "121520"), bg2: Color(hex: "1c2030"), bg3: Color(hex: "0b0d14"), bg4: Color(hex: "0b0d14"), sel: Color(hex: "262b40"),
        line: Color.white.opacity(0.07), dim: Color(hex: "5c668a"), mut: Color(hex: "7d88b0"), fg: Color(hex: "9aa5ce"), fg2: Color(hex: "e6ecff"),
        acc: Color(hex: "7aa2f7"), red: Color(hex: "f7768e"), yel: Color(hex: "ff9e64"), org: Color(hex: "ff9e64"), grn: Color(hex: "9ece6a"),
        cyn: Color(hex: "7aa2f7"), mag: Color(hex: "7aa2f7"), onAcc: Color(hex: "0b0d14"),
        surface: .frosted, mono: false, radius: 10, backdropID: Backdrop.themeColour.id)

    public static let starship = Theme(
        // Display name is brand-neutral (no real vehicle names); the id stays "starship" so saved settings keep working.
        id: "starship", name: "Ember",
        bg: Color(hex: "1c1c1e"), bg2: Color(hex: "2c2c2e"), bg3: Color(hex: "161618"), bg4: Color(hex: "0e0e10"), sel: Color(hex: "3a3a3c"),
        line: Color(hex: "48484a"), dim: Color(hex: "6e6e73"), mut: Color(hex: "98989d"), fg: Color(hex: "e5e5ea"), fg2: Color(hex: "f5f5f7"),
        acc: Color(hex: "ff9f0a"), red: Color(hex: "ff5f4a"), yel: Color(hex: "ffc27a"), org: Color(hex: "ff6a3d"), grn: Color(hex: "9ad27a"),
        cyn: Color(hex: "a6dcef"), mag: Color(hex: "ff8fa3"), onAcc: Color(hex: "161618"),
        surface: .frosted, mono: false, radius: 10, backdropID: Backdrop.dawn.id)

    public static let liquidGlass = Theme(
        id: "liquid-glass", name: "Liquid Glass",
        bg: Color(hex: "1c1e2c"), bg2: Color.white.opacity(0.14), bg3: Color(hex: "121420"), bg4: Color(hex: "080910"), sel: Color.white.opacity(0.2),
        line: Color.white.opacity(0.22), dim: Color(hex: "ebf0ff", opacity: 0.45), mut: Color(hex: "ebf0ff", opacity: 0.68), fg: Color(hex: "f4f6ff", opacity: 0.92), fg2: .white,
        acc: Color(hex: "5ac8fa"), red: Color(hex: "ff6b6b"), yel: Color(hex: "ffd60a"), org: Color(hex: "ff9f0a"), grn: Color(hex: "32d74b"),
        cyn: Color(hex: "64d2ff"), mag: Color(hex: "bf5af2"), onAcc: Color(hex: "06121c"),
        surface: .glass, mono: false, radius: 22, backdropID: Backdrop.themeColour.id)

    public static let console = Theme(
        id: "console", name: "Console",
        bg: Color(hex: "080a08"), bg2: Color(hex: "121610"), bg3: Color(hex: "050605"), bg4: Color(hex: "020302"), sel: Color(hex: "2c3424"),
        line: Color(hex: "3c4a2c"), dim: Color(hex: "5c6b45"), mut: Color(hex: "8a9a68"), fg: Color(hex: "c9d6a3"), fg2: Color(hex: "f0f7d4"),
        acc: Color(hex: "ffb000"), red: Color(hex: "ff5f3d"), yel: Color(hex: "ffd75e"), org: Color(hex: "ffb000"), grn: Color(hex: "7ee04b"),
        cyn: Color(hex: "5fd7c9"), mag: Color(hex: "e0a8ff"), onAcc: Color(hex: "0a0700"),
        surface: .console, mono: true, radius: 4, backdropID: Backdrop.dawn.id)

    public static let houseQuiet = Theme(
        id: "house-quiet", name: "Quiet", bg: .black, bg2: .black, bg3: .black, bg4: .black, sel: .black,
        line: Color(hex: "3a1811"), dim: Color(hex: "9a4428"), mut: Color(hex: "e06a3c"), fg: Color(hex: "e06a3c"), fg2: Color(hex: "e06a3c"),
        acc: Color(hex: "e06a3c"), red: Color(hex: "e06a3c"), yel: Color(hex: "e06a3c"), org: Color(hex: "e06a3c"), grn: Color(hex: "e06a3c"), cyn: Color(hex: "e06a3c"), mag: Color(hex: "e06a3c"), onAcc: .black,
        surface: .console, mono: false, radius: 10, backdropID: Backdrop.themeColour.id)

    public static let all: [Theme] = [.tokyoNight, .starship, .liquidGlass, .console]
    public static func named(_ id: String) -> Theme { all.first { $0.id == id } ?? .tokyoNight }
    public var next: Theme { Theme.all[((Theme.all.firstIndex(of: self) ?? 0) + 1) % Theme.all.count] }

    /// Opacity of a tile's own fill over the photo.
    public var tileAlpha: Double { surface == .console ? 0.9 : 0.84 }

    /// Type roles: SF Pro for prose, labels and buttons; JetBrains Mono (tabular) only for telemetry — clocks, T-/MET,
    /// coordinates, token and cost numbers. The console theme is the one deliberate all-mono look.
    public func font(_ size: CGFloat, _ weight: Font.Weight = .regular, mono forceMono: Bool = false) -> Font {
        #if os(tvOS)
        let size = max(16, size)
        #endif
        guard mono || forceMono else { return .system(size: size, weight: weight) }
        FlightDayFonts.register()
        let name: String = switch weight {
        case .medium: "JetBrainsMono-Medium"
        case .semibold: "JetBrainsMono-SemiBold"
        case .bold: "JetBrainsMono-Bold"
        case .heavy, .black: "JetBrainsMono-ExtraBold"
        default: "JetBrainsMono-Regular"
        }
        return .custom(name, fixedSize: size).monospacedDigit()
    }

    /// Semantic colour for a countdown: amber inside 24 h, otherwise neutral.
    public func countdownColor(_ target: Date, now: Date = .now) -> Color {
        let dt = target.timeIntervalSince(now)
        return dt < 24 * 3600 && dt > -6 * 3600 ? org : fg2
    }

    public func statusColor(_ l: Launch) -> Color {
        if l.isInFlight { return red }
        if l.isGo || l.status == "Success" { return grn }
        if l.isHold || l.status == "Failure" { return red }
        return fg
    }
}

public enum FlightDayFonts {
    private static let once: Void = {
        for url in Bundle.module.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [] {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }()
    public static func register() { _ = once }
}

// MARK: - Environment

private struct ThemeKey: EnvironmentKey { static let defaultValue = Theme.tokyoNight }
private struct UIScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
private struct CalmKey: EnvironmentKey { static let defaultValue = false }

public extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
    /// Multiplier for every font size and spacing — one knob for phone / iPad wall / 10-foot TV / watch and Dynamic Type.
    var uiScale: CGFloat {
        get { self[UIScaleKey.self] }
        set { self[UIScaleKey.self] = newValue }
    }
    /// Reduce Motion is on: no globe flights, cascades, pulses or sliding — things change in place or cross-fade.
    /// Follows the system setting; `OW_REDUCE_MOTION=1` forces it for captures.
    var calm: Bool {
        get { self[CalmKey.self] }
        set { self[CalmKey.self] = newValue }
    }
}

/// Theme, scale and the motion preference for everything inside.
struct FlightDayEnvironment: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let theme: Theme
    let scale: CGFloat
    static let forcedCalm = ProcessInfo.processInfo.environment["OW_REDUCE_MOTION"] == "1"
    func body(content: Content) -> some View {
        content.environment(\.theme, theme).environment(\.uiScale, scale).environment(\.calm, reduceMotion || Self.forcedCalm)
            .preferredColorScheme(.dark).tint(theme.acc)
    }
}

struct OFont: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.uiScale) private var u
    let size: CGFloat
    let weight: Font.Weight
    let mono: Bool
    func body(content: Content) -> some View { content.font(theme.font(size * u, weight, mono: mono)) }
}

public extension View {
    /// Theme font at `size` points (scaled by `uiScale`). `mono: true` forces JetBrains Mono even in the glass theme (countdowns).
    func ofont(_ size: CGFloat, _ weight: Font.Weight = .regular, mono: Bool = false) -> some View {
        modifier(OFont(size: size, weight: weight, mono: mono))
    }

    func flightDayTypography(_ theme: Theme, scale: CGFloat = 1) -> some View {
        modifier(FlightDayEnvironment(theme: theme, scale: scale))
    }
}

public extension DynamicTypeSize {
    /// Folded into `uiScale` so custom-font layouts still honour the user's text size.
    var displayScaleFactor: CGFloat {
        switch self {
        case .xSmall: 0.86
        case .small: 0.92
        case .medium: 0.96
        case .large: 1.0
        case .xLarge: 1.08
        case .xxLarge: 1.16
        case .xxxLarge: 1.24
        case .accessibility1: 1.34
        case .accessibility2: 1.44
        case .accessibility3: 1.56
        case .accessibility4: 1.7
        default: 1.85
        }
    }
}
