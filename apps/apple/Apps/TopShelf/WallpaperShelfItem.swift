@preconcurrency import TVServices
import FlightDayCore

extension ContentProvider {
    /// Called by the existing dynamic provider; only local poster URLs are offered, never video previews.
    static func wallpaperSection(now: Date = .now) -> TVTopShelfItemCollection<TVTopShelfSectionedItem>? {
        guard WallpaperFeature.available else { return nil }
        let prefs = ScreenPrefs.load()
        guard ["wallpaper", "stream", "live"].contains(prefs.ambient) || DemoHouse.enabled else { return nil }
        let snapshot = WallpaperSnapshot.load(now: now)
        guard snapshot?.black != true else { return nil }
        let home = DemoHouse.enabled ? nil : ConnectionConfig.load().home ?? SharedContainer.load(GeoPoint.self, key: "home.location.ha")
        let scene = snapshot?.scene ?? WallpaperAssets.selectedScene(prefs: prefs, at: now, home: home)
        let image = WallpaperAssets.posterURL(scene: snapshot?.night == true ? "night" : scene)
        guard let image else { return nil }
        let item = TVTopShelfSectionedItem(identifier: "ambient-poster")
        switch scene {
        case "stars": item.title = WallpaperAssets.fallbackStarCredit
        case "earth": item.title = "Generated · Earth now · Still poster"
        case "weather": item.title = "Generated · Weather now · Still poster (not current conditions)"
        default: item.title = "Generated · Sky now · Still poster"
        }
        item.imageShape = .hdtv
        item.setImageURL(image, for: [.screenScale1x, .screenScale2x])
        if let url = URL(string: "omarchywall://ambient") {
            item.displayAction = TVTopShelfAction(url: url)
            item.playAction = TVTopShelfAction(url: url)
        }
        let section = TVTopShelfItemCollection(items: [item])
        section.title = DemoHouse.enabled ? "Demo · Ambient" : "Ambient"
        return section
    }
}
