import Foundation

/// Asset URLs shared by the apps and static extensions. No players, render loops or networking here.
public enum WallpaperAssets {
    public static func posterURL(scene: String) -> URL? {
        let safe = ["sky", "stars", "earth", "weather", "night"].contains(scene) ? scene : "sky"
        return Bundle.module.url(forResource: "wallpaper-\(safe)", withExtension: "webp", subdirectory: "WallpaperPosters")
            ?? Bundle.module.url(forResource: "wallpaper-\(safe)", withExtension: "webp")
    }
    public static func starDataURL() -> URL? {
        // One filename and one canonical generator. Never maintain an Apple-specific catalogue subset.
        let file = "stars-hyg-v4-mag5"
        return Bundle.main.url(forResource: file, withExtension: "json", subdirectory: "wallpaper")
            ?? Bundle.module.url(forResource: file, withExtension: "json", subdirectory: "wallpaper")
    }
    public static func selectedScene(prefs: ScreenPrefs, at date: Date, home: GeoPoint?) -> String {
        let scene = prefs.wallpaper.scene
        return scene == "auto" ? WallpaperAstronomy.automatic(at: date, home: home, weather: nil, fresh: false) : scene
    }
    public static let starAcknowledgement = "Star data: HYG database by David Nash (astronexus), CC BY-SA 4.0, adapted: subset to magnitude 5.0"
    public static let starCredit = "Generated · Tonight's sky, HYG star data (CC BY-SA 4.0)"
    public static let fallbackStarCredit = "Generated · Star field (not the real sky)"
}
