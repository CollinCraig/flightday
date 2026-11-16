#if os(iOS) || os(macOS)
import SwiftUI
import WidgetKit
import FlightDayCore
import FlightDayUI

/// Hourly static posters only; this extension never instantiates WallpaperBackground or a media player.
struct WallpaperEntry: TimelineEntry {
    let date: Date
    let scene: String
    let home: GeoPoint?
    let night: Bool
    let black: Bool
    let credit: String
    let demo: Bool
}

struct WallpaperProvider: TimelineProvider {
    func placeholder(in context: Context) -> WallpaperEntry { Self.entry(at: .now) }
    func getSnapshot(in context: Context, completion: @escaping @Sendable (WallpaperEntry) -> Void) { completion(Self.entry(at: .now)) }
    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<WallpaperEntry>) -> Void) {
        let now = Date.now
        // The sky poster is computed once for this entry, never more often than hourly.
        completion(Timeline(entries: [Self.entry(at: now)], policy: .after(now.addingTimeInterval(3600))))
    }
    static func entry(at now: Date) -> WallpaperEntry {
        let demo = DemoHouse.enabled
        let snapshot = WallpaperSnapshot.load(now: now, demo: demo)
        let home = demo ? nil : ConnectionConfig.load().home ?? SharedContainer.load(GeoPoint.self, key: "home.location.ha")
        let scene = snapshot?.scene ?? WallpaperAssets.selectedScene(prefs: ScreenPrefs.load(), at: now, home: home)
        let credit = scene == "sky" && home != nil ? "Generated · Sky now, sun from your location" : WallpaperPosterCredit.text(scene: scene)
        return WallpaperEntry(date: now, scene: scene, home: home, night: snapshot?.night ?? false,
            black: snapshot?.black ?? false, credit: credit, demo: demo)
    }
}

struct WallpaperWidgetView: View {
    let entry: WallpaperEntry
    var body: some View {
        VStack(alignment: .leading) {
            if !entry.black {
                if entry.demo { Text("Demo").font(.caption2) }
                Spacer()
                Text(entry.credit).font(.caption2).lineLimit(3)
                    .foregroundStyle(entry.night ? Color(red: 0.14, green: 0.06, blue: 0.01) : .white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .containerBackground(for: .widget) {
            if entry.black { Color.black }
            else { WallpaperPosterView(scene: entry.scene, date: entry.date, home: entry.home, night: entry.night) }
        }
        .widgetURL(URL(string: "omarchywall://ambient"))
        .accessibilityLabel(entry.black ? "Background off at night" : entry.credit)
    }
}

struct WallpaperWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WallpaperPoster", provider: WallpaperProvider()) { WallpaperWidgetView(entry: $0) }
            .configurationDisplayName("Ambient poster")
            .description("A still picture from your chosen Ambient scene.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
#endif

#if os(iOS) || os(macOS)
/// Used by the existing Briefing widget; the gallery does not gain an unaccepted widget kind.
struct WallpaperWidgetBackground: View {
    let date: Date
    var body: some View {
        if WallpaperFeature.available {
            let entry = WallpaperProvider.entry(at: date)
            if entry.black { Color.black }
            else { WallpaperPosterView(scene: entry.scene, date: Date(timeIntervalSince1970: floor(date.timeIntervalSince1970/3600)*3600), home: entry.home, night: entry.night).overlay(Color.black.opacity(0.45)) }
        } else { Color(hex: "0b0d14") }
    }
}
struct WallpaperWidgetCaption: View {
    let date: Date
    var body: some View {
        if WallpaperFeature.available {
            let entry = WallpaperProvider.entry(at: date)
            if !entry.black {
                Text(entry.credit).font(.system(size: 8)).lineLimit(1)
                    .foregroundStyle(entry.night ? Color(red: 0.13, green: 0.055, blue: 0.01) : Color.white.opacity(0.7))
            }
        }
    }
}
#endif
