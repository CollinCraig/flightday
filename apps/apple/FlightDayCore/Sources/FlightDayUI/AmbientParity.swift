import SwiftUI
import FlightDayCore

public struct AmbientView: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var theme
    @Environment(\.calm) private var calm
    @Environment(\.displayScale) private var displayScale
    /// nil until the wallpaper reports what it shows.
    @State private var wallpaperCredit: String?
    /// Credit for the photo actually on screen; empty while the theme colour shows.
    @State private var backdropCredit = ""
    @State private var wallpaperBlack = false
    var onWake: (() -> Void)?
    public init(onWake: (() -> Void)? = nil) { self.onWake = onWake }
    public var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let now = DisplayClock.now
            let launch = model.space.selection(at: now).headline
            let usesWallpaper = WallpaperFeature.usesWallpaper(mode: model.screen.ambient, demo: DemoHouse.enabled)
            GeometryReader { geometry in
                let layout = AmbientLayout(width: geometry.size.width, height: geometry.size.height)
                let drift = layout.drift(at: now, calm: calm, displayScale: displayScale)
                ZStack(alignment: .bottomLeading) {
                    if usesWallpaper {
                        WallpaperBackground(ambientCredit: $wallpaperCredit, ambientBlack: $wallpaperBlack)
                    } else {
                        BackdropView(model.backgrounds.current, fullBleed: true, drift: WallpaperFeature.available && WallpaperFeature.ambientMode(model.screen.ambient) == "animated" && !calm, credit: $backdropCredit)
                        #if os(iOS) || os(macOS)
                        if !WallpaperFeature.available, WallpaperFeature.ambientMode(model.screen.ambient) == "stream", let stream = model.backgrounds.stream {
                            WebcastPlayer(url: stream.url, muted: true).allowsHitTesting(false).ignoresSafeArea()
                        }
                        #endif
                    }
                    cluster(now, launch: launch, layout: layout)
                        .frame(width: layout.width, height: layout.height, alignment: .topLeading)
                        .padding(layout.inset)
                        .shadow(color: .black.opacity(0.6), radius: 8, y: 1)
                        .offset(x: drift.width, y: drift.height)
                        .opacity(usesWallpaper && wallpaperBlack ? 0 : 1)
                        .accessibilityHidden(usesWallpaper && wallpaperBlack)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .overlay(alignment: .topTrailing) {
                    if !wallpaperBlack, let look = model.lookUp {
                        LookUpCard(look).frame(width: min(360, geometry.size.width * 0.4), height: 130).clipped().padding(layout.inset)
                    }
                }
            }
        }
        .task { await model.space.watchISS(interval: 12) }
    }
    private func cluster(_ now: Date, launch: Launch?, layout: AmbientLayout) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let launch, ParityRules.flightDirector(launch, now: now) {
                    Button {
                        onWake?(); router.ambient = false; router.sheet = .launch(launch)
                    } label: {
                        Text("\(launch.mission) · \(Countdown.compact(to: launch.net, now: now))")
                    }.buttonStyle(BareButtonStyle()).accessibilityLabel("Open Flight Director")
                } else { Text("") }
            }.font(.system(size: layout.rowHeight * 0.7)).lineLimit(1)
                .frame(width: layout.width, height: layout.rowHeight, alignment: .leading).clipped()
            FixedScreenClock(ClockPreferences.parts(now), size: layout.fontSize)
                .frame(width: layout.width, height: layout.clockHeight, alignment: .topLeading)
                .accessibilityIdentifier("ambient-clock")
            slot(now.formatted(.dateTime.weekday(.wide).month(.wide).day()) + weatherLine, layout)
            slot(ClockPreferences.inline((model.weather ?? model.home.weather)?.summary ?? ""), layout)
            slot(ClockPreferences.inline(model.rainHint ?? ""), layout)
            RainAttribution().lineLimit(1).truncationMode(.tail).frame(width: layout.width, height: layout.rowHeight, alignment: .leading).clipped()
            slot(model.weather?.source ?? "", layout)
            slot(ParityRules.agenda(model.visibleAgendaEvents, now: now).first.map { "\($0.title) · \(Fmt.when($0.start))" } ?? "", layout)
            slot(model.home.alarm.enabled ? "Wake \(model.home.alarm.label)" : "", layout)
            slot(moment(now) ?? "", layout)
            slot(ambientBackgroundCredit, layout).foregroundStyle(ambientCreditColor)
                .accessibilityIdentifier("ambient-wallpaper-credit")
        }.foregroundStyle(theme.fg2)
    }
    private func slot(_ value: String, _ layout: AmbientLayout) -> some View {
        Text(value).font(.system(size: layout.rowHeight * 0.7)).lineLimit(1).truncationMode(.tail)
            .frame(width: layout.width, height: layout.rowHeight, alignment: .leading).clipped()
    }
    private var ambientBackgroundCredit: String {
        guard WallpaperFeature.usesWallpaper(mode: model.screen.ambient, demo: DemoHouse.enabled) else {
            return backdropCredit
        }
        let input = WallpaperInput(model: model, router: router)
        if input.black { return "" }
        return wallpaperCredit ?? WallpaperPosterCredit.text(scene: input.scene)
    }
    private var ambientCreditColor: Color {
        guard WallpaperFeature.usesWallpaper(mode: model.screen.ambient, demo: DemoHouse.enabled) else { return theme.fg2 }
        return WallpaperInput(model: model, router: router).night ? Color(red: 0.13, green: 0.055, blue: 0.01) : theme.fg2
    }
    private var weatherLine: String {
        guard let weather = model.weather ?? model.home.weather else { return "" }
        return " · \(Int(weather.temperature))°" + (weather.high.map { " · H \(Int($0))°" } ?? "") + (weather.low.map { " L \(Int($0))°" } ?? "")
    }
    private func moment(_ now: Date) -> String? {
        var lines = model.headlines.prefix(3).map(\.title)
        if let text = model.aiBrief?.bullets.first?.text { lines.append(text) }
        if let player = model.home.nowPlaying { lines.append("\(player.app.isEmpty ? "Now playing" : player.app) · \(ParityRules.roomLabel(player.room))") }
        return lines.isEmpty ? nil : lines[Int(now.timeIntervalSince1970 / 30) % lines.count]
    }
}
