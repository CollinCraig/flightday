#if os(iOS) || os(macOS)
import SwiftUI
import UserNotifications
import FlightDayCore

/// Native, vertically scrollable pages keep AX5 content and the primary action reachable.
public struct FlightDaySetupRoot<Content: View>: View {
    @Environment(AppModel.self) private var app
    @State private var completed = false
    private let content: () -> Content
    private let onCompletion: () -> Void
    public init(onCompletion: @escaping () -> Void = {}, @ViewBuilder content: @escaping () -> Content) { self.content = content; self.onCompletion = onCompletion }
    private var fake: Bool { PlatformSetupPolicy.recorded }
    public var body: some View {
        // Presence of any saved item (including unreadable old formats) suppresses first-run setup.
        // A corrupt/locked existing connection must be recovered, never replaced by this flow.
        if !completed && (!app.isDemo || fake) && (fake || (app.config.ha == nil && Keychain.allowsFirstRun && !UserDefaults.standard.bool(forKey: "flightday.standalone.enabled"))) {
            FlightDayOnboardingView(fake: fake) { completed = true; onCompletion() }
                .environment(app)
        } else { content() }
    }
}

public struct FlightDayOnboardingView: View {
    @Environment(AppModel.self) private var app
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var wideCards: Bool { sizeClass == .regular }
    #else
    private let wideCards = true
    #endif
    @AccessibilityFocusState private var headingFocused: Bool
    @State private var flow: FlightDayOnboarding
    @State private var discovery = OnboardingDiscovery()
    @State private var authentication = OnboardingAuthentication()
    @State private var address = ""
    @State private var networkExplained = false
    @State private var candidate: ConnectionConfig?
    @State private var signedIn = false
    @State private var authenticating = false
    @State private var localPreview = false
    @State private var previewRemaining = 60
    @State private var devicePreview = false
    @State private var expanded: Set<String> = []
    private let fake: Bool
    private let finish: () -> Void
    private var phone: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }
    public init(fake: Bool = false, finish: @escaping () -> Void) {
        self.fake = fake; self.finish = finish
        #if os(iOS)
        let device: FlightDayOnboarding.Device = UIDevice.current.userInterfaceIdiom == .phone ? .phone : .tablet
        #else
        let device: FlightDayOnboarding.Device = .mac
        #endif
        _flow = State(initialValue: FlightDayOnboarding(device: device, defaults: fake ? UserDefaults(suiteName: "flightday.onboarding.fake")! : .standard))
    }
    private func copy(_ key: String) -> String { OnboardingCopy.text(key) }
    private var title: String {
        switch flow.step {
        case .welcome: copy("s1.title")
        case .find: copy("s2.title")
        case .signIn: "Sign in with Home Assistant"
        case .integration: flow.installed ? "Flight Day for Home Assistant ✓" : copy("s4.title")
        case .screen: copy("s5.title")
        case .integrations: copy("s6.title")
        case .wake: copy("s7.title")
        case .done: doneTitle
        }
    }
    public var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let step = FlightDayOnboarding.Step.allCases.firstIndex(of: flow.step), (1...6).contains(step) {
                        Text(ThemeCopy.text("onboarding.progress").replacingOccurrences(of: "{i}", with: String(step + 1)).replacingOccurrences(of: "{n}", with: "8"))
                            .accessibilityLabel("Setup, step \(step + 1) of 8")
                    }
                    Text(title).font(.largeTitle.bold()).accessibilityLabel(title.replacingOccurrences(of: "Solo flight", with: "on this device")).accessibilityAddTraits(.isHeader).accessibilityFocused($headingFocused)
                    page
                    if let error = flow.error { Text(error).foregroundStyle(.primary).accessibilityIdentifier("onboarding-error") }
                    if fake { Text("Test house · recorded messages").font(.caption) }
                }.frame(maxWidth: 800, alignment: .leading).padding(24)
            }
            if flow.busy || authenticating { ProgressView().accessibilityLabel("Connecting to Home Assistant") }
            HStack {
                if flow.step != .welcome { Button("Back") { back() }.accessibilityIdentifier("onboarding-back")
                    #if os(macOS)
                    .keyboardShortcut(.cancelAction)
                    #endif
                }
                Spacer()
                Button(primaryTitle) { Task { await primary() } }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(flow.busy || authenticating).accessibilityIdentifier("onboarding-primary")
                    #if os(macOS)
                    .keyboardShortcut(.defaultAction)
                    #endif
            }.padding(24)
        }
        .background(.background).accessibilityElement(children: .contain).accessibilityIdentifier("onboarding-" + flow.step.rawValue)
        .safeAreaInset(edge: .top, alignment: .trailing) {
            if ProcessInfo.processInfo.arguments.contains("-FDOnboardingTimer") {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    VStack(alignment: .trailing) {
                        Text("G3 · " + flow.step.rawValue + " · \(Int(Date.now.timeIntervalSince(flow.entered))) s")
                        ForEach(flow.elapsed.keys.sorted(), id: \.self) { key in Text("\(key): \(Int(flow.elapsed[key] ?? 0)) s") }
                    }.font(.caption.monospacedDigit()).padding(8).background(.regularMaterial)
                }.allowsHitTesting(false).accessibilityIdentifier("onboarding-timer")
            }
        }
        .sheet(isPresented: $devicePreview) {
            StandaloneAlarmView(at: .now.addingTimeInterval(50), preview: true, isolated: fake) { devicePreview = false }
                #if os(iOS)
                .presentationDetents([.large])
                #endif
        }
        .onChange(of: flow.step) { _, step in headingFocused = true; if step != .find { discovery.stop() } }
        .onDisappear { discovery.stop(); authentication.cancel() }
        .task(id: flow.step) {
            if flow.step == .integration && flow.installed && !ProcessInfo.processInfo.arguments.contains("-FDOnboardingFrame") && ProcessInfo.processInfo.environment["FD_ONBOARDING_FRAME"] == nil {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { flow.continueIntegration() }
            }
            while flow.step == .integration && !flow.installed && !fake {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let candidate, let connection = candidate.ha else { return }
                do {
                    let client = try await FlightDayClients().client(connection)
                    if try await client.info().contract == 3 { await flow.connect(client, clientID: clientID) }
                } catch { flow.report(copy("s4.restarting")) }
            }
        }
        .task {
            if !fake, let data = Keychain.get("flightday.onboarding.pending"),
               let pending = try? JSONDecoder().decode(ConnectionConfig.self, from: data), let connection = pending.ha {
                let resume = flow.step
                let draft = UserDefaults.standard.data(forKey: "flightday.onboarding.draft")
                candidate = pending; address = pending.haURL
                do {
                    let client = try await FlightDayClients.shared.client(connection)
                    await flow.connect(client, clientID: clientID)
                    if flow.error == nil { signedIn = true; flow.restoreDraft(draft); flow.move(resume) }
                } catch { flow.move(.signIn); flow.report(copy("s3a.cancelled")) }
            } else if !fake, !flow.coreOnDevice, ![.welcome, .find, .signIn].contains(flow.step) { flow.move(.signIn) }
            #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            let frame = ProcessInfo.processInfo.environment["FD_ONBOARDING_FRAME"] ?? arguments.firstIndex(of: "-FDOnboardingFrame").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
            if fake, let frame, let step = FlightDayOnboarding.Step(rawValue: frame) {
                await connectFake(); flow.move(step)
            }
            #endif
        }
    }
    @ViewBuilder private var page: some View {
        switch flow.step {
        case .welcome:
            Image(systemName: "airplane.departure").font(.largeTitle).accessibilityHidden(true)
            Text(copy("s1.subtitle"))
            Button(copy("s1.demo")) { app.setDemo(true); finish() }
            Text(copy("s1.requires")).font(.callout)
        case .find:
            if !networkExplained {
                Text(copy("s2.local_network"))
            } else {
                ForEach(discovery.homes) { home in
                    Button { address = home.url.absoluteString; flow.move(.signIn) } label: {
                        VStack(alignment: .leading) { Text(home.name); Text(home.url.absoluteString); Text(home.supported ? home.version : copy("s2.too_old").replacingOccurrences(of: "{version}", with: home.version)) }
                    }.disabled(!home.supported)
                }
                Text(discovery.empty ? copy("s2.none") : copy("s2.searching"))
                if discovery.empty { Text(copy("s2.none_hint")) }
            }
            TextField(copy("s2.manual"), text: $address).textContentType(.URL).accessibilityIdentifier("onboarding-address")
            Button(copy("s2.standalone")) {
                discovery.stop(); candidate = nil
                if !fake, Keychain.allowsFirstRun { Keychain.set(nil, for: "flightday.onboarding.pending") }
                flow.continueWithoutHomeAssistant()
            }
                .accessibilityIdentifier("onboarding-standalone")
            Text(copy("s2.standalone_note"))
        case .signIn:
            Text("Sign in on Home Assistant's own page. Your password stays with Home Assistant.")
            if !address.isEmpty { Text(address) }
            if !signedIn { Text(copy("s3a.cancelled")) }
        case .integration:
            if flow.installed { Text("Flight Day for Home Assistant ✓") }
            else {
                Text(copy("s4.body"))
                if flow.admin {
                    Link("Open in HACS", destination: URL(string: "https://my.home-assistant.io/redirect/hacs_repository/?owner=CollinCraig&repository=flightday-ha&category=integration")!)
                    Text("Restart Home Assistant")
                    Link("Add Flight Day", destination: URL(string: "https://my.home-assistant.io/redirect/config_flow_start/?domain=flightday")!)
                } else { Text(copy("s4.non_admin")) }
                Button(copy("s4.skip")) { flow.skipIntegration() }
            }
        case .screen:
            TextField("Name", text: $flow.screenName).disabled(!flow.admin)
            Picker("Room", selection: Binding(get: { flow.area }, set: { flow.chooseArea($0) })) {
                Text("Other…").tag("")
                ForEach(flow.model["config"]["rooms"].array, id: \.self) { room in Text(room["area"].string ?? "Room").tag(room["area"].string ?? "") }
            }.disabled(!flow.admin)
            Picker("At night", selection: $flow.night) { Text("Dark").tag("dark"); Text("Dim").tag("dim"); Text("Stay on").tag("stay_on") }.disabled(!flow.admin)
            Toggle(copy("s5.wakes"), isOn: $flow.screenAlarm).disabled(!flow.admin)
        case .integrations:
            if !flow.admin { Text("Ask a Home Assistant admin to change this") }
            VStack(alignment: .leading, spacing: 12) {
                Text(copy("s6.core_title")).font(.title2.bold())
                if let speaker = flow.picks["sleep_speaker"]?.string {
                    Text(copy("s6.core_speaker").replacingOccurrences(of: "{speaker}", with: flow.entities.first { $0.entityID == speaker }?.name ?? speaker))
                    Button(copy("s6.use_it")) { flow.changedRoles.insert("sleep_speaker"); flow.modules["launch_alarm"] = true }.disabled(!flow.admin)
                } else { Text(copy("s6.core_screens")) }
            }.padding().frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityIdentifier("onboarding-core-alarm")
            Text(copy("s6.add_more")).font(.title2.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: wideCards ? 300 : 250))], alignment: .leading, spacing: 20) {
                ForEach(integrationIDs.filter(integrationFound), id: \.self) { id in integrationCard(id) }
            }
            if integrationIDs.contains(where: { !integrationFound($0) }) { Text(copy("s6.add_later")) }
            Button("Skip") { Task { await flow.acceptSuggestions(skip: true) } }.accessibilityIdentifier("onboarding-skip-integrations")
        case .wake:
            if !flow.canEditWake { Text("Ask a Home Assistant admin to change this") }
            ForEach(0..<3) { index in
                VStack(alignment: .leading) {
                    Text(["Mon–Fri", "Saturday", "Sunday"][index]).font(.headline)
                    DatePicker("Wake time", selection: Binding(get: { Calendar.current.startOfDay(for: .now).addingTimeInterval(Double(flow.wake[index] * 60)) }, set: { date in let parts = Calendar.current.dateComponents([.hour, .minute], from: date); flow.wake[index] = (parts.hour ?? 7) * 60 + (parts.minute ?? 0) }), displayedComponents: .hourAndMinute)
                        .environment(\.locale, Locale(identifier: "en_US"))
                    Toggle("Alarm, " + ["Monday to Friday", "Saturday", "Sunday"][index], isOn: $flow.alarms[index])
                    Text(copy("s7.bedtime").replacingOccurrences(of: "{time}", with: time((flow.wake[index] + 960) % 1440)))
                }.disabled(!flow.canEditWake)
            }
            if flow.coreOnDevice {
                Button(copy("standalone.calendar")) { if !fake { Task { await app.agenda.requestAccess() } } }
            } else if OnboardingDeviceSchedule.load() != nil && flow.admin {
                Button(copy("standalone.import")) { flow.importDeviceSchedule() }
            }
            if flow.model["config"]["people"].array.count >= 2 {
                Picker(copy("s7.crew"), selection: $flow.crew) {
                    Text(copy("crew.everyone")).tag("everyone")
                    ForEach(flow.model["config"]["people"].array, id: \.self) { person in Text(person["id"].string ?? copy("crew.member")).tag(person["id"].string ?? "") }
                }.disabled(!flow.admin)
                    .accessibilityHint(copy("s7.crew_hint"))
                Text(copy("s7.crew_hint")).font(.subheadline).foregroundStyle(.secondary)
            }
            Text(copy("s7.notify"))
            Button("Allow notifications") { if !fake { Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) } } }
            Button("Later") { Task { await flow.saveWake(skip: true) } }
        case .done:
            if flow.coreOnDevice { SoloFlightLabel() }
            #if os(macOS)
            Label(copy("s8.mac_hint"), systemImage: "arrow.up.to.line").font(.headline)
            #endif
            if phone {
                if !flow.coreOnDevice { Toggle(copy("s8.quiet_phone"), isOn: $flow.quietPhone).disabled(!flow.admin) }
                if flow.quietPhone {
                    Picker(copy("s7.crew"), selection: $flow.quietPerson) {
                        Text("Choose a crew member").tag("")
                        ForEach(flow.model["config"]["people"].array, id: \.self) { person in Text(person["id"].string ?? copy("crew.member")).tag(person["id"].string ?? "") }
                    }
                }
                Text("Add a Lock Screen widget").font(.headline)
            }
            if flow.installed || flow.coreOnDevice {
                Button(copy("s8.preview")) { if flow.coreOnDevice { devicePreview = true } else if flow.bedroomScreen { localPreview = true } else { Task { await flow.preview() } } }
                Text(copy("s8.preview_note"))
                if localPreview {
                    VStack(alignment: .leading) {
                        Text("Launch preview · this screen only · sound off")
                        ProgressView(value: Double(60 - previewRemaining), total: 60)
                        Text("\(previewRemaining) seconds remaining").monospacedDigit()
                        Button("Stop preview") { localPreview = false }
                    }
                    .task {
                        previewRemaining = 60
                        while localPreview && previewRemaining > 0 && !Task.isCancelled {
                            try? await Task.sleep(for: .seconds(1))
                            guard !Task.isCancelled else { return }
                            previewRemaining -= 1
                        }
                        localPreview = false
                    }
                }
            } else { Text(copy("tier1.card")) }
            Text(copy("s8.another")); Text(copy("s8.later"))
        }
    }
    private var integrationIDs: [String] {
        flow.modules.keys.sorted { a, b in
            let aa = roles(a).contains { flow.suggestions["roles"][$0]["ask"].bool == true }
            let bb = roles(b).contains { flow.suggestions["roles"][$0]["ask"].bool == true }
            return aa == bb ? a < b : aa
        }
    }
    private func integrationFound(_ id: String) -> Bool {
        if ["launch_alarm", "goodnight", "space", "countdowns", "morrowdock", "house_check", "builder_desk"].contains(id) { return false }
        return roles(id).contains { role in
            let value = flow.picks[role] ?? .null
            switch value {
            case .null: return false
            case .array(let entries): return entries.contains { $0 != "open_meteo" }
            case .string(let value): return !value.isEmpty && value != "off" && value != "screens"
            default: return false
            }
        }
    }
    private func roles(_ id: String) -> [String] {
        switch id {
        case "launch_alarm": ["sleep_speaker", "wake_lights"]
        case "goodnight": ["sleep_speaker", "goodnight_off"]
        case "comfort_schedule", "smart_comfort": ["thermostat"]
        case "vacuum": ["vacuum", "vacuum_map"]
        case "cameras": ["cameras", "doorbell"]
        case "room_sensors": ["indoor_temperature"]
        case "weather": ["weather"]
        case "ai_brief", "flight_plan": ["ai"]
        default: []
        }
    }
    @ViewBuilder private func integrationCard(_ id: String) -> some View {
        let names = ["launch_alarm": "Launch alarm", "goodnight": "Goodnight", "comfort_schedule": "Comfort schedule", "smart_comfort": "Smart Comfort (Labs)", "room_sensors": "Room readings", "vacuum": "Robot vacuum", "ai_brief": "AI brief", "flight_plan": "Flight Plan", "builder_desk": "Builder desk", "house_check": ThemeCopy.text("integrations.house_check.name") + " · What needs attention at home", "morrowdock": "Continue training"]
        VStack(alignment: .leading, spacing: 12) {
            Toggle(names[id] ?? id.capitalized, isOn: Binding(get: { flow.modules[id]?.bool == true }, set: { flow.modules[id] = .bool($0) })).disabled(!flow.admin)
            HStack {
                Button(copy("s6.use_it")) { flow.modules[id] = true }
                Button(copy("s6.not_now")) { flow.modules[id] = false }
            }.disabled(!flow.admin)
            ForEach(roles(id), id: \.self) { role in
                let suggestion = flow.suggestions["roles"][role]
                let asking = suggestion["ask"].bool == true
                DisclosureGroup(isExpanded: Binding(get: { expanded.contains(role) }, set: { if $0 { expanded.insert(role); flow.changedRoles.insert(role) } else { expanded.remove(role) } })) {
                    ForEach(suggestion["candidates"].array, id: \.self) { candidate in
                        Button { flow.chooseRole(role, candidate["value"]) } label: { Label(candidate["value"].string ?? role, systemImage: flow.picks[role] == candidate["value"] ? "checkmark.circle.fill" : "circle") }
                            .disabled(!flow.admin)
                    }
                    DisclosureGroup("Other…") {
                        ForEach(otherEntities(role), id: \.entityID) { entity in
                            Button(entity.name) { flow.chooseRole(role, .string(entity.entityID)) }.disabled(!flow.admin)
                        }
                    }
                    Button("None") { flow.clearRole(role) }.disabled(!flow.admin)
                } label: {
                    VStack(alignment: .leading) {
                        if asking { Label("Review choice", systemImage: "exclamationmark.circle") }
                        Text(suggestion["candidates"][0]["summary"].string ?? (role == "thermostat" ? copy("s6.none_thermostat") : role.replacingOccurrences(of: "_", with: " ")))
                    }
                }
            }
        }.padding().background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
    }
    private func otherEntities(_ role: String) -> [HAEntity] {
        let domains: [String: Set<String>] = ["sleep_speaker": ["media_player"], "alarm_speaker": ["media_player"], "wake_lights": ["light", "switch"], "thermostat": ["climate"], "vacuum": ["vacuum"], "weather": ["weather"], "ai": ["ai_task"], "doorbell": ["event", "binary_sensor", "camera"]]
        guard let allowed = domains[role] else { return [] }
        return flow.entities.filter { allowed.contains($0.domain) }.sorted { $0.name < $1.name }
    }
    private var doneTitle: String {
        guard flow.savedWake else { return "Done." }
        guard flow.alarms.contains(true) else { return copy("s8.title_off") }
        var calendar = Calendar.current
        if let zone = flow.model["home"]["time_zone"].string.flatMap(TimeZone.init(identifier:)) { calendar.timeZone = zone }
        for offset in 0..<8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: .now) else { continue }
            let weekday = calendar.component(.weekday, from: day)
            let group = weekday == 1 ? 2 : weekday == 7 ? 1 : 0
            guard flow.alarms[group], let at = calendar.date(bySettingHour: flow.wake[group] / 60, minute: flow.wake[group] % 60, second: 0, of: day), at > .now else { continue }
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US"); formatter.timeZone = calendar.timeZone; formatter.dateFormat = "EEE"
            return (flow.coreOnDevice ? ThemeCopy.text("s8.title_standalone") : copy("s8.title")).replacingOccurrences(of: "{day}", with: formatter.string(from: at)).replacingOccurrences(of: "{time}", with: time(flow.wake[group]))
        }
        return "Done."
    }
    private var primaryTitle: String {
        switch flow.step {
        case .welcome: copy("s1.get_started")
        case .find: networkExplained ? "Continue" : "Find Home Assistant"
        case .signIn: "Sign in"
        case .integration: flow.installed ? "Continue" : "I've done this"
        case .screen: "Continue"
        case .integrations: flow.admin ? copy("s6.confirm") : "Continue"
        case .wake: flow.canEditWake ? "Save" : "Continue"
        case .done: "Go to Home"
        }
    }
    private func primary() async {
        switch flow.step {
        case .welcome: flow.move(.find)
        case .find:
            if !networkExplained { networkExplained = true; if !fake { discovery.start() }; return }
            if fake { address = "http://192.0.2.41:8123"; flow.move(.signIn); return }
            guard let url = OnboardingAddress.normalize(address) else { flow.report("Enter a Home Assistant address"); return }
            await discovery.probe(url)
            guard discovery.homes.contains(where: { $0.url == url && $0.supported }) else { flow.report("Couldn't find a compatible Home Assistant at this address"); return }
            address = url.absoluteString; flow.move(.signIn)
        case .signIn:
            if fake { await connectFake(); return }
            guard let url = OnboardingAddress.normalize(address) else { flow.move(.find); return }
            do {
                guard !authenticating else { return }
                authenticating = true; defer { authenticating = false }
                let tokens = try await authentication.signIn(url)
                var config = ConnectionConfig(haURL: url.absoluteString, haToken: tokens.access, wallhubURL: "", haMode: .automatic)
                config.oauthRefreshToken = tokens.refresh
                candidate = config
                guard Keychain.allowsFirstRun, let pending = try? JSONEncoder().encode(config), Keychain.set(pending, for: "flightday.onboarding.pending") else {
                    flow.report("Couldn't keep your sign-in in Keychain. Try again."); return
                }
                let client = try await FlightDayClients.shared.client(config.ha!)
                await flow.connect(client, clientID: clientID); signedIn = flow.metadata != nil
                expanded = Set(flow.suggestions["roles"].object.filter { $0.value["ask"].bool == true }.keys)
            } catch { flow.report(copy("s3a.cancelled")) }
        case .integration: flow.continueIntegration()
        case .screen: await flow.saveScreen()
        case .integrations: await flow.acceptSuggestions(skip: false)
        case .wake:
            if !fake, flow.coreOnDevice, app.config.ha == nil {
                let schedule = OnboardingDeviceSchedule(minutes: flow.wake, enabled: flow.alarms)
                guard schedule.save() else { flow.report("Couldn't save your wake times on this device"); return }
            }
            await flow.saveWake(skip: false)
        case .done:
            if phone && !flow.coreOnDevice { await flow.saveQuietPhone(); if flow.error != nil { return } }
            if fake {
                if flow.coreOnDevice && ProcessInfo.processInfo.arguments.contains("-FDStandaloneCapture") {
                    _ = OnboardingDeviceSchedule(minutes: flow.wake, enabled: flow.alarms).save(defaults: UserDefaults(suiteName: "flightday.standalone.capture")!)
                }
                finish(); return
            }
            if flow.coreOnDevice && candidate == nil {
                UserDefaults.standard.set(true, forKey: "flightday.core.onboarding-notifications")
                guard app.startDeviceCore() else { flow.report("A saved connection already exists. Open Settings to manage it."); return }
                UserDefaults.standard.set(true, forKey: "flightday.standalone.enabled")
                finish(); return
            }
            guard let candidate, Keychain.allowsFirstRun, app.config.ha == nil else { flow.report("A saved connection already exists. Open Settings to manage it."); return }
            guard app.update(config: candidate, onboardingOnlyIfAbsent: true) else { flow.report("Couldn't save the connection in Keychain. Try again."); return }
            if let roles = flow.localRoles { RolesStore.install(LocalRolesSource(config: roles)) }
            Keychain.set(nil, for: "flightday.onboarding.pending")
            UserDefaults.standard.removeObject(forKey: "flightday.onboarding.step")
            UserDefaults.standard.removeObject(forKey: "flightday.onboarding.draft")
            if flow.coreOnDevice, let schedule = OnboardingDeviceSchedule.load() {
                UserDefaults.standard.set(true, forKey: "flightday.core.onboarding-notifications")
                app.home.localAlarm = schedule.alarm()
            }
            UserDefaults.standard.removeObject(forKey: LocalProvider.enabledKey)
            UserDefaults.standard.removeObject(forKey: "flightday.local.pending.open")
            await StandaloneAlarmDelivery.clear()
            app.start()
            finish()
        }
    }
    private var clientID: String {
        let key = "flightday.onboarding.client_id"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString; UserDefaults.standard.set(id, forKey: key); return id
    }
    private func back() {
        authentication.cancel()
        let steps = FlightDayOnboarding.Step.allCases
        if let index = steps.firstIndex(of: flow.step), index > 0 { flow.move(steps[index - 1]) }
    }
    private func time(_ minute: Int) -> String { let h = minute / 60; return String(format: "%d:%02d %@", h % 12 == 0 ? 12 : h % 12, minute % 60, h < 12 ? "AM" : "PM") }
    private func connectFake() async {
        #if DEBUG
        await flow.connect(OnboardingRecordedClient(scenario: ProcessInfo.processInfo.environment["FD_ONBOARDING_SCENARIO"] ?? "first"), clientID: "synthetic-install")
        signedIn = true
        expanded = Set(flow.suggestions["roles"].object.filter { $0.value["ask"].bool == true }.keys)
        #endif
    }
}
#endif
