import SwiftUI
import FlightDayCore

// MARK: - Ambient

/// "Look up!" — the station is on a visible pass over home. A small compass shows where: north is up, the needle points
/// at the station.
public struct LookUpCard: View {
    let look: LookUp
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init(_ look: LookUp) { self.look = look }

    public var body: some View {
        HStack(spacing: 14 * u) {
            Canvas { g, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2), r = min(size.width, size.height) / 2 - 2
                g.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(t.fg.opacity(0.6)), lineWidth: 1)
                for i in 0..<4 {   // N E S W ticks
                    let a = Double(i) * .pi / 2
                    var p = Path()
                    p.move(to: CGPoint(x: c.x + sin(a) * r, y: c.y - cos(a) * r))
                    p.addLine(to: CGPoint(x: c.x + sin(a) * (r - 4 * u), y: c.y - cos(a) * (r - 4 * u)))
                    g.stroke(p, with: .color(t.fg.opacity(0.6)), lineWidth: 1)
                }
                // Needle: longer when the station is low (near the rim), shorter as it climbs overhead.
                let a = look.azimuth * .pi / 180
                let reach = r * (0.35 + 0.6 * (1 - min(90, max(0, look.elevation)) / 90))
                let tip = CGPoint(x: c.x + sin(a) * reach, y: c.y - cos(a) * reach)
                var needle = Path()
                needle.move(to: tip)
                needle.addLine(to: CGPoint(x: c.x + sin(a + 2.6) * r * 0.16, y: c.y - cos(a + 2.6) * r * 0.16))
                needle.addLine(to: CGPoint(x: c.x + sin(a - 2.6) * r * 0.16, y: c.y - cos(a - 2.6) * r * 0.16))
                needle.closeSubpath()
                g.fill(needle, with: .color(t.grn))
                g.fill(Path(ellipseIn: CGRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4)), with: .color(t.fg2))
            }
            .frame(width: 58 * u, height: 58 * u)
            .overlay(alignment: .top) { Text("N").ofont(.eyebrow, .semibold).foregroundStyle(t.fg).offset(y: -11 * u) }
            VStack(alignment: .leading, spacing: 3 * u) {
                Text(look.test ? "LOOK UP · TEST" : "LOOK UP").ofont(.eyebrow, .semibold).tracking(1.1 * u).foregroundStyle(t.grn)
                Text(look.headline).ofont(.title, .semibold).foregroundStyle(t.fg2)
                Text(look.detail()).ofont(.chip, .regular, mono: true).foregroundStyle(t.fg)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16 * u).padding(.vertical, 14 * u)
        .frame(maxWidth: 460 * u, alignment: .leading)
        .background(t.bg4.opacity(0.78), in: RoundedRectangle(cornerRadius: t.radius * min(u, 1.6), style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: t.radius * min(u, 1.6), style: .continuous).strokeBorder(t.grn.opacity(0.4), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Look up. The space station is \(look.rising ? "rising" : "passing") in the \(look.compass), \(Int(look.elevation.rounded())) degrees above the horizon.")
    }
}

// MARK: - Mission priorities (SPEC v1.6.1)

public struct PrioritiesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    @State private var boost = ""
    @State private var demote = ""
    public init() {}

    public var body: some View {
        let space = model.space
        let order = space.prefs.normalizedOrder
        VStack(alignment: .leading, spacing: 12 * u) {
            Text("Mission priorities").ofont(.title, .semibold).foregroundStyle(t.fg2)
            Text("The top tier leads the dashboard, widgets and Live Activity. Inside the US tiers, crewed and flagship flights come first.").ofont(.secondary).foregroundStyle(t.fg)
                .fixedSize(horizontal: false, vertical: true)
            if let name = space.prefs.trackedName {
                HStack {
                    Label("Tracking \(name)", systemImage: "pin.fill").ofont(.secondary, .medium).foregroundStyle(t.fg2).labelStyle(.titleAndIcon)
                    Spacer()
                    Button { space.untrack() } label: { Text("Stop tracking").ofont(.chip, .semibold).padding(.horizontal, 10 * u).padding(.vertical, 5 * u) }.buttonStyle(OButtonStyle())
                }
                .padding(12 * u).tileBackground()
            }
            VStack(spacing: 0) {
                ForEach(Array(order.enumerated()), id: \.element) { i, c in
                    let hidden = space.prefs.hidden.contains(c)
                    HStack(spacing: 10 * u) {
                        Text("\(i + 1)").ofont(.secondary, .semibold, mono: true).foregroundStyle(t.mut).frame(width: 18 * u)
                        VStack(alignment: .leading, spacing: 2 * u) {
                            Text(c.label).ofont(.body, .semibold).foregroundStyle(hidden ? t.mut : t.fg2)
                            Text(c.detail).ofont(.chip).foregroundStyle(t.fg)
                        }
                        Spacer(minLength: 6 * u)
                        move("Move \(c.label) up", "chevron.up", disabled: i == 0) { swap(order, i, i - 1) }
                        move("Move \(c.label) down", "chevron.down", disabled: i == order.count - 1) { swap(order, i, i + 1) }
                        Button { space.setHidden(c, !hidden) } label: {
                            Text(hidden ? "Hidden" : "Shown").ofont(.chip, .semibold).frame(width: 58 * u).padding(.vertical, 6 * u)
                        }
                        .buttonStyle(OButtonStyle(prominent: !hidden))
                        .accessibilityLabel("\(c.label) \(hidden ? "hidden" : "shown")")
                    }
                    .padding(.vertical, 9 * u)
                    if i < order.count - 1 { Hairline() }
                }
            }
            .padding(.horizontal, 14 * u)
            .tileBackground()
            #if !os(watchOS)
            VStack(alignment: .leading, spacing: 0) {
                tweak("Always first", text: $boost, prompt: "rocket lab, spacex:crew")
                Hairline()
                tweak("Always last", text: $demote, prompt: "spacex:starlink")
            }
            .padding(.horizontal, 14 * u)
            .tileBackground()
            Text("Separate rules with commas. A rule matches the provider, vehicle or mission name; join words with a colon when all must match.")
                .ofont(.chip).foregroundStyle(t.mut).fixedSize(horizontal: false, vertical: true)
            #endif
            Spacer(minLength: 0)
        }
        .padding(22 * u)
        .onAppear { boost = space.prefs.boost.joined(separator: ", "); demote = space.prefs.demote.joined(separator: ", ") }
    }

    #if !os(watchOS)
    private func tweak(_ title: String, text: Binding<String>, prompt: String) -> some View {
        HStack(spacing: 12 * u) {
            Text(title).ofont(.secondary, .medium).foregroundStyle(t.fg2).frame(width: 110 * u, alignment: .leading)
            TextField(title, text: text, prompt: Text(prompt).foregroundStyle(t.mut))
                .ofont(.secondary, .regular, mono: true).foregroundStyle(t.fg2).textFieldStyle(.plain).labelsHidden().autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .onSubmit(commitTweaks)
        }
        .padding(.vertical, 10 * u)
    }

    private func commitTweaks() {
        func rules(_ s: String) -> [String] { s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty } }
        var p = model.space.prefs
        p.boost = rules(boost); p.demote = rules(demote); p.updatedAt = .now
        model.space.prefs = p
    }
    #endif

    private func swap(_ order: [ProviderClass], _ a: Int, _ b: Int) {
        var o = order
        o.swapAt(a, b)
        model.space.setOrder(o)
    }

    private func move(_ label: String, _ symbol: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 12 * u, weight: .semibold)).frame(width: 32 * u, height: 30 * u) }
            .buttonStyle(OButtonStyle()).disabled(disabled).accessibilityLabel(label)
    }
}

// MARK: - Settings

#if !os(watchOS)
public struct SettingsView: View {
    var onDone: (() -> Void)?
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    @State private var draft = ConnectionConfig()
    @State private var lat = ""
    @State private var lon = ""
    @State private var testResult: String?
    @State private var testOK = false
    @State private var testing = false
    @State private var saved: String?
    @State private var showingIntegrations = false
    @State private var showingMissionLog = false
    @FocusState private var connectionFocus: String?

    public init(onDone: (() -> Void)? = nil) { self.onDone = onDone }

    public var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 18 * u) {
                HStack {
                    Text("Settings").ofont(.title, .semibold).foregroundStyle(t.fg2)
                    Spacer()
                    if let onDone { Button(action: onDone) { Text("Done").ofont(.secondary, .semibold).obuttonLabel(u) }.buttonStyle(OButtonStyle()) }
                }
                section("Demo house", note: "Sample data. Your saved connection stays in the Keychain.") {
                    Button(model.isDemo ? "Leave demo" : "Try the demo house") {
                        model.setDemo(!model.isDemo)
                        draft = model.config
                    }.buttonStyle(OButtonStyle()).accessibilityIdentifier("demo-house-toggle")
                    if model.isDemo {
                        Picker("Scene", selection: Binding(get: { DemoHouse.selection.scenario }, set: { scene in
                            let selection = DemoHouse.selection
                            model.setDemo(true, selection: .init(scenario: scene, now: selection.now, space: selection.space))
                        })) {
                            ForEach(DemoHouse.Scenario.allCases, id: \.rawValue) { scene in Text(scene.rawValue.replacingOccurrences(of: "-", with: " ").capitalized).tag(scene) }
                        }.accessibilityIdentifier("demo-house-scene")
                        Button("Preview the launch alarm · 60 seconds") {
                            Task { _ = try? await model.home.client?.action("test_alarm", data: ["seconds": 60, "screens": [.string(model.home.clientInfo?.screenID ?? "")]]) }
                        }.buttonStyle(OButtonStyle()).disabled(!model.home.status.isConnected)
                        DemoExtensionsSettings()
                    }
                }
                section("About", note: nil) {
                    WallpaperAcknowledgements()
                    Button("What's new") { showingMissionLog = true }.buttonStyle(OButtonStyle(padded: true))
                        .accessibilityIdentifier("whats-new")
                }.sheet(isPresented: $showingMissionLog) {
                    VStack { Button("Done") { showingMissionLog = false }; MissionLogView() }
                }
                section("Sounds", note: nil) { NoticeSoundSettings() }
                #if os(iOS) || os(macOS) || os(tvOS)
                if WallpaperFeature.available {
                    section("Storage", note: nil) { WallpaperVideoStorage() }
                }
                #endif
                if model.config.ha == nil && UserDefaults.standard.bool(forKey: "flightday.standalone.enabled") {
                    section("Connection", note: nil) { SoloFlightLabel() }
                }
                section("Home Assistant", note: "Stored in the Keychain and shared with your other devices through iCloud Keychain.") {
                    field("Address", text: $draft.haURL, prompt: ConnectionConfig.defaultHAURL)
                    Hairline()
                    secure("Access token", text: $draft.haToken)
                    Hairline()
                    HStack(spacing: 10 * u) {
                        Button { Task { await test() } } label: { Text(testing ? "Testing…" : "Test connection").ofont(.secondary, .semibold).obuttonLabel(u) }
                            .buttonStyle(OButtonStyle()).disabled(testing)
                        if let testResult { Text(testResult).ofont(.chip).foregroundStyle(testOK ? t.grn : t.org).fixedSize(horizontal: false, vertical: true) }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 9 * u)
                }
                .id("haToken")
                #if os(tvOS)
                Text("Your iPhone shows a keyboard — paste the token there.").ofont(.secondary).foregroundStyle(t.mut)
                #endif
                section("Home location", note: model.haHome != nil && lat.isEmpty ? "Using the location set in Home Assistant." : "Optional — leave empty to use Home Assistant's location.") {
                    field("Latitude", text: $lat, prompt: "from Home Assistant")
                    Hairline()
                    field("Longitude", text: $lon, prompt: "from Home Assistant")
                }
                section("Feeds", note: nil) {
                    field("AI usage report", text: $draft.usageURL, prompt: "https://…/usage.json")
                    Hairline()
                    field("wallhub address", text: $draft.wallhubURL, prompt: "http://…:8787")
                    Hairline()
                    secure("wallhub preferences token", text: $draft.wallhubToken)
                    Hairline()
                    field("NASA API key", text: $draft.nasaKey, prompt: "optional")
                }
                section("Screens", note: !model.hubStoresScreens ? "Saved on this device — wallhub is not reachable." : model.config.wallhubToken.isEmpty ? "Saved on this device. Add the wallhub preferences token below to change other screens." : (model.lastHubError ?? "Changes reach every screen through wallhub as you make them.")) {
                    ScreenControls()
                }
                section(OnboardingCopy.text("crew.title"), note: nil) { CrewSettings() }
                section("Integrations", note: "Optional additions for your home.") {
                    Button("Manage integrations") { showingIntegrations = true }.buttonStyle(OButtonStyle(padded: true)).accessibilityIdentifier("open-integrations")
                    OptionalIntegrationOffers()
                }.sheet(isPresented: $showingIntegrations) { IntegrationSettings() }
                if RolesStore.current.roles.thermostat != nil {
                    section("Schedule & comfort", note: "Bedtime is a target. Active comfort temperature changes may adjust the thermostat now.") {
                        ScheduleEntry()
                        ClimatePreferencesView().padding(.vertical, 10).id("comfortSettings")
                        if RolesStore.current.modules.smart_comfort { SmartComfortSettings() }
                    }
                }
                if RolesStore.current.modules.house_check {
                    section(ThemeCopy.text("integrations.house_check.name"), note: "What needs attention at home", accessibilityTitle: "House check") { HouseCheckSettings().id("houseCheckSettings") }
                }
                section("Display", note: "House time format is shared. The override applies only to this device.") {
                    ClockSettingsView().id("clockSettings")
                }
                section("Sleep log", note: "Each crew member chooses this on their own device. Without Apple Health, nights come from Goodnight and wake times.") {
                    SleepSettings()
                }
                section("Missions", note: nil) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2 * u) {
                            Text("Tracked mission").ofont(.secondary, .medium).foregroundStyle(t.fg2)
                            Text(model.space.prefs.trackedName ?? "None — the dashboard picks by priority").ofont(.chip).foregroundStyle(t.fg)
                        }
                        Spacer()
                        if model.space.prefs.trackedLaunchID != nil {
                            Button { model.space.untrack() } label: { Text("Stop tracking").ofont(.secondary, .semibold).obuttonLabel(u) }.buttonStyle(OButtonStyle())
                        }
                    }
                    .padding(.vertical, 9 * u)
                    Hairline()
                    HStack {
                        Text("Launch priorities").ofont(.secondary, .medium).foregroundStyle(t.fg2)
                        Spacer()
                        Button { router.sheet = .priorities } label: { Text("Edit").ofont(.secondary, .semibold).obuttonLabel(u) }.buttonStyle(OButtonStyle())
                    }
                    .padding(.vertical, 9 * u)
                }
                HStack(spacing: 10 * u) {
                    Button(action: save) { Text("Save").ofont(.body, .semibold).padding(.horizontal, 22 * u).padding(.vertical, 9 * u) }.buttonStyle(OButtonStyle(prominent: true))
                    if let saved { Text(saved).ofont(.chip).foregroundStyle(t.fg) }
                }
            }
            .padding(22 * u)
            .frame(maxWidth: 640 * u, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(t.bg4.ignoresSafeArea())
        .onAppear {
            draft = model.config
            lat = draft.homeLatitude.map { String($0) } ?? ""
            lon = draft.homeLongitude.map { String($0) } ?? ""
        }
        .task(id: router.settingsField) {
            guard let field = router.settingsField else { return }
            try? await Task.sleep(for: .milliseconds(250))
            proxy.scrollTo(field, anchor: .center)
            connectionFocus = field
        }
        }
        .safeAreaInset(edge: .top) { AgentApplicationBanner() }
    }

    private func section<C: View>(_ title: String, note: String?, accessibilityTitle: String? = nil, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7 * u) {
            TileTitle(title).accessibilityLabel(accessibilityTitle ?? title)
            VStack(alignment: .leading, spacing: 0) { content() }.padding(.horizontal, 14 * u).tileBackground()
            if let note { Text(note).ofont(.chip).foregroundStyle(t.mut).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func field(_ label: String, text: Binding<String>, prompt: String) -> some View {
        HStack(spacing: 12 * u) {
            Text(label).ofont(.secondary, .medium).foregroundStyle(t.fg2).frame(width: 150 * u, alignment: .leading)
            TextField(label, text: text, prompt: Text(prompt).foregroundStyle(t.mut))
                .ofont(.secondary, .regular, mono: true).foregroundStyle(t.fg2).textFieldStyle(.plain)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never).keyboardType(.URL)
                #endif
                .labelsHidden()
        }
        .padding(.vertical, 10 * u)
    }

    private func secure(_ label: String, text: Binding<String>) -> some View {
        HStack(spacing: 12 * u) {
            Text(label).ofont(.secondary, .medium).foregroundStyle(t.fg2).frame(width: 150 * u, alignment: .leading)
            SecureField(label, text: text, prompt: Text(text.wrappedValue.isEmpty ? "not set" : "").foregroundStyle(t.mut))
                .ofont(.secondary, .regular, mono: true).foregroundStyle(t.fg2).textFieldStyle(.plain).labelsHidden()
                .focused($connectionFocus, equals: label == "Access token" ? "haToken" : "wallhubToken")
                .id(label == "Access token" ? "haTokenField" : "wallhubToken")
                .autocorrectionDisabled()
                #if os(iOS) || os(tvOS)
                .textInputAutocapitalization(.never)
                #endif
        }
        .padding(.vertical, 10 * u)
    }

    private func merged() -> ConnectionConfig {
        var c = draft
        c.homeLatitude = Double(lat.trimmingCharacters(in: .whitespaces))
        c.homeLongitude = Double(lon.trimmingCharacters(in: .whitespaces))
        if c.homeLatitude == nil || c.homeLongitude == nil { c.homeLatitude = nil; c.homeLongitude = nil }
        return c
    }

    private func save() {
        let ok = model.update(config: merged())
        saved = ok ? "Saved to the Keychain." : "The Keychain refused the save — settings apply until the app quits."
    }

    private func test() async {
        testing = true
        defer { testing = false }
        let c = merged()
        guard let url = URL(string: c.haURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))), url.host != nil else { testOK = false; testResult = "That address is not valid."; return }
        guard let conn = c.ha else {
            let up = await HAClient.probe(baseURL: url)
            testOK = false
            testResult = up ? "Reachable — add an access token." : "Nothing answered at that address."
            return
        }
        do { let name = try await HAClient(conn).ping(); testOK = true; testResult = "Connected to \(name)." }
        catch { testOK = false; testResult = error.localizedDescription }
    }
}
#endif
