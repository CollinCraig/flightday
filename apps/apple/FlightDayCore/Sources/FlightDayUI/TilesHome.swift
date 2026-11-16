import SwiftUI
import FlightDayCore

// MARK: - Agenda

public struct AgendaTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var limit: Int
    public init(limit: Int = 9) { self.limit = limit }

    public var body: some View {
        let agenda = model.agenda
        Tile(ParityRules.tomorrowLeads(model.visibleAgendaEvents, now: DisplayClock.now) ? "Tomorrow" : "Today") {
            if agenda.source == .eventKit || agenda.source == .homeAssistant {
                let now = DisplayClock.now, calendar = ClockPreferences.shared.calendar
                let remaining = model.visibleAgendaEvents.filter { !$0.allDay && $0.start > now && calendar.isDate($0.start, inSameDayAs: now) }.count
                Text("\(remaining) to go").ofont(.eyebrow).foregroundStyle(t.mut)
            }
        } content: {
            switch agenda.source {
            case .needsPermission:
                VStack(alignment: .leading, spacing: 10 * u) {
                    Standby("calendar", "Calendar is not connected yet")
                    Button { Task { await agenda.requestAccess() } } label: {
                        Label("Show my calendar", systemImage: "calendar").ofont(.secondary, .semibold).obuttonLabel(u)
                    }.buttonStyle(OButtonStyle(prominent: true))
                }
            case .denied where agenda.events.isEmpty:
                Standby("calendar", "Calendar access is off")
            case .none:
                Standby("calendar", "No calendar connected")
            default:
                let list = Array(ParityRules.agenda(model.visibleAgendaEvents, now: DisplayClock.now).prefix(limit))
                if list.isEmpty {
                    Standby("calendar", "Nothing scheduled this week")
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { i, e in
                                if i == 0 ? !Calendar.current.isDateInToday(e.start) : !Calendar.current.isDate(e.start, inSameDayAs: list[i - 1].start) {
                                    HStack {
                                        Text(e.start.formatted(.dateTime.weekday(.wide)).uppercased())
                                        Spacer()
                                        Text(e.start.formatted(.dateTime.month(.abbreviated).day()).uppercased())
                                    }
                                    .ofont(.eyebrow, .semibold).tracking(1.1 * u).foregroundStyle(t.mut).padding(.top, 10 * u).padding(.bottom, 3 * u)
                                }
                                AgendaRow(e)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
    }
}

public struct AgendaRow: View {
    let e: AgendaEvent
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init(_ e: AgendaEvent) { self.e = e }
    public var body: some View {
        let past = e.end < .now
        HStack(spacing: 9 * u) {
            Capsule().fill((e.colorHex.map { Color(hex: $0) } ?? t.acc).opacity(past ? 0.35 : 0.9)).frame(width: 3 * u, height: 22 * u)
            Group {
                if e.allDay { Text("all day") }
                else { ClockLabel(ClockPreferences.parts(e.start)) }
            }.ofont(.secondary, .regular, mono: true).foregroundStyle(past ? t.mut : t.fg)
                .lineLimit(1).minimumScaleFactor(0.7).frame(width: (ClockPreferences.shared.mode == .both ? 142 : ClockPreferences.shared.mode == .twentyFour ? 54 : 86) * u, alignment: .leading)
            VStack(alignment: .leading, spacing: 1 * u) {
                Text(e.title).ofont(.secondary, .medium).foregroundStyle(past ? t.mut : t.fg2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if !e.location.isEmpty { Text(e.location).ofont(.eyebrow).foregroundStyle(t.mut).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5 * u)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Scenes

public struct ScenesTile: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var columns: Int
    public init(columns: Int = 2) { self.columns = columns }

    public var body: some View {
        Tile("Scenes") {
            if model.home.sleepMode { Chip("Sleep mode") }
        } content: {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8 * u), count: columns), spacing: 8 * u) {
                SceneButton("Goodnight", "Wake time, power down", "moon") { router.sheet = .goodnight }
                SceneButton("Try the alarm", "Wake sequence", "sunrise") { router.sheet = .sequence }
                SceneButton("Ambient", "Clock, background", "photo") { router.ambient = true }
                SceneButton("Next image", "Advance the feed", "forward.end") { model.backgrounds.advance() }
                ForEach(model.home.scenes.prefix(columns * 2)) { s in
                    SceneButton(s.name, model.home.canActivate(s) ? (s.domain == "scene" ? "Scene" : "Script") : model.home.controlExplanation(s.entityID), "sparkles") { Task { await model.home.activate(s) } }.disabled(!model.home.canActivate(s))
                }
            }
        }
    }
}

public struct SceneButton: View {
    let title: String, sub: String, symbol: String
    let action: () -> Void
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init(_ title: String, _ sub: String, _ symbol: String, action: @escaping () -> Void) {
        self.title = title; self.sub = sub; self.symbol = symbol; self.action = action
    }
    public var body: some View {
        Button(action: action) {
            HStack(spacing: 10 * u) {
                Image(systemName: symbol).font(.system(size: 15 * u, weight: .regular)).foregroundStyle(t.fg2).frame(width: 24 * u)
                VStack(alignment: .leading, spacing: 2 * u) {
                    Text(title).ofont(.secondary, .semibold).foregroundStyle(t.fg2).lineLimit(1).minimumScaleFactor(0.8)
                    Text(sub).ofont(.eyebrow).foregroundStyle(t.fg).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12 * u).padding(.vertical, 11 * u)
            .frame(maxWidth: .infinity, minHeight: 44 * u, alignment: .leading)
        }
        .buttonStyle(OButtonStyle())
        .accessibilityLabel("\(title). \(sub)")
    }
}

// MARK: - Lights

public struct LightsTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var limit: Int
    public init(limit: Int = 7) { self.limit = limit }

    public var body: some View {
        let home = model.home
        Tile("Lights") {
            if home.status.isConnected { Text("\(home.lightsOn) on").ofont(.eyebrow).foregroundStyle(t.mut) }
        } content: {
            if home.pairedScreen && home.lights.isEmpty && home.status.isConnected {
                Standby("lightbulb", "No lights on this screen")
            } else if home.lights.isEmpty && RolesStore.current.roles.wake_lights.isEmpty && RolesStore.current.roles.ring_lights.isEmpty {
                AddIntegrationOffer("Add lights")
            } else if !home.status.isConnected {
                HomeStandby(symbol: "lightbulb", what: "Lights")
            } else if home.lights.isEmpty {
                Standby("lightbulb", "Waiting for lights")
            } else {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(home.lights.prefix(limit)) { l in LightRow(l) }
                        }
                    }
                    .scrollIndicators(.hidden)
                    HStack(spacing: 8 * u) {
                        Button { Task { await home.setAllLights(on: false) } } label: {
                            Label("All off", systemImage: "moon").ofont(.secondary, .semibold).frame(maxWidth: .infinity).obuttonLabel(u)
                        }
                        Button { Task { await home.setAllLights(on: true) } } label: {
                            Label("All on", systemImage: "sun.max").ofont(.secondary, .semibold).frame(maxWidth: .infinity).obuttonLabel(u)
                        }
                    }
                    .buttonStyle(OButtonStyle())
                    .disabled(!home.lights.contains { home.canControl($0.entityID) })
                    .padding(.top, 8 * u)
                }
            }
        }
    }
}

public struct LightRow: View {
    let light: HAEntity
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init(_ light: HAEntity) { self.light = light }
    private var brightness: LightBrightness? {
        guard model.home.canControl(light.entityID) else { return nil }
        return LightBrightness(light)
    }
    private var stateDescription: String {
        guard model.home.canControl(light.entityID) else { return model.home.controlExplanation(light.entityID) }
        guard light.isOn else { return "Off" }
        if let brightness { return brightness.text }
        return "On"
    }
    public var body: some View {
        Button { Task { await model.home.toggle(light) } } label: {
            HStack(spacing: 10 * u) {
                Image(systemName: light.domain == "light" ? (light.isOn ? "lightbulb.fill" : "lightbulb") : "powerplug")
                    .font(.system(size: 14 * u)).foregroundStyle(light.isOn ? t.fg2 : t.mut).frame(width: 20 * u)
                Text(light.name).ofont(.secondary, .medium).foregroundStyle(t.fg2).lineLimit(1)
                Spacer(minLength: 4 * u)
                Group {
                    if let brightness {
                        Label(brightness.text, systemImage: LightBrightness.symbol).labelStyle(.titleAndIcon)
                            .accessibilityLabel(brightness.accessibilityLabel)
                    } else { Text(stateDescription) }
                }.ofont(.chip, .regular, mono: true).foregroundStyle(t.fg)
                Capsule().fill(light.isOn ? t.grn : t.sel)
                    .frame(width: 34 * u, height: 19 * u)
                    .overlay(alignment: light.isOn ? .trailing : .leading) { Circle().fill(light.isOn ? Color.white : t.mut).padding(2.5 * u) }
                    .animation(.snappy(duration: 0.2), value: light.isOn)
            }
            .padding(.vertical, 7 * u)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .disabled(!model.home.canControl(light.entityID))
        .accessibilityLabel(light.name)
        .accessibilityValue(brightness?.accessibilityLabel ?? stateDescription)
        .accessibilityAddTraits(.isToggle)
    }
}

/// Quiet line for a Home Assistant tile that lost its connection. Unconfigured tiles are not shown at all.
public struct HomeStandby: View {
    let symbol: String
    let what: String
    @Environment(AppModel.self) private var model
    public init(symbol: String, what: String) { self.symbol = symbol; self.what = what }
    public var body: some View { Standby(symbol, "\(what) offline", "Home Assistant \(model.home.status.label)") }
}

// MARK: - Now playing

public struct NowPlayingTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init() {}

    public var body: some View {
        let home = model.home
        Tile("Now playing") {
            if let np = home.nowPlaying { Text(np.room.lowercased()).ofont(.eyebrow).foregroundStyle(t.mut) }
        } content: {
            if !home.status.isConnected {
                HomeStandby(symbol: "music.note", what: "Now playing")
            } else if let np = home.nowPlaying {
                HStack(spacing: 14 * u) {
                    RemoteImage(np.artURL, maxPixel: 500) {
                        t.bg2.overlay(Image(systemName: "music.note").font(.system(size: 20 * u)).foregroundStyle(t.mut))
                    }
                    .frame(width: 104 * u, height: 104 * u)
                    .clipShape(RoundedRectangle(cornerRadius: 9 * min(u, 1.6), style: .continuous))
                    VStack(alignment: .leading, spacing: 4 * u) {
                        if !home.canControl(np.id) { Text(home.controlExplanation(np.id)).ofont(.chip).foregroundStyle(t.mut) }
                        Text(np.title).ofont(.body, .bold).foregroundStyle(t.fg2).lineLimit(2)
                        Text([np.artist, np.room].filter { !$0.isEmpty }.joined(separator: " · ")).ofont(.chip).foregroundStyle(t.mut).lineLimit(2).multilineTextAlignment(.leading)
                        HStack(spacing: 8 * u) {
                            control("backward.end.fill", "Previous") { await home.media(np.id, "media_previous_track") }
                            control(np.isPlaying ? "pause.fill" : "play.fill", np.isPlaying ? "Pause" : "Play", prominent: true) { await home.media(np.id, "media_play_pause") }
                            control("forward.end.fill", "Next") { await home.media(np.id, "media_next_track") }
                            if let v = np.volume {
                                Spacer(minLength: 2 * u)
                                control("minus", "Volume down") { await home.media(np.id, "volume_set", data: ["volume_level": .number(max(0, v - 0.04))]) }
                                Text("\(Int(v * 100))").ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut)
                                control("plus", "Volume up") { await home.media(np.id, "volume_set", data: ["volume_level": .number(min(1, v + 0.04))]) }
                            }
                        }
                        .padding(.top, 4 * u)
                    }
                }
            } else {
                Standby("music.note", "Nothing playing")
            }
        }
    }

    private func control(_ symbol: String, _ label: String, prominent: Bool = false, action: @escaping () async -> Bool) -> some View {
        Button { Task { _ = await action() } } label: {
            Image(systemName: symbol).font(.system(size: (prominent ? 16 : 12) * u, weight: .semibold))
                .frame(width: (prominent ? 44 : 32) * u, height: (prominent ? 44 : 32) * u)
        }
        .buttonStyle(OButtonStyle(prominent: prominent))
        .clipShape(Circle())
        .accessibilityLabel(label)
        .disabled(model.home.nowPlaying.map { !model.home.canControl($0.id) } ?? true)
    }
}

// MARK: - AI usage

#if FLIGHTDAY_HOUSE
public struct UsageTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init() {}

    public var body: some View {
        Tile("Plan limits") {
            if let g = model.usage?.generated { Text(Fmt.ago(g)).ofont(.eyebrow).foregroundStyle(Date.now.timeIntervalSince(g) > 900 ? t.yel : t.mut) }
            if model.usage?.mock == true { Chip("sample data", color: t.org) }
        } content: {
            if let report = model.usage, !report.allHosts.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10 * u) {
                        ForEach(report.allHosts) { host in
                            Text(host.host.uppercased()).ofont(.eyebrow, .medium).tracking(1.5 * u).foregroundStyle(t.mut)
                            ForEach(host.providers) { p in UsageProviderRow(p) }
                            let running = (host.threads ?? []).filter { $0.status == "running" }
                            if !running.isEmpty {
                                ForEach(running.prefix(4)) { th in
                                    HStack(spacing: 6 * u) {
                                        Circle().fill(t.grn).frame(width: 6 * u, height: 6 * u)
                                        Text(th.title).ofont(.chip).foregroundStyle(t.fg).lineLimit(1)
                                        Spacer()
                                        if let d = th.durationS { Text("\(d / 60)m").ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut) }
                                    }
                                }
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            } else {
                Standby("gauge.with.dots.needle.33percent", "No usage report yet", model.usageError ?? "")
            }
        }
    }
}
#else
public struct UsageTile: View { public init() {}
    public var body: some View { EmptyView() }
}
#endif

#if FLIGHTDAY_HOUSE
public struct UsageProviderRow: View {
    let p: UsageProvider
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init(_ p: UsageProvider) { self.p = p }
    public var body: some View {
        VStack(alignment: .leading, spacing: 4 * u) {
            HStack {
                Text(p.label ?? p.id.capitalized).ofont(.secondary, .bold).foregroundStyle(t.fg2)
                if p.limits?.limitHit == true { Chip("limit hit", color: t.red, dot: true) }
                if p.limits?.estimated == true { Text("est.").ofont(.eyebrow).foregroundStyle(t.mut) }
                Spacer()
                Text("\(Fmt.tokens(p.tokensToday)) tok · $\(String(format: "%.2f", p.costToday))").ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.fg)
            }
            if let w = p.limits?.fiveHour { window("5h", w) }
            if let w = p.limits?.weekly { window("wk", w) }
        }
        .accessibilityElement(children: .combine)
    }
    private func window(_ label: String, _ w: UsageWindow) -> some View {
        HStack(spacing: 7 * u) {
            Text(label).ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut).frame(width: 18 * u, alignment: .leading)
            Meter(w.usedPct / 100)
            Text("\(Int(w.usedPct))%").ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.fg).frame(width: 34 * u, alignment: .trailing)
            if let r = w.resets, r > .now { Text("↻ \(Countdown.compact(to: r))").ofont(.eyebrow).foregroundStyle(t.mut).frame(width: 52 * u, alignment: .trailing) }
        }
    }
}
#else
public struct UsageProviderRow: View { public init() {}
    public var body: some View { EmptyView() }
}
#endif

// MARK: - Cameras

public struct CamerasTile: View {
    @State private var selectedCamera: HAEntity?
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var onOpen: ((HAEntity) -> Void)?
    public init(onOpen: ((HAEntity) -> Void)? = nil) { self.onOpen = onOpen }

    public var body: some View {
        let home = model.home
        Tile("Cameras") {
            if home.status.isConnected { Text("\(home.cameras.count) online").ofont(.eyebrow).foregroundStyle(t.mut) }
        } content: {
            if RolesStore.current.roles.cameras.isEmpty {
                AddIntegrationOffer("Add cameras")
            } else if !home.status.isConnected {
                HomeStandby(symbol: "video", what: "Cameras")
            } else if home.cameras.isEmpty {
                Standby("video", "Waiting for cameras")
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220 * u), spacing: 8 * u)], spacing: 8 * u) {
                    ForEach(home.cameras) { cam in
                        Button { if let onOpen { onOpen(cam) } else { selectedCamera = cam } } label: { LastEventCamera(cam) }.buttonStyle(.plain)
                    }
                }
            }
        }
        .sheet(item: $selectedCamera) { camera in CameraLivePreview(camera) }
    }
}

/// Camera still, refreshed every few seconds through the authenticated proxy.
public struct CameraSnapshot: View {
    let camera: HAEntity
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    @State private var frame: DecodedImage?
    public init(camera: HAEntity) { self.camera = camera }
    public var body: some View {
        ZStack(alignment: .bottomLeading) {
            t.bg3
            if let frame { Image(decorative: frame.cg, scale: 1).resizable().aspectRatio(contentMode: .fill) }
            else { Image(systemName: "video").font(.system(size: 22 * u)).foregroundStyle(t.dim).frame(maxWidth: .infinity, maxHeight: .infinity) }
            Text(camera.name).ofont(.eyebrow, .semibold).foregroundStyle(.white).padding(.horizontal, 7 * u).padding(.vertical, 3 * u)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5 * u)).padding(6 * u)
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8 * min(u, 1.6), style: .continuous))
        .task(id: camera.entityID) {
            while !Task.isCancelled {
                if let client = model.home.client, let data = try? await client.cameraSnapshot(camera.entityID), let img = ImageLoader.decode(data, maxPixel: 960) { frame = img }
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .accessibilityLabel("Camera \(camera.name)")
    }
}

// MARK: - Media rooms

public struct MediaRoomsTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init() {}
    public var body: some View {
        let home = model.home
        Tile("Rooms") {
            if home.status.isConnected { Text("\(home.mediaPlayers.count) active").ofont(.eyebrow).foregroundStyle(t.mut) }
        } content: {
            if !home.status.isConnected {
                HomeStandby(symbol: "hifispeaker.2", what: "Sonos & TVs")
            } else if home.mediaPlayers.isEmpty {
                Standby("hifispeaker.2", "All quiet")
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(home.mediaPlayers) { p in
                            let np = home.nowPlaying(for: p)
                            HStack(spacing: 10 * u) {
                                Image(systemName: p.entityID.contains("tv") ? "tv" : "hifispeaker").font(.system(size: 14 * u)).foregroundStyle(np.isPlaying ? t.grn : t.mut).frame(width: 22 * u)
                                VStack(alignment: .leading, spacing: 1 * u) {
                                    Text(p.name).ofont(.secondary, .semibold).foregroundStyle(t.fg2).lineLimit(2).multilineTextAlignment(.leading)
                                    Text(home.canControl(p.entityID) ? (np.isPlaying ? np.title : p.state) : home.controlExplanation(p.entityID)).ofont(.eyebrow).foregroundStyle(t.mut).lineLimit(1)
                                }
                                Spacer()
                                Button { Task { await home.media(p.entityID, "media_play_pause") } } label: {
                                    Image(systemName: np.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 12 * u)).frame(width: 30 * u, height: 30 * u)
                                }
                                .buttonStyle(OButtonStyle()).clipShape(Circle())
                                .disabled(!home.canControl(p.entityID))
                                .accessibilityLabel(np.isPlaying ? "Pause \(p.name)" : "Play \(p.name)")
                            }
                            .padding(.vertical, 6 * u)
                        }
                    }
                }.scrollIndicators(.hidden)
            }
        }
    }
}

// MARK: - Integrations (the one place that lists what is and is not connected)

public struct IntegrationsTile: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init() {}
    public var body: some View {
        Tile("Integrations") {
            Button { router.sheet = .settings } label: { Label("Settings", systemImage: "gearshape").ofont(.chip, .semibold).labelStyle(.titleAndIcon).padding(.horizontal, 9 * u).padding(.vertical, 5 * u) }
                .buttonStyle(OButtonStyle()).clipShape(Capsule())
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                line("Home Assistant", model.home.status == .notConfigured ? "Add Home Assistant" : model.home.status.label, model.home.status.isConnected)
                Hairline()
                line("Calendar", agendaLabel, model.agenda.source == .eventKit || model.agenda.source == .homeAssistant)
                Hairline()
                line("Launch Library", model.space.ageText("launches") ?? "waiting", model.space.stale["launches"] == false)
                Hairline()
                line("Weather", (model.weather ?? model.home.weather)?.source ?? "needs home location", (model.weather ?? model.home.weather) != nil)
                Hairline()
                if !model.config.usageURL.isEmpty {
                    line("AI usage", model.usage != nil ? "connected" : "not connected", model.usage != nil)
                    Hairline()
                }
                line("wallhub", hubLabel, model.wallhub == .connected)
                Spacer(minLength: 0)
            }
        }
    }
    private var agendaLabel: String {
        switch model.agenda.source {
        case .eventKit: "device calendar"
        case .phone: "from iPhone"
        case .homeAssistant: "Home Assistant"
        case .needsPermission: "not connected"
        case .denied: "access off"
        case .none: "not connected"
        }
    }
    private var hubLabel: String {
        switch model.wallhub {
        case .notConfigured: "Add Flight Day Hub"
        case .connecting: "connecting…"
        case .connected: "synced"
        case .unreachable: "unreachable"
        }
    }
    private func line(_ name: String, _ value: String, _ ok: Bool) -> some View {
        Button {
            router.settingsField = name == "wallhub" ? "wallhubToken" : "haToken"
            router.sheet = .settings
        } label: {
        HStack(spacing: 8 * u) {
            Capsule().fill(ok ? t.grn : t.dim).frame(width: 3 * u, height: 14 * u)
            Text(name).ofont(.secondary, .medium).foregroundStyle(t.fg2)
            Spacer()
            Text(value).ofont(.chip).foregroundStyle(t.fg).lineLimit(1)
        }
        .padding(.vertical, 8 * u)
        .accessibilityElement(children: .combine)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityHint(ok ? "Connection settings" : "Open the connection field in Settings")
    }
}
