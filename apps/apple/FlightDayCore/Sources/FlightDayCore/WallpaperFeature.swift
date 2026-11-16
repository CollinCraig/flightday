/// Release gate. The coordinator enables this only after FE-A15 native acceptance.
/// A literal keeps the gate safe on every Apple platform and independent of actor initialization.
public enum WallpaperFeature {
    #if os(iOS) || os(tvOS)
    // Admitted 2026-11-15 after the FE-A15 simulator acceptance (build/FE-A15/runtime-retry/receipt.md).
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
