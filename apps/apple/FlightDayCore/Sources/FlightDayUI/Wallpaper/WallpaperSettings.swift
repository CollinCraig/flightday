import SwiftUI
import FlightDayCore

struct WallpaperSettings: View {
    let prefs: ScreenPrefs
    let change: (@escaping (inout ScreenPrefs) -> Void) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Background", selection: Binding(get: { WallpaperFeature.ambientMode(prefs.ambient) }, set: { value in change { $0.ambient = value } })) {
                Text("Still").tag("still"); Text("Animated").tag("animated")
                if WallpaperFeature.available { Text("Live wallpaper").tag("wallpaper") }
                Text("Live stream").tag("stream")
            }.accessibilityIdentifier("wallpaper-mode")
            if WallpaperFeature.available && ["wallpaper", "stream"].contains(prefs.ambient) {
                Picker("Source", selection: Binding(get: { prefs.wallpaper.source }, set: { value in change { $0.wallpaper.source = value } })) {
                    Text("Automatic").tag("auto"); Text("Scenes").tag("scenes")
                    Text("Video loops").tag("video")
                }
                Picker("Scene", selection: Binding(get: { prefs.wallpaper.scene }, set: { value in change { $0.wallpaper.scene = value } })) {
                    Text("Automatic").tag("auto"); Text("Sky now").tag("sky"); Text("Starfield").tag("stars")
                    Text("Earth now").tag("earth"); Text("Weather now").tag("weather")
                }.accessibilityIdentifier("wallpaper-scene")
                #if os(iOS) || os(macOS)
                Toggle("Pause on battery", isOn: Binding(get: { prefs.pauseOnBattery }, set: { value in change { $0.pauseOnBattery = value } }))
                    .accessibilityHint("Show a still picture after 30 minutes while this device isn't charging")
                #endif
            }
        }
    }
}
