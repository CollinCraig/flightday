import Foundation
import Testing
@testable import FlightDayCore
@testable import FlightDayUI
#if canImport(AppKit)
import AppKit
#endif

/// FD-STORE-7: the public build shows only cleared pictures. NASA's picture of the day and the Black Marble texture are
/// House only, colour themes reset and never take a launch picture, and the hub, ambient stream and video packs cannot
/// bring in anything else.
@Suite struct PublicImageSourcesTests {
    /// A mid-June noon: no holiday, season, weather or calendar rule, so the pool is the time-of-day one.
    private static let june: Date = Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12))!
    private static let apod = SpaceAPI.APOD(title: "Picture", url: URL(string: "https://apod.nasa.gov/apod/image/2611/picture.jpg")!, credit: "APOD · Someone")

    /// FD decision 1: no APOD on the public track (no request, no picture in the rotation or the Briefing, no key field).
    @Test @MainActor func pictureOfTheDayIsHouseOnly() {
        let pool = BackgroundEngine.pool(for: BackdropContext(), now: Self.june, apod: Self.apod)
        #expect(!SpaceAPI.pictureOfTheDay)
        #expect(!pool.items.contains { $0.id.hasPrefix("apod:") } && !pool.items.isEmpty)
        let engine = BackgroundEngine()
        engine.apod = Self.apod
        engine.context = BackdropContext(theme: "tokyo-night")
        for _ in 0..<20 { engine.advance(); #expect(!engine.current.id.hasPrefix("apod:")) }
    }

    /// Switching from one colour theme to another (all share the theme-colour home) opens the new theme on its colour.
    @Test @MainActor func switchingBetweenColourThemesResetsTheBackdrop() {
        let engine = BackgroundEngine()
        engine.context = BackdropContext(themeBackdropID: Backdrop.themeColour.id, theme: "tokyo-night")
        #expect(engine.current == .themeColour)
        engine.advance()
        #expect(engine.current != .themeColour, "the rotation has moved on to a kept picture")
        let shown = engine.current
        engine.context = BackdropContext(themeBackdropID: Backdrop.themeColour.id, theme: "tokyo-night")
        #expect(engine.current == shown, "the same theme does not reset")
        for theme in ["liquid-glass", "house-quiet", "tokyo-night"] {
            engine.advance()
            engine.context = BackdropContext(themeBackdropID: Backdrop.themeColour.id, theme: theme)
            #expect(engine.current == .themeColour, "\(theme)")
        }
    }

    /// Cold start: weather or the agenda sets the first context before the launch feed answers. The launch that arrives
    /// next never takes over a colour theme, on either track.
    @Test @MainActor func aLateLaunchFeedNeverTakesOverAColourTheme() {
        let launch = Launch(id: "l1", name: "Rocket | Mission", rocket: "Rocket", mission: "Mission", provider: "Example", net: .now.addingTimeInterval(600),
                            imageURL: URL(string: "https://example.org/launch.jpg"), credit: "Example Photographer · CC BY 4.0")
        for theme in ["tokyo-night", "liquid-glass", "house-quiet"] {
            let engine = BackgroundEngine()
            engine.context = BackdropContext(themeBackdropID: Backdrop.themeColour.id, theme: theme)
            #expect(engine.current == .themeColour)
            engine.context = BackdropContext(focus: launch, themeBackdropID: Backdrop.themeColour.id, theme: theme)
            #expect(engine.current == .themeColour, "\(theme): focus")
            engine.context = BackdropContext(focus: launch, live: launch, themeBackdropID: Backdrop.themeColour.id, theme: theme)
            #expect(engine.current == .themeColour, "\(theme): live")
            for _ in 0..<10 { engine.advance(); #expect(!engine.current.id.hasPrefix("launch:"), "\(theme)") }
        }
    }

    #if canImport(SceneKit)
    /// FD decision 2: Black Marble is House only. Without it the globe is the theme's colour, also after a theme change.
    @Test @MainActor func globeFallsBackToTheThemeColour() {
        let mark = PlatformColor(red: 1, green: 0.5, blue: 0, alpha: 1)
        let surface = PlatformColor(red: 0.2, green: 0.3, blue: 0.4, alpha: 1)
        let globe = GlobeController()
        globe.apply(GlobeState(), palette: GlobePalette(accent: mark, amber: mark, green: mark, surface: surface), animated: false)
        #expect(!globe.textured)
        #expect((globe.earthSurface as? PlatformColor) === surface)
        let next = PlatformColor(red: 0.9, green: 0.9, blue: 0.95, alpha: 1)
        globe.apply(GlobeState(), palette: GlobePalette(accent: mark, amber: mark, green: mark, surface: next), animated: false)
        #expect((globe.earthSurface as? PlatformColor) === next, "a theme change recolours it with the same state")
    }
    #endif

    @Test func blackMarbleIsBundledOnTheHouseTrackOnly() async {
        #expect(await ImageLoader.shared.bundled("earth-night", maxPixel: 64) == nil, "the Space map shows the theme colour")
    }
}

private func hubStream(_ link: String, live: Bool = true) -> Hub.Stream {
    Hub.Stream(title: "Launch", kind: "launch", url: URL(string: link)!, videoID: nil, isYouTube: false, live: live)
}

/// The Stream/Live background follows the Flight Director webcast policy for the wall hub's stream (ported from SEC-05, f9d2e73).
@Suite struct AmbientStreamPolicyTests {
    @Test(arguments: ["stream", "live"]) func httpsHLSPlaysNatively(_ mode: String) throws {
        let url = try #require(URL(string: "https://example.org/live/stream.m3u8"))
        #expect(Webcast.ambientStream(for: url) == .native(url))
        #expect(WallpaperInput.showsStream(hubStream(url.absoluteString), ambient: mode, night: false, demo: false))
    }

    @Test(arguments: ["https://www.youtube.com/watch?v=dQw4w9WgXcQ", "https://youtu.be/dQw4w9WgXcQ", "https://www.youtube.com/live/dQw4w9WgXcQ"])
    func checkedYouTubeIDPlaysInTheEmbed(_ link: String) throws {
        #expect(Webcast.ambientStream(for: try #require(URL(string: link))) == .youTube(id: "dQw4w9WgXcQ"))
        #expect(WallpaperInput.showsStream(hubStream(link), ambient: "stream", night: false, demo: false))
    }

    /// Provider pages, plain-http streams, spoofed YouTube hosts and malformed ids show nothing; the wallpaper stays.
    @Test(arguments: ["https://www.nasa.gov/live", "https://www.spacex.com/launches/", "http://www.nasa.gov/live", "http://example.org/live/stream.m3u8",
                      "http://www.youtube.com/watch?v=dQw4w9WgXcQ", "https://youtube.com.attacker.example/watch?v=dQw4w9WgXcQ",
                      "https://www.youtube.com/watch?v=dQw4w9WgXcQ%0A", "https://www.youtube.com/watch?v=%22%3E%3Cscript%3E",
                      "javascript:alert(1)", "file:///etc/hosts"])
    func anythingElseShowsNothing(_ link: String) throws {
        let url = try #require(URL(string: link))
        #expect(Webcast.ambientStream(for: url) == nil)
        #expect(!WallpaperInput.showsStream(hubStream(link), ambient: "stream", night: false, demo: false))
        #expect(!WallpaperInput.showsStream(hubStream(link), ambient: "live", night: false, demo: false))
    }

    @Test func streamNeedsStreamModeDaytimeLiveAndNoDemo() {
        let link = "https://example.org/live/stream.m3u8"
        #expect(!WallpaperInput.showsStream(nil, ambient: "stream", night: false, demo: false))
        #expect(!WallpaperInput.showsStream(hubStream(link, live: false), ambient: "stream", night: false, demo: false))
        #expect(!WallpaperInput.showsStream(hubStream(link), ambient: "wallpaper", night: false, demo: false))
        #expect(!WallpaperInput.showsStream(hubStream(link), ambient: "stream", night: true, demo: false))
        #expect(!WallpaperInput.showsStream(hubStream(link), ambient: "stream", night: false, demo: true))
    }
}

/// Public track: an enabled video pack plays its cached clip and poster only while the current index lists it at the cached
/// version. An empty index plays nothing.
@Suite struct VideoPackIndexTests {
    private static func entry(_ pack: String, _ version: String) -> WallpaperVideoIndex.Entry {
        WallpaperVideoIndex.Entry(pack: pack, version: version, manifest: URL(string: "https://media.flightday.app/packs/v1/\(pack)/\(version)/manifest.json")!,
                                  sha256: String(repeating: "a", count: 64))
    }
    private static let enabled: Set<String> = ["earth", "launches"]
    private static let cached = ["earth": "1", "launches": "1"]

    @Test func onlyAPackTheCurrentIndexListsPlays() throws {
        func pick(_ requested: String?, _ listed: [WallpaperVideoIndex.Entry]?, enabled: Set<String> = Self.enabled) -> String? {
            WallpaperVideoPolicy.playablePack(requested: requested, enabled: enabled, cachedVersions: Self.cached, listed: listed)
        }
        let empty = try WallpaperVideoIndex.decode(Data(#"{"schema":1,"packs":[]}"#.utf8), from: WallpaperVideoIndex.url)
        #expect(empty.packs.isEmpty)
        #expect(pick("earth", [], enabled: []) == nil)
        #expect(pick("earth", empty.packs) == nil, "empty index: cached files are ignored")
        #expect(pick(nil, nil) == nil, "no index: nothing plays")
        #expect(pick("launches", [Self.entry("earth", "1")]) == "earth", "a dropped pack never plays")
        #expect(pick("earth", [Self.entry("earth", "2")]) == nil, "an older cached version never plays")
        #expect(pick("earth", [Self.entry("earth", "1"), Self.entry("launches", "1")]) == "earth")
        #expect(pick("unknown", [Self.entry("launches", "1")]) == "launches")
    }
}
