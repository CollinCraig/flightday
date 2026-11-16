import SwiftUI
import FlightDayCore
import ImageIO

/// Every call produces a still image. There is deliberately no TimelineView, task or player here.
public struct WallpaperPosterView: View {
    public let scene: String
    public var date: Date?
    public var home: GeoPoint?
    public var night: Bool
    public init(scene: String, date: Date? = nil, home: GeoPoint? = nil, night: Bool = false) {
        self.scene = scene; self.date = date; self.home = home; self.night = night
    }
    public var body: some View {
        Group {
            if night {
                // Neutral, explicitly synthetic night poster, with a hard <=15% RGB peak.
                WallpaperCanvas(scene: "stars", now: Date(timeIntervalSince1970: 0), home: nil, weather: nil, fresh: false, night: true)
            } else if scene == "sky", let date, let home {
                // Widgets supply an hourly timeline entry; this remains a single pre-rendered frame.
                WallpaperCanvas(scene: "sky", now: date, home: home, weather: nil, fresh: false, night: false)
            } else if let image = WallpaperPosterImages.image(scene: scene) {
                GeometryReader { geometry in
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                }
            } else {
                LinearGradient(colors: [Color(red: 0.02, green: 0.03, blue: 0.07), Color(red: 0.09, green: 0.06, blue: 0.10)], startPoint: .top, endPoint: .bottom)
            }
        }.accessibilityHidden(true)
    }
}

/// Immutable CoreGraphics values only; no SwiftUI/MainActor values in static initializers.
private enum WallpaperPosterImages {
    private static let images: [String: CGImage] = {
        var result: [String: CGImage] = [:]
        for scene in ["sky", "stars", "earth", "weather"] {
            if let url = WallpaperAssets.posterURL(scene: scene),
               let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let image = CGImageSourceCreateImageAtIndex(source, 0, nil) { result[scene] = image }
        }
        return result
    }()
    static func image(scene: String) -> CGImage? { images[scene] }
}
