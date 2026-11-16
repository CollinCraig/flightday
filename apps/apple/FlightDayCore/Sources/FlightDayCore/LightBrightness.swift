/// A light level has a sun icon and an explicit spoken unit, never a battery-style bare percentage.
public struct LightBrightness: Equatable, Sendable {
    public static let symbol = "sun.max"
    public let percent: Int
    public var text: String { "\(percent)%" }
    public var accessibilityLabel: String { "Brightness \(percent) percent" }

    public init?(_ entity: HAEntity) {
        guard entity.domain == "light", entity.isOn,
              let raw = entity["brightness"].double, raw.isFinite else { return nil }
        percent = Int(min(255, max(0, raw)) / 255 * 100)
    }
}
