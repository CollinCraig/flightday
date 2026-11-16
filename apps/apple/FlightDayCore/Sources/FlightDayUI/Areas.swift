import SwiftUI
import FlightDayCore

// The five areas every platform shares: Home · Space · House · Night · Status.
// (Home and Space are composed per platform; House, Night and Status are the same building blocks everywhere.)

// MARK: - House

public struct HouseArea: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var wide: Bool
    public init(wide: Bool) { self.wide = wide }

    public var body: some View {
        let home = model.home
        if !home.status.isConnected {
            Tile("House", fill: false) {
                VStack(alignment: .leading, spacing: 10 * u) {
                    Standby("house", "The house isn't connected yet", home.status == .notConfigured ? "" : home.status.label)
                    Button { router.sheet = .settings } label: { Label("Settings", systemImage: "gearshape").ofont(.secondary, .semibold).labelStyle(.titleAndIcon).obuttonLabel(u) }
                        .buttonStyle(OButtonStyle())
                }
            }
        } else {
            HouseRoomBoard(wide: wide).environment(\.theme, model.houseBoardQuiet ? .houseQuiet : t)
        }
    }
}

/// Home Assistant scenes and scripts (the built-in routines live on Home and Night).
public struct HouseScenesTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.uiScale) private var u
    public init() {}
    public var body: some View {
        Tile("Scenes", fill: false) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8 * u), GridItem(.flexible())], spacing: 8 * u) {
                ForEach(model.home.scenes.prefix(8)) { s in
                    SceneButton(s.name, s.domain == "scene" ? "Scene" : "Script", "sparkles") { Task { await model.home.activate(s) } }
                }
            }
        }
    }
}

// MARK: - Night (Sleep & Wake)

public struct NightArea: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var wide: Bool
    public init(wide: Bool) { self.wide = wide }

    public var body: some View {
        VStack(spacing: 12) {
            GoodnightFlow(embedded: true, onDone: {}).frame(maxHeight: .infinity)
            ScrollView { VStack(spacing: 12) { GoodnightLogView(latestOnly: true); BackToBedButton(); TrainingView(); SleepTile() } }
                .frame(maxHeight: wide ? 180 : 120).accessibilityIdentifier("gn-night-extras")
        }
    }

}

// MARK: - Status

#if FLIGHTDAY_HOUSE
public struct LimitsTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init() {}
    public var body: some View {
        let old = model.hubIsStale || (model.limitsAt.map { Date.now.timeIntervalSince($0) > 15 * 60 } ?? true)
        Tile("Plan limits", fill: false) {
            AsOf(model.limitsAt, stale: old)
        } content: {
            VStack(spacing: 0) {
                ForEach(model.limits) { l in
                    VStack(alignment: .leading, spacing: 7 * u) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(l.label).ofont(.body, .semibold).foregroundStyle(t.fg2)
                            Text(l.windowLabel).ofont(.chip).foregroundStyle(t.fg)
                            if l.stale { Chip("stale", color: t.org) }
                            Spacer()
                            Text("\(Int(l.usedPercent.rounded()))% used").ofont(.body, .semibold, mono: true).foregroundStyle(l.usedPercent >= 90 ? t.red : t.fg2)
                        }
                        Meter(l.usedPercent / 100, color: l.usedPercent >= 90 ? t.red : l.label.localizedCaseInsensitiveContains("codex") ? t.cyn : t.yel)
                        HStack {
                            Text("\(Int(l.leftPercent.rounded()))% left").ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.fg)
                            Spacer()
                            if let r = l.resetsAt, r > .now {
                                TimeText("resets \(r.formatted(.dateTime.weekday(.abbreviated))) \(Fmt.time(r)) · \(Countdown.compact(to: r))").ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut)
                            }
                        }
                    }
                    .padding(.vertical, 10 * u)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(l.label) \(l.windowLabel) limit: \(Int(l.leftPercent.rounded())) percent left")
                    if l.id != model.limits.last?.id { Hairline() }
                }
            }
            .dimmedWhenStale(old)
        }
    }
}
#else
public struct LimitsTile: View { public init() {}
    public var body: some View { EmptyView() }
}
#endif

#if FLIGHTDAY_HOUSE
public struct AgentsTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var limit: Int
    public init(limit: Int = 5) { self.limit = limit }
    public var body: some View {
        let a = model.activity
        Tile("Agents", fill: false) {
            if model.hubIsStale { AsOf(model.hubAt, stale: true) }
            else if let a { Text("\(a.running) running · \(a.finishedToday) finished today").ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut) }
        } content: {
            let list = Array((a?.agents ?? []).prefix(limit))
            if list.isEmpty {
                Standby("cpu", model.hubIsStale ? "wallhub is not answering" : "No agent activity")
            } else {
                VStack(spacing: 0) {
                    ForEach(list) { g in
                        HStack(alignment: .top, spacing: 10 * u) {
                            Capsule().fill(g.isRunning ? t.grn : t.dim).frame(width: 3 * u, height: 30 * u)
                            VStack(alignment: .leading, spacing: 2 * u) {
                                Text(g.title).ofont(.secondary, .medium).foregroundStyle(t.fg2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                Text([g.machine, g.model].filter { !$0.isEmpty }.joined(separator: " · ")).ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.fg).lineLimit(1)
                            }
                            Spacer(minLength: 6 * u)
                            Text(g.isRunning ? "running" : (g.endedAt.map { Fmt.ago($0) } ?? g.status)).ofont(.eyebrow, .regular, mono: true).foregroundStyle(g.isRunning ? t.grn : t.mut).fixedSize()
                        }
                        .padding(.vertical, 8 * u)
                        .accessibilityElement(children: .combine)
                        if g.id != list.last?.id { Hairline() }
                    }
                }
                .dimmedWhenStale(model.hubIsStale)
            }
        }
    }
}
#else
public struct AgentsTile: View { public init() {}
    public var body: some View { EmptyView() }
}
#endif

public struct StatusArea: View {
    @Environment(AppModel.self) private var model
    @Environment(\.uiScale) private var u
    var wide: Bool
    public init(wide: Bool) { self.wide = wide }
    public var body: some View { ParityStatus(wide: wide) }
}

// MARK: - Weather today

public struct WeatherTile: View {
    @Environment(\.openURL) private var openURL
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init() {}
    public var body: some View {
        if let w = model.weather ?? model.home.weather {
            Tile("Weather", fill: false) {
                Text(w.source).ofont(.eyebrow).foregroundStyle(t.mut)
            } content: {
                VStack(alignment: .leading, spacing: 10 * u) {
                    HStack(alignment: .center, spacing: 12 * u) {
                        Image(systemName: w.symbol).font(.system(size: 30 * u)).symbolRenderingMode(.hierarchical).foregroundStyle(t.fg2)
                        Text("\(Int(w.temperature.rounded()))°").ofont(.count, .bold, mono: true).foregroundStyle(t.fg2)
                        VStack(alignment: .leading, spacing: 3 * u) {
                            Text(w.condition).ofont(.body, .semibold).foregroundStyle(t.fg2)
                            if let h = w.high, let l = w.low {
                                Text("H \(Int(h.rounded()))°  L \(Int(l.rounded()))°").ofont(.secondary, .regular, mono: true).foregroundStyle(t.fg)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    if let feelsLike = w.feelsLike { Text("\(w.feelsLikeLabel) \(Int(feelsLike.rounded()))°").ofont(.secondary).foregroundStyle(t.fg) }
                    if let message = model.rainHint {
                        VStack(alignment: .leading, spacing: 4) {
                            TimeText(ClockPreferences.inline(message)).ofont(.body).foregroundStyle(t.org)
                            Text(model.rainNowcast?.source ?? "").ofont(.eyebrow).foregroundStyle(t.mut)
                        }
                    }
                    RainAttribution()
                    #if !os(tvOS) && !os(watchOS)
                    if let url = AccuWeather.locationURL(home: model.homeLocation) {
                        Button("Open in AccuWeather") { openURL(url) }.ofont(.button).buttonStyle(OButtonStyle())
                    }
                    #endif
                    Text(w.summary).ofont(.secondary).foregroundStyle(t.fg).fixedSize(horizontal: false, vertical: true)
                    if !w.hours.isEmpty {
                        Hairline()
                        ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(w.hours) { h in
                                VStack(spacing: 4 * u) {
                                    ClockLabel(ClockPreferences.parts(h.time)).ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut).lineLimit(1).minimumScaleFactor(0.7)
                                    Image(systemName: h.symbol).font(.system(size: 12 * u)).symbolRenderingMode(.hierarchical).foregroundStyle(t.fg).frame(height: 15 * u)
                                    Text("\(Int(h.temperature.rounded()))°").ofont(.chip, .medium, mono: true).foregroundStyle(t.fg2)
                                    Text(h.hasRainChance && h.rainChance >= 10 ? "\(h.rainChance)%" : " ").ofont(.eyebrow, .regular, mono: true).foregroundStyle(h.rainChance >= 50 ? t.acc : t.mut)
                                }
                                .frame(width: (ClockPreferences.shared.mode == .both ? 122 : ClockPreferences.shared.mode == .twentyFour ? 48 : 78) * u)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(Fmt.time(h.time)): \(Int(h.temperature.rounded())) degrees, " + (h.hasRainChance ? "\(h.rainChance) percent chance of rain" : "rain chance unavailable"))
                            }
                        }
                        }.scrollIndicators(.hidden)
                    }
                    if let rise = w.sunrise, let set = w.sunset {
                        Hairline()
                        HStack(spacing: 16 * u) {
                            Label { TimeText(Fmt.time(rise)) } icon: { Image(systemName: "sunrise") }.labelStyle(.titleAndIcon)
                            Label { TimeText(Fmt.time(set)) } icon: { Image(systemName: "sunset") }.labelStyle(.titleAndIcon)
                            Spacer()
                        }
                        .ofont(.chip, .regular, mono: true).foregroundStyle(t.fg)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Sunrise \(Fmt.time(rise)), sunset \(Fmt.time(set))")
                    }
                }
            }
        }
    }
}

// MARK: - Home tiles (order and visibility come from this screen's settings)

public extension AppModel {
    /// The areas this screen offers, in order.
    var areas: [Workspace] { screen.visibleAreas.compactMap(Workspace.init(rawValue:)) }

    /// Home tiles to draw right now: the screen's chosen order, minus anything with nothing to show.
    var homeTiles: [String] {
        ScreenPrefs.normalizedTiles(screen.homeTiles).filter { id in
            return switch id {
            case "weather": (weather ?? home.weather) != nil
            case "limits": personalContext.showsBuilderDesk && !limits.isEmpty
            case "due": dueState != .hidden
            case "playing": home.nowPlaying?.isPlaying == true
            case "alerts": !alerts.isEmpty || lookUp != nil || !home.status.isConnected
            default: ScreenPrefs.allTiles.contains(id)
            }
        }
    }
}

public struct HomeTileView: View {
    let id: String
    /// true = inside a scrolling stack (tiles size themselves); false = a column that fills the screen.
    let stacked: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.uiScale) private var u
    public init(_ id: String, stacked: Bool) { self.id = id; self.stacked = stacked }

    public var body: some View {
        switch id {
        case "now": LaunchControlTile(clockSize: stacked ? 52 : 60).fixedSize(horizontal: false, vertical: true)
        case "weather": WeatherTile()
        case "today":
            if model.agenda.upcoming.isEmpty { AgendaTile().fixedSize(horizontal: false, vertical: true) }
            else if stacked { AgendaTile(limit: 6).frame(height: 300 * u) } else { AgendaTile() }
        case "due": DueNextTile(limit: stacked ? 4 : 5)
        case "sleep": SleepWakeTile()
        case "house": ScenesLightsTile().fixedSize(horizontal: false, vertical: true)
        case "playing": NowPlayingTile()
        case "alerts": AlertsTile()
        case "limits": LimitsTile()
        case "orbit": if stacked { EarthTile().frame(height: 360 * u) } else { EarthTile() }
        case "wire": if stacked { WireTile(limit: 4).frame(height: 330 * u) } else { WireTile(limit: 6) }
        case "manifest": if stacked { ManifestTile(limit: 4, compact: true, scrolls: false) } else { ManifestTile(limit: 5, compact: true) }
        default: EmptyView()
        }
    }
}

/// Home, laid out from the screen's tile list: three columns on a wide screen, two on iPad portrait, one on iPhone.
/// Every layout scrolls, so no tile is ever cut off however many are switched on.
public struct HomeArea: View {
    let columns: Int
    @Environment(AppModel.self) private var model
    @Environment(\.uiScale) private var u
    public init(columns: Int) { self.columns = columns }

    /// Rough tile heights (in layout units), used only to share the tiles out evenly between columns.
    private func weight(_ id: String) -> Double {
        switch id {
        case "launch": 430
        case "weather": 290
        case "today": model.agenda.upcoming.isEmpty ? 110 : 300
        case "due": 300
        case "sleep": 280
        case "scenes": 240
        case "limits": 250
        case "orbit": 360
        case "wire": 330
        case "manifest": 440
        default: 200
        }
    }

    /// The tiles in the screen's order, split into columns of similar height (reading down each column in turn).
    static func split(_ tiles: [String], into columns: Int, weight: (String) -> Double) -> [[String]] {
        guard columns > 1 else { return [tiles] }
        var out: [[String]] = []
        var rest = tiles[...]
        for column in 0..<columns {
            let left = columns - column
            if left == 1 { out.append(Array(rest)); break }
            let target = rest.reduce(0) { $0 + weight($1) } / Double(left)
            var taken: [String] = [], sum = 0.0
            while let next = rest.first, rest.count > left - 1 {
                let w = weight(next)
                if !taken.isEmpty, sum + w / 2 > target { break }
                taken.append(next); sum += w; rest = rest.dropFirst()
            }
            out.append(taken)
        }
        return out.filter { !$0.isEmpty }
    }

    public var body: some View {
        let cols = Self.split(model.homeTiles, into: max(columns, 1), weight: weight)
        ScrollView {
            WakeControlEntry().padding(.horizontal)
            HStack(alignment: .top, spacing: 12 * u) {
                ForEach(Array(cols.enumerated()), id: \.offset) { _, col in
                    VStack(spacing: 12 * u) { ForEach(col, id: \.self) { HomeTileView($0, stacked: true) } }.frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 20 * u)
            GoNoGoLine().padding(.bottom, 12 * u)
            HomeHealthGlance().padding(.bottom, 12 * u)
            IntegrationLines(surface: "home").padding(.bottom, 8 * u)
        }
        .scrollIndicators(.hidden)
    }
}

// MARK: - Control center: how each screen is set up

public struct ScreenControls: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    @State private var selected = ScreenPrefs.deviceID
    @State private var name = ""

    public init() {}

    private var prefs: ScreenPrefs { model.configuredScreens[selected] ?? model.screen }
    private var mayRead: Bool { selected == model.currentScreenID || model.home.contract != 3 || model.home.clientInfo?.principal == .admin }
    private var mayEdit: Bool { mayRead && (selected == model.currentScreenID || model.home.contract != 3 || model.screens[selected] != nil) }
    private func change(_ edit: (inout ScreenPrefs) -> Void) {
        guard mayEdit else { return }
        var p = prefs
        edit(&p)
        model.update(screenID: selected, p)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.configuredScreens.count > 1 {
                ScrollView(.horizontal) {
                    HStack(spacing: 6 * u) {
                        ForEach(model.configuredScreens.sorted { $0.value.name < $1.value.name }, id: \.key) { id, p in
                            Button { selected = id; name = p.name } label: {
                                Text(id == model.currentScreenID ? "\(p.name) (this one)" : p.name).ofont(.secondary, .semibold).padding(.horizontal, 11 * u).padding(.vertical, 7 * u)
                            }
                            .buttonStyle(OButtonStyle(prominent: selected == id))
                            .contextMenu {
                                if model.home.contract != 3, id != model.currentScreenID { Button("Forget this screen", systemImage: "trash", role: .destructive) { model.forget(screenID: id); selected = model.currentScreenID } }
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden).padding(.vertical, 9 * u)
                Hairline()
            }
            if let configured = RolesStore.current.screen(selected) {
                Text(configured.alarm ? "Joins house alarms" : "Alarms stay on the selected screens")
                    .ofont(.secondary).foregroundStyle(t.fg)
            }
            if !mayRead { Text("Change this screen’s settings from an administrator’s device.").ofont(.secondary).foregroundStyle(t.mut) }
            else if !mayEdit {
                Button("Load screen settings") { Task { await model.readScreenPrefs(selected) } }
                    .buttonStyle(OButtonStyle(padded: true))
            }
            HStack(spacing: 12 * u) {
                Text("Name").ofont(.secondary, .medium).foregroundStyle(t.fg2).frame(width: 150 * u, alignment: .leading)
                TextField("Name", text: $name, prompt: Text(ScreenPrefs.defaultName).foregroundStyle(t.mut))
                    .ofont(.secondary).foregroundStyle(t.fg2).textFieldStyle(.plain).labelsHidden()
                    .onSubmit { if model.home.contract != 3 { change { $0.name = name.isEmpty ? ScreenPrefs.defaultName : name } } }
                    .disabled(model.home.contract == 3)
            }
            .padding(.vertical, 10 * u).disabled(!mayEdit)
            Hairline()
            row("Areas") {
                ForEach(ScreenPrefs.allAreas, id: \.self) { a in
                    let on = a == "home" || prefs.areas.contains(a)
                    Button { change { $0.toggleArea(a) } } label: { Text(a.capitalized).ofont(.secondary, .semibold).padding(.horizontal, 10 * u).padding(.vertical, 7 * u) }
                        .buttonStyle(OButtonStyle(prominent: on)).disabled(a == "home")
                        .accessibilityLabel("\(a.capitalized) area \(on ? "shown" : "hidden")")
                }
            }
            Hairline()
            Toggle("Show Go/No-Go", isOn: Binding(get: { prefs.showGoNoGo }, set: { value in change { $0.showGoNoGo = value } }))
                .ofont(.secondary).padding(.vertical, 10 * u).disabled(!mayEdit).accessibilityIdentifier("screen-show-go-no-go")
            Hairline()
            row("Theme") {
                ForEach(Theme.all) { th in
                    Button { change { $0.theme = th.id } } label: { Text(th.name.capitalized).ofont(.secondary, .semibold).padding(.horizontal, 10 * u).padding(.vertical, 7 * u) }
                        .buttonStyle(OButtonStyle(prominent: prefs.theme == th.id))
                }
            }
            Hairline()
            row("Night look") {
                ForEach(NightLook.allCases) { look in
                    Button { change { $0.nightLook = look.rawValue } } label: { Text(look.label).ofont(.secondary, .semibold).padding(.horizontal, 10 * u).padding(.vertical, 7 * u) }
                        .buttonStyle(OButtonStyle(prominent: prefs.nightLook == look.rawValue))
                }
            }
            if selected == model.currentScreenID, let bedroom = RolesStore.current.roles.bedroom { row("Wake room") {
                Button { change { $0.wakeRoom = nil } } label: { Text("Other room / handheld").padding(8 * u) }
                    .buttonStyle(OButtonStyle(prominent: prefs.wakeRoom != bedroom))
                Button { change { $0.wakeRoom = bedroom } } label: { Text("Bedroom screen").padding(8 * u) }
                    .buttonStyle(OButtonStyle(prominent: prefs.wakeRoom == bedroom))
            } }
            Hairline()
            WallpaperSettings(prefs: prefs) { edit in change(edit) }
            Hairline()
            percent("Brightness", prefs.brightness, auto: "Auto") { v in change { $0.brightness = v } }
            Hairline()
            row("At night") {
                ForEach([("dim", "Dim"), ("off", "Off"), ("stay_on", "Stay on")], id: \.0) { id, label in
                    Button { change { $0.nightBehavior = prefs.nightBehavior == id ? nil : id } } label: { Text(label).ofont(.secondary, .semibold).padding(.horizontal, 10 * u).padding(.vertical, 7 * u) }
                        .buttonStyle(OButtonStyle(prominent: prefs.nightBehavior == id))
                }
            }
            if prefs.nightBehavior == "dim" {
                Hairline()
                percent("Night brightness", prefs.nightBrightness, auto: "Default") { v in change { $0.nightBrightness = v } }
            }
            Hairline()
            Text("HOME TILES").ofont(.eyebrow, .semibold).tracking(1.1 * u).foregroundStyle(t.mut).padding(.top, 12 * u).padding(.bottom, 4 * u)
            // Shown tiles first in their order, then the hidden ones.
            let order = prefs.homeTiles + ScreenPrefs.allTiles.filter { !prefs.homeTiles.contains($0) }
            ForEach(order, id: \.self) { id in
                let on = prefs.homeTiles.contains(id)
                HStack(spacing: 8 * u) {
                    Capsule().fill(on ? t.grn : t.dim).frame(width: 3 * u, height: 14 * u)
                    Text(ScreenPrefs.tileLabel(id)).ofont(.secondary, .medium).foregroundStyle(on ? t.fg2 : t.mut)
                    Spacer()
                    if on {
                        mini("Move \(ScreenPrefs.tileLabel(id)) up", "chevron.up") { change { $0.moveTile(id, by: -1) } }
                        mini("Move \(ScreenPrefs.tileLabel(id)) down", "chevron.down") { change { $0.moveTile(id, by: 1) } }
                    }
                    Button { change { $0.toggleTile(id) } } label: { Text(on ? "Shown" : "Hidden").ofont(.chip, .semibold).frame(width: 58 * u).padding(.vertical, 6 * u) }
                        .buttonStyle(OButtonStyle(prominent: on))
                        .accessibilityLabel("\(ScreenPrefs.tileLabel(id)) \(on ? "shown" : "hidden")")
                }
                .padding(.vertical, 6 * u).disabled(!mayEdit)
            }
        }
        .onAppear { selected = model.currentScreenID; name = prefs.name }
        .onChange(of: model.currentScreenID) { _, id in selected = id; name = prefs.name }
        .task(id: selected) {
            let requested = selected, original = name
            await model.readScreenPrefs(requested)
            if selected == requested, name == original { name = prefs.name }
        }
    }

    private func row<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        HStack(spacing: 6 * u) {
            Text(title).ofont(.secondary, .medium).foregroundStyle(t.fg2).frame(width: 150 * u, alignment: .leading)
            ScrollView(.horizontal) { HStack(spacing: 6 * u) { content() } }.scrollIndicators(.hidden)
        }
        .padding(.vertical, 9 * u).disabled(!mayEdit)
    }

    /// 0–100 % in steps of ten; stepping below zero clears the value (the screen decides for itself).
    private func percent(_ title: String, _ value: Int?, auto: String, set: @escaping (Int?) -> Void) -> some View {
        HStack(spacing: 8 * u) {
            Text(title).ofont(.secondary, .medium).foregroundStyle(t.fg2).frame(width: 150 * u, alignment: .leading)
            mini("\(title) down", "minus") { set(value.flatMap { $0 <= 0 ? nil : max(0, $0 - 10) }) }
            Text(value.map { "\($0)%" } ?? auto).ofont(.secondary, .semibold, mono: true).foregroundStyle(value == nil ? t.mut : t.fg2).frame(width: 64 * u)
            mini("\(title) up", "plus") { set(min(100, (value ?? -10) + 10)) }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8 * u).disabled(!mayEdit)
        .accessibilityElement(children: .contain)
    }

    private func mini(_ label: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 11 * u, weight: .semibold)).frame(width: 30 * u, height: 28 * u) }
            .buttonStyle(OButtonStyle()).accessibilityLabel(label)
    }
}

/// Home's Sleep & Wake summary: next wake time, the week at a glance, and Goodnight.
public struct SleepWakeTile: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init() {}

    public var body: some View {
        let alarm = model.home.alarm
        Tile("Sleep & Wake", fill: false) {
            if model.home.scheduleIsRemembered { AsOf(model.home.rememberedAt, stale: true) }
            else { Chip(alarm.enabled ? "Alarm armed" : "Alarm off", color: alarm.enabled ? t.grn : nil) }
        } content: {
            VStack(alignment: .leading, spacing: 10 * u) {
                HStack(alignment: .firstTextBaseline, spacing: 10 * u) {
                    ClockLabel(ClockPreferences.parts(hour: alarm.hour, minute: alarm.minute)).ofont(.count, .bold, mono: true).foregroundStyle(alarm.enabled ? t.fg2 : t.mut).lineLimit(1).minimumScaleFactor(0.6).layoutPriority(1)
                    VStack(alignment: .leading, spacing: 2 * u) {
                        if let d = alarm.date { Text(d.formatted(.dateTime.weekday(.wide))).ofont(.secondary, .medium).foregroundStyle(t.fg2) }
                        if alarm.enabled, alarm.nextFire() > .now {
                            Text("liftoff in \(Countdown.words(to: alarm.nextFire()))").ofont(.chip).foregroundStyle(t.fg)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Next wake \(alarm.label), alarm \(alarm.enabled ? "armed" : "off")")
                if let sound = model.home.sleepSound, sound != "Off" {
                    Label(sound + (RolesStore.current.roles.sleep_speaker == nil ? " · device volume" : " · speaker volume " + model.home.sonosVolumeLabel), systemImage: "cloud.bolt.rain").ofont(.chip).foregroundStyle(t.fg)
                }
                if !model.home.week.isEmpty {
                    HStack(spacing: 5 * u) {
                        ForEach(model.home.week) { d in
                            VStack(spacing: 2 * u) {
                                Text(String(d.name.prefix(3)).uppercased()).ofont(.eyebrow, .semibold).foregroundStyle(t.mut)
                                ClockLabel(ClockPreferences.parts(hour: d.hour, minute: d.minute)).ofont(.eyebrow, .regular, mono: true).foregroundStyle(d.enabled ? t.fg2 : t.mut)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 5 * u)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 5 * u, style: .continuous))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(d.name) \(d.enabled ? d.timeText : "off")")
                        }
                    }
                }
                Button { router.sheet = .goodnight } label: {
                    Label("Goodnight", systemImage: "moon").ofont(.secondary, .semibold).labelStyle(.titleAndIcon).frame(maxWidth: .infinity).padding(.vertical, 9 * u)
                }
                .buttonStyle(OButtonStyle(prominent: true))
                BackToBedButton()
            }
        }
    }
}

// MARK: - Sleep log

/// Last night and the seven-day average for each person who has a log here: yourself, plus anyone sharing with the house.
public struct SleepTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init() {}

    public var body: some View {
        let people = model.sleepPeople
        if !people.isEmpty {
            Tile("Last night", fill: false) {
                if model.sleepPrefs.share { Chip(model.sleepShared == true ? "Shared with the house" : "Sharing pending", color: model.sleepShared == true ? t.acc : nil) }
            } content: {
                HStack(alignment: .top, spacing: 16 * u) {
                    ForEach(people.prefix(2)) { p in person(p).frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
        }
    }

    private func person(_ p: SleepSummary) -> some View {
        VStack(alignment: .leading, spacing: 6 * u) {
            Text(p.name).ofont(.secondary, .semibold).foregroundStyle(t.fg)
            if let n = p.lastNight {
                Text(n.durationText).ofont(.title, .bold, mono: true).foregroundStyle(t.fg2)
                TimeText("\(Fmt.time(n.bed)) → \(Fmt.time(n.wake))").ofont(.chip, .regular, mono: true).foregroundStyle(t.fg)
                if n.hasStages { stageBar(n) }
            } else {
                Text("No sleep logged last night").ofont(.secondary).foregroundStyle(t.fg)
            }
            if let avg = p.averageAsleepMinutes, p.nights > 1 {
                Text("\(p.nights)-night average \(SleepNight.text(avg))").ofont(.chip).foregroundStyle(t.mut)
            }
            Text(p.sourceLabel).ofont(.eyebrow).foregroundStyle(t.mut)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(p.lastNight.map { "\(p.name) slept \($0.asleepMinutes / 60) hours \($0.asleepMinutes % 60) minutes" } ?? "\(p.name): no sleep logged last night")
    }

    /// Deep · core · REM · awake, proportional.
    private func stageBar(_ n: SleepNight) -> some View {
        let parts: [(String, Int, Color)] = [("Deep", n.deepMinutes ?? 0, t.acc), ("Core", n.coreMinutes ?? 0, t.acc.opacity(0.55)),
                                            ("REM", n.remMinutes ?? 0, t.fg2.opacity(0.7)), ("Awake", n.awakeMinutes ?? 0, t.org.opacity(0.8))]
        let total = max(1, parts.map(\.1).reduce(0, +))
        return VStack(alignment: .leading, spacing: 4 * u) {
            GeometryReader { g in
                HStack(spacing: 1.5 * u) {
                    ForEach(parts, id: \.0) { _, m, c in
                        if m > 0 { RoundedRectangle(cornerRadius: 2 * u).fill(c).frame(width: max(2, (g.size.width - 6 * u) * CGFloat(m) / CGFloat(total))) }
                    }
                }
            }
            .frame(height: 7 * u)
            Text(parts.filter { $0.1 > 0 }.map { "\($0.0) \($0.1 / 60):\(String(format: "%02d", $0.1 % 60))" }.joined(separator: "  ")).ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

/// Settings for the sleep log on this device. Everything is off until the person turns it on here.
public struct SleepSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    @State private var name = ""
    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12 * u) {
                Text("Your name").ofont(.secondary, .medium).foregroundStyle(t.fg2).frame(width: 150 * u, alignment: .leading)
                TextField("Your name", text: $name, prompt: Text("shown next to your sleep").foregroundStyle(t.mut))
                    .ofont(.secondary).foregroundStyle(t.fg2).textFieldStyle(.plain).labelsHidden()
                    .onSubmit { model.sleepPrefs.name = name; Task { await model.refreshSleep() } }
            }
            .padding(.vertical, 10 * u)
            if model.healthSleep != nil {
                Hairline()
                toggle("Read sleep from Apple Health", "Uses the stages your Apple Watch records. Nothing leaves this phone unless sharing is on.", model.sleepPrefs.useHealth) {
                    model.sleepPrefs.useHealth.toggle()
                    Task { await model.refreshSleep() }
                }
            }
            Hairline()
            toggle("Share my summary with the house", "Sends last night and the 7-night average to wallhub so the TVs can show it. Never the raw data. Turning this off removes it.",
                   model.sleepPrefs.share) {
                model.sleepPrefs.share.toggle()
            }
        }
        .onAppear { name = model.sleepPrefs.name }
    }

    private func toggle(_ title: String, _ note: String, _ on: Bool, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 10 * u) {
            VStack(alignment: .leading, spacing: 2 * u) {
                Text(title).ofont(.secondary, .medium).foregroundStyle(t.fg2)
                Text(note).ofont(.chip).foregroundStyle(t.mut).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8 * u)
            Button(action: action) { Text(on ? "On" : "Off").ofont(.secondary, .semibold).frame(width: 46 * u).padding(.vertical, 7 * u) }
                .buttonStyle(OButtonStyle(prominent: on))
                .accessibilityLabel("\(title): \(on ? "on" : "off")")
        }
        .padding(.vertical, 9 * u)
    }
}

// MARK: - AI brief

/// The daily AI brief (and, below it, the newest AI headlines). Each line opens the article it came from.
public struct AITile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var bullets: Int
    var news: Int
    public init(bullets: Int = 6, news: Int = 3) { self.bullets = bullets; self.news = news }

    public var body: some View {
        let brief = model.aiBrief
        let items = Array(model.aiNews.prefix(news))
        if brief != nil || !items.isEmpty {
            Tile("AI", fill: false) {
                if model.hubIsStale { AsOf(model.hubAt, stale: true) } else { AsOf(brief?.generatedAt, stale: false) }
            } content: {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array((brief?.bullets ?? []).prefix(bullets))) { b in
                        Button { if let url = b.url { openURL(url) } } label: {
                            VStack(alignment: .leading, spacing: 2 * u) {
                                Text(b.text).ofont(.secondary, .medium).foregroundStyle(t.fg2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                if !b.sourceTitle.isEmpty { Text(b.sourceTitle).ofont(.eyebrow).foregroundStyle(t.fg).lineLimit(2).multilineTextAlignment(.leading) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7 * u)
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityHint("Opens the source article")
                        Hairline()
                    }
                    ForEach(items) { n in
                        Button { if let url = n.url { openURL(url) } } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8 * u) {
                                Text(n.title).ofont(.secondary).foregroundStyle(t.fg2).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer(minLength: 6 * u)
                                Text(n.site).ofont(.eyebrow).foregroundStyle(t.mut).lineLimit(1).fixedSize()
                            }
                            .padding(.vertical, 6 * u)
                        }
                        .buttonStyle(RowButtonStyle())
                        if n.id != items.last?.id { Hairline() }
                    }
                }
            }
        }
    }
}
