import Foundation
import Testing
@testable import FlightDayCore
import FlightDayUI

/// The app ships no third-party wallpaper: theme pictures come from the curated NASA set.
@Suite struct BackdropProvenanceTests {
    /// Artemis I Rollout is cleared in PROVENANCE.md. Artemis II launch could not be confirmed as NASA public-domain
    /// use, so its themes open on their own colour: no picture, no credit.
    @Test @MainActor func themePicturesAreClearedNASAPicturesOrTheThemeColour() {
        #expect(Backdrop.curated.contains(.dawn))
        #expect(Backdrop.dawn.id == "nasa:NHQ202208170016")
        if case .remote(let url) = Backdrop.dawn.source { #expect(url.host == "images-assets.nasa.gov") } else { Issue.record("dawn is not a NASA picture") }
        for theme in [Theme.starship, .console] { #expect(theme.backdropID == Backdrop.dawn.id, "\(theme.id)") }
        for theme in [Theme.tokyoNight, .liquidGlass, .houseQuiet] { #expect(theme.backdropID == Backdrop.themeColour.id, "\(theme.id)") }
        if case .themeColour = Backdrop.themeColour.source {} else { Issue.record("themeColour has a picture") }
        #expect(Backdrop.themeColour.credit.isEmpty)
        let homes = (Theme.all + [.houseQuiet]).map(\.backdropID)
        #expect(!homes.contains("nasa:SLS_MAF_20260401_ArtemisIILaunch_05"))
    }

    @Test @MainActor func themeColourThemesOpenOnTheirColour() {
        let engine = BackgroundEngine()
        engine.context = BackdropContext(themeBackdropID: Backdrop.dawn.id)
        #expect(engine.current == .dawn)
        engine.context = BackdropContext(themeBackdropID: Backdrop.themeColour.id)
        #expect(engine.current == .themeColour)
    }

    @Test @MainActor func noBundledOrOmarchyBackdrops() {
        let pools = [BackdropContext(), BackdropContext(themeBackdropID: Backdrop.dawn.id)].map { BackgroundEngine.pool(for: $0).items }
        for b in Backdrop.curated + [Backdrop.themeColour, .dawn] + pools.flatMap({ $0 }) {
            if case .bundled(let name) = b.source { Issue.record("bundled backdrop \(name)") }
            #expect(!b.credit.localizedCaseInsensitiveContains("omarchy") && !b.id.hasPrefix("omarchy:"), "\(b.id)")
        }
        #expect(pools.allSatisfy { !$0.isEmpty })
    }

    /// FD rule (FD-STORE-6): the curated set is exactly the 7 pictures whose own NASA record states release and points to
    /// the NASA media guidelines, credited to NASA alone, with the credit the record gives (PROVENANCE.md).
    @Test func curatedSetIsExactlyTheSevenClearedNASAPictures() {
        let kept: [String: String] = [
            "KSC-20211110-PH-KLS03_0034": "NASA/Kim Shiflett",
            "KSC-20190302-PH_AWG05_0009": "NASA/Tony Gray",
            "KSC-20221005-PH-KNO07_0039": "NASA/Kevin O'Connell & Chris Coleman",
            "NHQ202208310004": "NASA/Bill Ingalls",
            "NHQ202208170016": "NASA/Joel Kowsky",
            "NHQ202209010003": "NASA/Joel Kowsky",
            "NHQ202208290006": "NASA/Joel Kowsky",
        ]
        #expect(Backdrop.curated.count == kept.count)
        #expect(Set(Backdrop.curated.map(\.id)) == Set(kept.keys.map { "nasa:\($0)" }))
        for b in Backdrop.curated {
            let id = String(b.id.dropFirst("nasa:".count))
            #expect(b.credit == kept[id], "\(b.id)")
            guard case .remote(let url) = b.source else { Issue.record("\(b.id) is not remote"); continue }
            #expect(url.absoluteString == "https://images-assets.nasa.gov/image/\(id)/\(id)~large.jpg")
        }
    }

    /// A hub pick is shown only when it is one of the kept pictures, with the app's own title and credit; any other pick
    /// (a dropped NASA picture, a launch photo, APOD, house art) is ignored and the device keeps its own rotation.
    @Test func hubScenesAreLimitedToKeptPictures() throws {
        for id in ["nasa:carina_nebula", "nasa:SLS_MAF_20260401_ArtemisIILaunch_05", "launch:abc", "apod:2026-11-27", "omarchy:dawn"] {
            let j = try JSONValue.parse(Data(#"{"item":{"id":"\#(id)","src":"https://example.org/x.jpg","title":"T","credit":"Someone"},"reason":"night"}"#.utf8))
            #expect(Hub.scene(from: j) == nil, "\(id)")
        }
        let j = try JSONValue.parse(Data(#"{"item":{"id":"nasa:NHQ202208310004","src":"https://example.org/x.jpg","title":"Wrong","credit":"Someone"},"reason":"dawn"}"#.utf8))
        let scene = try #require(Hub.scene(from: j))
        #expect(scene.backdrop.title == "Artemis I Prelaunch" && scene.backdrop.credit == "NASA/Bill Ingalls" && scene.reason == "dawn")
        guard case .remote(let url) = scene.backdrop.source else { Issue.record("no picture"); return }
        #expect(url.host == "images-assets.nasa.gov")
    }

    /// FD-STORE-7: a kept hub pick loads only the NASA address from the app's own list; the hub's cached copy is ignored.
    @Test func hubScenesIgnoreTheHubsCachedCopy() throws {
        for cached in ["/v1/background/cache/NHQ202208310004.jpg", "/../../etc/x.jpg", "https://elsewhere.example/x.jpg"] {
            let j = try JSONValue.parse(Data(#"{"item":{"id":"nasa:NHQ202208310004","src":"https://example.org/x.jpg","cached_src":"\#(cached)"},"reason":"dawn"}"#.utf8))
            let scene = try #require(Hub.scene(from: j))
            #expect(scene.backdrop.source == .remote(URL(string: "https://images-assets.nasa.gov/image/NHQ202208310004/NHQ202208310004~large.jpg")!), "\(cached)")
        }
    }

    /// R1 Major b: every theme opens on its own home at startup, even when the first context sync carries a launch.
    /// House track: a later launch takes over a picture theme only, with its credit; never a colour theme (FD-STORE-7).
    /// Public track: launches are text only, so nothing takes over (LaunchTextOnlyTests).
    @Test @MainActor func themesOpenOnTheirHomeEvenOnLaunchDay() {
        let launch = Launch(id: "l1", name: "Rocket | Mission", rocket: "Rocket", mission: "Mission", provider: "Example", net: .now.addingTimeInterval(600),
                            imageURL: URL(string: "https://example.org/launch.jpg"), credit: "Example Photographer · CC BY 4.0")
        #expect(!BackgroundEngine.pool(for: BackdropContext(focus: launch)).items.contains { $0.id.hasPrefix("launch:") })
        for home in [Backdrop.themeColour, .dawn] {
            let engine = BackgroundEngine()
            engine.context = BackdropContext(focus: launch, themeBackdropID: home.id)
            #expect(engine.current == home, "\(home.id)")
            let other = home == .dawn ? Backdrop.themeColour : .dawn
            engine.context = BackdropContext(focus: launch, themeBackdropID: other.id)
            #expect(engine.current == other, "theme change")
            let later = Launch(id: "l2", name: "Rocket | Next", rocket: "Rocket", mission: "Next", provider: "Example", net: .now.addingTimeInterval(900),
                               imageURL: URL(string: "https://example.org/next.jpg"), credit: "Example Photographer · CC BY 4.0")
            engine.context = BackdropContext(focus: later, themeBackdropID: engine.context.themeBackdropID)
            #expect(engine.current == other, "public: launches are text only")
        }
    }

    @Test func removedWallpapersAreNotInTheUIBundle() async {
        for name in ["dawn", "dawn-small", "liftoff", "liftoff-small"] {
            #expect(await ImageLoader.shared.bundled(name, maxPixel: 64) == nil, "\(name).jpg still bundled")
        }
        // NASA Black Marble ships on the House track only (FD-STORE-7, PROVENANCE.md).
        #expect(await ImageLoader.shared.bundled("earth-night", maxPixel: 64) == nil)
    }
}
