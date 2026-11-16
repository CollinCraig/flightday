import Foundation

/// A still-only handoff to extensions. It contains no playback URL, catalogue copy or fetch instruction.
public struct WallpaperSnapshot: Codable, Equatable, Sendable {
    public let scene: String
    public let night: Bool
    public let black: Bool
    public let demo: Bool
    public let date: Date
    public init(scene: String, night: Bool, black: Bool, demo: Bool, date: Date) {
        self.scene = scene; self.night = night; self.black = black; self.demo = demo; self.date = date
    }
    public func save() { SharedContainer.save(self, key: "wallpaper.static.v1") }
    public static func load(now: Date = .now, demo: Bool = DemoHouse.enabled) -> Self? {
        guard let value = SharedContainer.load(Self.self, key: "wallpaper.static.v1"), value.demo == demo,
              (-300...3600).contains(now.timeIntervalSince(value.date)) else { return nil }
        return value
    }
}
