/// Release gate. The coordinator enables this only after FE-A15 native acceptance.
/// A literal keeps the gate safe on every Apple platform and independent of actor initialization.
public enum WallpaperFeature {
    #if os(iOS) || os(tvOS)
    public static let available = true
    #else
    public static let available = false // Mac and Watch remain unavailable.
    #endif

    /// Preserve saved preferences while showing the previous style until wallpaper is admitted.
    public static func ambientMode(_ stored: String) -> String {
        if stored == "wallpaper" && !available { return "still" }
        return stored == "live" ? "stream" : stored
    }

    public static func usesWallpaper(mode: String, demo: Bool = false) -> Bool {
        available && ["wallpaper", "stream", "live"].contains(mode)
    }
}
