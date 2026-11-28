import SwiftUI
import FlightDayCore

struct WallpaperCreditPreference: PreferenceKey {
    static let defaultValue = ""
    static func reduce(value: inout String, nextValue: () -> String) { value = nextValue() }
}

struct WallpaperBackground: View {
    /// The credit for what is on screen; nil before the wallpaper has shown anything.
    @Binding var ambientCredit: String?
    @Binding var ambientBlack: Bool
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.calm) private var calm
    @State private var runtime = WallpaperRuntime()
    @State private var occluded = false
    /// Credit for the photo actually on screen in the photo plans; empty while the theme colour shows.
    @State private var photoCredit = ""
    #if os(iOS) || os(macOS) || os(tvOS)
    @StateObject private var video = WallpaperVideoLibrary()
    #endif
    var body: some View {
        #if os(watchOS)
        Color.black
        #else
        let input = WallpaperInput(model: model, router: router, sceneOverride: runtime.sceneOverride, nightOverride: runtime.nightOverride, bedroomOverride: runtime.bedroomOverride)
        let motionOff = reduceMotion || calm || runtime.motionOverride
        let foreground = phase == .active && !occluded
        let visible = foreground && !input.black
        let plan = WallpaperDisplayPlan.resolve(scene: input.scene, night: input.night, bedroom: input.bedroom,
            fps: visible && !motionOff ? runtime.fps : 0, level: runtime.level)
        Group {
            if input.black {
                // No transition retains an outgoing animated branch on bedroom night entry.
                Color.black
            } else if !input.streamAvailable && ["video", "auto"].contains(model.screen.wallpaper.source),
                      let asset = video.asset {
                WallpaperVideoBackground(asset: asset, poster: video.poster,
                    budget: motionOff || runtime.level.rawValue >= WallpaperFrameGuard.Level.animated.rawValue ? 0 : runtime.fps,
                    night: input.night, foreground: foreground, motion: motionOff, onFailure: { video.reject(asset.file.sha256) })
            } else {
                WallpaperSurfaceHandoff(plan: plan, instant: !visible || motionOff || input.night) { value in
                    surface(value, input: input)
                }
            }
        }
        .transaction { transaction in
            if input.black || !visible || motionOff { transaction.disablesAnimations = true }
        }
        .overlay { Color.black.opacity(input.night ? 0 : 0.25).allowsHitTesting(false) }
        .overlay(alignment: .topLeading) {
            #if !os(watchOS)
            if visible && !motionOff && !input.night && runtime.fps > 0 && runtime.level.rawValue >= WallpaperFrameGuard.Level.animated.rawValue {
                WallpaperFrameProbe(telemetry: runtime.telemetry)
            }
            #endif
        }
        .task(id: displayedCredit(plan, input: input)) { ambientCredit = displayedCredit(plan, input: input) }
        .task(id: "video-\(model.screen.wallpaper.source)-\(model.screen.wallpaper.pack ?? "")") {
            guard !DemoHouse.enabled, ["auto", "video"].contains(model.screen.wallpaper.source) else { return }
            while !Task.isCancelled { await video.refresh(pack: model.screen.wallpaper.pack, assets: true); try? await Task.sleep(for: .seconds(3)) }
        }
        .task(id: input.black) { ambientBlack = input.black }
        .onDisappear { ambientBlack = false; ambientCredit = nil }
        .ignoresSafeArea().allowsHitTesting(false)
        .overlay(alignment: .topTrailing) {
            #if DEBUG && (os(iOS) || os(tvOS))
            if runtime.acceptanceEnabled { WallpaperAcceptanceOverlay(runtime: runtime, plan: plan, input: input) }
            #endif
        }
        .task(id: "snapshot-\(input.scene)-\(input.night)-\(input.black)") {
            if !runtime.acceptanceEnabled { WallpaperSnapshot(scene: input.scene, night: input.night, black: input.black, demo: DemoHouse.enabled, date: .now).save() }
        }
        .task(id: "\(foreground)-\(motionOff)-\(model.screen.pauseOnBattery)") {
            var lastPosterUpdate = Date.distantPast
            while !Task.isCancelled {
                runtime.sample(visible: foreground, reduceMotion: motionOff, pauseOnBattery: model.screen.pauseOnBattery)
                if !runtime.acceptanceEnabled && phase == .active && Date.now.timeIntervalSince(lastPosterUpdate) >= 60 {
                    let current = WallpaperInput(model: model, router: router)
                    WallpaperSnapshot(scene: current.scene, night: current.night, black: current.black, demo: DemoHouse.enabled, date: .now).save()
                    lastPosterUpdate = .now
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        #if os(macOS)
        .background(WallpaperOcclusion(occluded: $occluded))
        #endif
        #endif
    }
    @ViewBuilder private func surface(_ plan: WallpaperDisplayPlan, input: WallpaperInput) -> some View {
        switch plan {
        case .black: Color.black
        case .poster(let scene): WallpaperPosterView(scene: scene, night: input.night)
        case .scene(let name, let fps):
            if name == "earth" {
                // SceneKit owns the frame cadence. Updating its inputs at the same
                // cadence also requested extra on-demand renders on Simulator.
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    let now = DemoHouse.enabled ? DisplayClock.now : tick.date
                    liveScene(name: name, input: input, now: now, fps: fps)
                }
            } else {
                TimelineView(.animation(minimumInterval: 1/Double(fps))) { tick in
                    let now = DemoHouse.enabled ? DisplayClock.now : tick.date
                    liveScene(name: name, input: input, now: now, fps: fps)
                }
            }
        case .animatedPhoto:
            BackdropView(model.backgrounds.current, fullBleed: true, drift: !reduceMotion, credit: $photoCredit)
        case .stillPhoto:
            BackdropView(model.backgrounds.current, fullBleed: true, drift: false, credit: $photoCredit)
        }
    }
    @ViewBuilder private func liveScene(name: String, input: WallpaperInput, now: Date, fps: Int) -> some View {
        #if !os(watchOS)
        if input.streamAvailable, let stream = model.backgrounds.stream {
            WallpaperStreamPlayer(url: stream.url)
        } else if name == "earth" {
            #if canImport(SceneKit)
            WallpaperGlobe(now: now, fps: fps, telemetry: runtime.telemetry)
            #else
            WallpaperPosterView(scene: "earth")
            #endif
        } else {
            WallpaperCanvas(scene: name, now: now, home: model.homeLocation, weather: model.weather,
                fresh: input.fresh, night: input.night, cloudCover: input.cloudCover, wetNow: input.wetNow, telemetry: runtime.telemetry)
        }
        #else
        Color.black
        #endif
    }
    private func displayedCredit(_ plan: WallpaperDisplayPlan, input: WallpaperInput) -> String {
        #if os(iOS) || os(macOS) || os(tvOS)
        if !input.black, !input.streamAvailable, ["auto", "video"].contains(model.screen.wallpaper.source), let asset = video.asset { return asset.credit }
        #endif
        return credit(plan, input: input)
    }
    private func credit(_ plan: WallpaperDisplayPlan, input: WallpaperInput) -> String {
        switch plan {
        case .black: return ""
        case .poster(let scene): return WallpaperPosterCredit.text(scene: scene)
        case .scene: return input.credit
        case .animatedPhoto, .stillPhoto: return photoCredit
        }
    }
}

public enum WallpaperPosterCredit {
    public static func text(scene: String) -> String {
        switch scene {
        case "stars": return WallpaperAssets.fallbackStarCredit
        case "earth": return "Generated · Earth now · Still poster"
        case "weather": return "Generated · Weather now · Still poster (not current conditions)"
        default: return "Generated · Sky now · Still poster"
        }
    }
}

struct WallpaperInput {
    let scene: String, credit: String
    let night: Bool, black: Bool, fresh: Bool, bedroom: Bool, streamAvailable: Bool
    let cloudCover: Double?
    let wetNow: Bool
    @MainActor init(model: AppModel, router: Router, sceneOverride: String? = nil, nightOverride: Bool? = nil, bedroomOverride: Bool? = nil) {
        let now = DisplayClock.now
        let isBedroom = bedroomOverride ?? RolesStore.current.isBedroomScreen(model.screen.wakeScreenID)
        bedroom = isBedroom
        night = nightOverride ?? (model.home.sleepMode || model.comfortScreenNight || router.workspace == .night || router.previewNight || (!isBedroom && wallpaperScheduleNight(model: model, now: now)))
        black = night && isBedroom
        let weather = WallpaperWeatherInput(model: model, now: now)
        fresh = weather.fresh
        cloudCover = weather.cloudCover
        wetNow = model.rainNowcast.map { cast in cast.usable(now: now) && cast.points.contains { $0.start <= now && now < $0.end && $0.wet } } ?? false
        let selected = sceneOverride ?? model.screen.wallpaper.scene
        let automatic = WallpaperAstronomy.automatic(at: now, home: model.homeLocation, weather: model.weather, fresh: fresh, wetNow: wetNow, cloudCover: cloudCover)
        scene = night ? "stars" : ["sky", "stars", "earth", "weather"].contains(selected) ? selected : automatic
        streamAvailable = Self.showsStream(model.backgrounds.stream, ambient: model.screen.ambient, night: night, demo: DemoHouse.enabled)
        if streamAvailable, let stream = model.backgrounds.stream {
            credit = "LIVE · \(stream.title)"
            return
        }
        switch scene {
        case "stars": credit = model.homeLocation != nil ? WallpaperStarCatalogue.bundled.credit : WallpaperAssets.fallbackStarCredit
        case "earth":
            if let fix = model.space.iss, abs(now.timeIntervalSince(fix.timestamp)) < 120 {
                credit = "Generated · Earth now, ISS from \(DemoHouse.enabled ? "Sample data" : "space feed") as of \(ClockPreferences.time(fix.timestamp))"
            } else { credit = "Generated · Earth now" }
        case "weather": credit = "Generated · Weather now, \(weather.source) as of \(weather.observedAt.map { ClockPreferences.time($0) } ?? "unknown")"
        default: credit = model.homeLocation == nil ? "Generated · Sky now · Location unavailable" : "Generated · Sky now, sun from your location"
        }
    }

    /// Whether the Stream/Live background shows the wall hub's live stream. iPhone, iPad and Mac show only a stream the
    /// webcast policy admits (`Webcast.ambientStream(for:)`); anything else leaves the wallpaper in place. Apple TV plays HLS only.
    static func showsStream(_ stream: Hub.Stream?, ambient: String, night: Bool, demo: Bool) -> Bool {
        guard !demo, ["stream", "live"].contains(ambient), !night, let stream, stream.live else { return false }
        #if os(iOS) || os(macOS)
        return Webcast.ambientStream(for: stream.url) != nil
        #elseif os(tvOS)
        return Webcast.isHLS(stream.url)
        #else
        return false
        #endif
    }
}
