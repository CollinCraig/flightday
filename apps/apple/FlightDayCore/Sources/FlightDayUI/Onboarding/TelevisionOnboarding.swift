#if os(tvOS)
import SwiftUI
import CoreImage.CIFilterBuiltins
import FlightDayCore

/// Siri Remote presentation of the shared onboarding flow. Pairing never acquires an admin session.
public struct TelevisionOnboardingView: View {
    @Environment(AppModel.self) private var app
    @State private var flow: FlightDayOnboarding
    @State private var discovery = OnboardingDiscovery()
    @State private var pairing: TelevisionPairingSession
    @State private var address = ""
    @State private var networkExplained = false
    @State private var handoff: Bool
    @State private var candidate: ConnectionConfig?
    @State private var accepting = false
    @State private var preview = false
    @FocusState private var focused: String?
    private let initialRecovery: ScreenRecovery?
    private let fake: Bool
    private let finish: () -> Void
    public init(handoff: Bool, recovery: ScreenRecovery? = nil, fake: Bool = false, finish: @escaping () -> Void) {
        self.fake = fake; self.finish = finish; initialRecovery = recovery
        _handoff = State(initialValue: handoff)
        _flow = State(initialValue: FlightDayOnboarding(device: .tv, defaults: fake ? UserDefaults(suiteName: "flightday.onboarding.tv.capture")! : .standard))
        #if DEBUG
        if fake {
            let recording = OnboardingRecordedPairing(crowded: ProcessInfo.processInfo.environment["FD_ONBOARDING_SCENARIO"] == "crowded", screenCount: ProcessInfo.processInfo.environment["FD_ONBOARDING_SCENARIO"] == "too_many_screens" ? 32 : 0)
            _recordedPairing = State(initialValue: recording)
            _pairing = State(initialValue: TelevisionPairingSession { base in
                FlightDayPairing(base: base, responseFetch: { try await recording.response($0) })
            })
        } else { _pairing = State(initialValue: TelevisionPairingSession()) }
        #else
        _pairing = State(initialValue: TelevisionPairingSession())
        #endif
    }
    private func copy(_ key: String) -> String { OnboardingCopy.text(key) }
    private var nightWelcome: Bool { let h = Calendar.current.component(.hour, from: .now); return flow.step == .welcome && (h >= 21 || h < 6) }
    private var title: String {
        switch flow.step {
        case .welcome: copy("s1.title")
        case .find: handoff ? "Use the setup from your iPhone" : copy("s2.title")
        case .signIn: (flow.screenRecovery ?? initialRecovery) == .repairNeeded ? copy("s3b.repair") : copy("s3b.title")
        case .screen: copy("s5.tv_title")
        case .integration, .integrations: "Finish setting up the house on your phone"
        case .wake: copy("s7.title")
        case .done: "Done."
        }
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if let step = FlightDayOnboarding.Step.allCases.firstIndex(of: flow.step), (1...6).contains(step) {
                Text(ThemeCopy.format("onboarding.progress", ["i": String(step + 1), "n": "8"]))
                    .accessibilityLabel("Setup, step \(step + 1) of 8")
            }
            Text(title).font(.system(size: 48, weight: .bold)).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    page
                    if let error = flow.error {
                        Text(error).font(.body).accessibilityIdentifier("onboarding-error")
                        if let candidate { Button("Try connecting again") { Task { await accept(candidate) } } }
                    }
                    if fake { Text("Test house · recorded messages").font(.caption) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
            HStack(spacing: 32) {
                if flow.step != .welcome { Button("Back", action: back).accessibilityIdentifier("onboarding-back") }
                Spacer()
                if flow.busy || accepting { ProgressView() }
                if flow.step != .signIn && !flow.waitingForHouseSetup {
                    Button(primaryTitle) { Task { await primary() } }.focused($focused, equals: "primary")
                        .disabled(flow.busy || accepting).accessibilityIdentifier("onboarding-primary")
                }
            }.padding(.horizontal, 16)
        }
        .padding(.horizontal, 70).padding(.vertical, 44)
        .background(Color(hex: "0b0d14").ignoresSafeArea())
        .foregroundStyle(nightWelcome ? Color(hex: "777f98") : Color(hex: "c6d1ec"))
        .preferredColorScheme(.dark)
        .buttonStyle(TelevisionSetupButtonStyle(dim: nightWelcome))
        .accessibilityIdentifier("onboarding-" + flow.step.rawValue)
        .defaultFocus($focused, flow.step == .signIn ? "other" : "primary")
        .onExitCommand(perform: back)
        .onChange(of: flow.step) { _, step in
            focused = step == .signIn ? "other" : "primary"
            if step != .find { discovery.stop() }
        }
        .onDisappear { discovery.stop(); Task { await pairing.cancel() } }
        .task(id: flow.step) {
            if flow.step == .signIn {
                while !Task.isCancelled && flow.step == .signIn {
                    await pairing.tick()
                    if pairing.state == .approved, let connection = pairing.connection {
                        await accept(ConnectionConfig(haURL: connection.baseURL.absoluteString, haToken: connection.token, wallhubURL: "", haMode: .v3, pairedScreen: true))
                        return
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            } else if flow.waitingForHouseSetup {
                while !Task.isCancelled && flow.waitingForHouseSetup {
                    try? await Task.sleep(for: .seconds(3))
                    if !Task.isCancelled { await flow.refreshHouseSetup() }
                }
            }
        }
        .task { await resume() }
        .task(id: flow.screenRecovery) {
            guard let reason = flow.screenRecovery else { return }
            handoff = false
            if address.isEmpty { address = TelevisionConnectionStore.recoveryURL ?? app.config.haURL }
            if !fake {
                TelevisionConnectionStore.beginRecovery(reason, baseURL: address)
                app.suspendPairedScreen()
            }
            candidate = nil
            await pairing.cancel()
            if reason == .repairNeeded { await beginPairing() }
        }
        .fullScreenCover(isPresented: $preview) {
            StandaloneAlarmView(at: .now.addingTimeInterval(50), preview: true, isolated: fake) { preview = false }
        }
    }
    @ViewBuilder private var page: some View {
        switch flow.step {
        case .welcome:
            Image(systemName: "airplane.departure").font(.system(size: 64)).accessibilityHidden(true)
            Text(copy("s1.subtitle")).font(.title2)
            Text(copy("s1.requires"))
            Text(copy("s1.tv_hint")).font(.callout)
            Button(copy("s1.demo")) { app.setDemo(true); finish() }
                .accessibilityIdentifier("onboarding-demo")
        case .find:
            if handoff {
                Text("Continue as Home").font(.title2)
                Text("This TV uses your iPhone's Home Assistant connection. Choose its room next.")
                Button("Find another Home Assistant") { handoff = false }
            } else {
                Text(copy("s2.local_network"))
                ForEach(discovery.homes) { home in
                    Button { address = home.url.absoluteString; Task { await beginPairing() } } label: {
                        VStack(alignment: .leading) { Text(home.name); Text(home.supported ? home.url.absoluteString : copy("s2.too_old").replacingOccurrences(of: "{version}", with: home.version)).font(.caption) }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    }.disabled(!home.supported)
                }
                if networkExplained { Text(discovery.empty ? copy("s2.none") : copy("s2.searching")) }
                if discovery.empty { Text(copy("s2.none_hint")) }
                TextField(copy("s2.manual"), text: $address).textContentType(.URL).accessibilityIdentifier("onboarding-address")
                Button(copy("s2.standalone")) { flow.continueWithoutHomeAssistant() }.accessibilityIdentifier("onboarding-standalone")
                Text("Alarm, weather and Space on this TV. Connect Home Assistant any time.")
            }
        case .signIn: pairingPage
        case .screen:
            TextField("Name", text: $flow.screenName).disabled(!flow.admin)
            Picker("Room", selection: Binding(get: { flow.area }, set: { flow.chooseArea($0) })) {
                Text("Other…").tag("")
                ForEach(flow.model["config"]["rooms"].array, id: \.self) { room in Text(roomName(room["area"].string ?? "")).tag(room["area"].string ?? "") }
            }.disabled(!flow.admin)
            if !flow.admin { Text("Your phone chose this room. An admin can change it in Home Assistant.").font(.callout) }
            Picker("At night", selection: $flow.night) { Text("Dark").tag("dark"); Text("Dim").tag("dim"); Text("Stay on").tag("stay_on") }
                .disabled(flow.metadata?.readOnly != false)
            Toggle(copy("s5.wakes"), isOn: $flow.screenAlarm).disabled(flow.metadata?.readOnly != false)
        case .integration, .integrations:
            Text(copy("s3b.setup_hint")).font(.title2)
            Text("Waiting for the admin to finish. This TV stays a screen account.")
            if let url = pairing.approvalURL ?? OnboardingAddress.normalize(address)?.appendingPathComponent("flightday/") {
                TelevisionSetupQR(url: url, label: "Scan with your phone to finish house setup")
                Text(url.absoluteString).font(.callout)
            }
            if fake {
                Button("Finish setup on test phone") {
                    #if DEBUG
                    Task { await recordedClient?.finishHouseSetup(); await flow.refreshHouseSetup() }
                    #endif
                }.accessibilityIdentifier("onboarding-fake-admin-done")
            }
        case .wake:
            Text(copy("s6.core_screens"))
            ForEach(0..<3) { index in
                HStack(spacing: 28) {
                    Text(["Mon–Fri", "Saturday", "Sunday"][index]).frame(width: 180, alignment: .leading)
                    Button("−15 min") { flow.wake[index] = (flow.wake[index] + 1425) % 1440 }
                    Text(ClockPreferences.parts(hour: flow.wake[index] / 60, minute: flow.wake[index] % 60).text).monospacedDigit().frame(width: 200)
                    Button("+15 min") { flow.wake[index] = (flow.wake[index] + 15) % 1440 }
                    Toggle("Alarm", isOn: $flow.alarms[index])
                }
                Text(copy("s7.bedtime").replacingOccurrences(of: "{time}", with: ClockPreferences.parts(hour: ((flow.wake[index] + 960) % 1440) / 60, minute: flow.wake[index] % 60).text)).font(.callout)
            }
            Text("This TV rings while Flight Day is open.")
        case .done:
            if flow.coreOnDevice { SoloFlightLabel() }
            Button(copy("s8.preview")) {
                if flow.bedroomScreen || flow.coreOnDevice { preview = true }
                else { Task { await flow.preview() } }
            }
            Text(copy("s8.preview_note"))
            Text(copy("s8.another")); Text(copy("s8.later"))
        }
    }
    @ViewBuilder private var pairingPage: some View {
        if let code = pairing.code {
            HStack(spacing: 60) {
                VStack(alignment: .leading, spacing: 24) {
                    Text(code.display).font(.system(size: 72, weight: .bold, design: .monospaced)).accessibilityIdentifier("onboarding-pair-code")
                    Text(copy("s3b.body").replacingOccurrences(of: "{name}", with: flow.screenName))
                    Text(copy("s3b.body2"))
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = max(0, Int(code.expires.timeIntervalSince(context.date)))
                        Text(copy("s3b.expires").replacingOccurrences(of: "{m}", with: String(remaining / 60)).replacingOccurrences(of: "{ss}", with: String(format: "%02d", remaining % 60))).monospacedDigit()
                    }
                    if pairing.renewed { Text(copy("s3b.new_code")) }
                }
                TelevisionSetupQR(url: code.approvalURL)
            }
        } else {
            switch pairing.state {
            case .backoff:
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("Other screens are pairing · trying again in \(pairing.retrySeconds(now: context.date)) s").monospacedDigit().accessibilityIdentifier("onboarding-pair-backoff")
                }
            case .denied: Text("Pairing wasn't approved. Ask an admin to try again.")
            case .notLocal: Text(copy("s3b.not_local"))
            case .tooManyScreens: Text(copy("s3b.too_many_screens")).accessibilityIdentifier("onboarding-screen-limit")
            case .unavailable:
                Text(copy("s4.title")); Text("Set it up from your phone or computer")
                TelevisionSetupQR(url: URL(string: "https://flightday.app/install")!)
            case .failed: Text("Couldn't pair this screen. Check the address and try again.")
            default: ProgressView()
            }
            if [.denied, .notLocal, .unavailable, .failed].contains(pairing.state) {
                Button("Try again") { Task { await beginPairing() } }
            }
        }
        #if DEBUG
        if fake && pairing.state == .waiting {
            Button("Approve on test phone") { Task { await recordedPairing?.approve() } }.accessibilityIdentifier("onboarding-fake-approve")
        }
        #endif
        Button(copy("s3b.other")) { back() }.focused($focused, equals: "other")
            .accessibilityIdentifier("onboarding-other-ways")
        Text("Change the address, or continue without Home Assistant.").font(.callout)
    }
    private func roomName(_ area: String) -> String {
        flow.model["rooms"][area]["name"].string ?? area.replacingOccurrences(of: "_", with: " ").capitalized
    }
    private var primaryTitle: String {
        switch flow.step {
        case .welcome: copy("s1.get_started")
        case .find: handoff ? "Continue as Home" : networkExplained ? "Pair this screen" : "Find Home Assistant"
        case .done: "Go to Home"
        case .wake: "Save"
        default: "Continue"
        }
    }
    private func primary() async {
        switch flow.step {
        case .welcome: flow.move(candidate == nil ? .find : .screen)
        case .find:
            if handoff {
                if fake { await connectRecording("handoff") }
                else { await accept(app.config) }
            } else if !networkExplained {
                networkExplained = true; if !fake { discovery.start() }
            } else { await beginPairing() }
        case .screen: await flow.saveScreen()
        case .wake:
            await flow.saveWake(skip: false)
            if !fake && flow.error == nil, !OnboardingDeviceSchedule(minutes: flow.wake, enabled: flow.alarms).save() { flow.report("Couldn't save your wake times on this TV") }
        case .done:
            if fake { app.setDemo(true); finish(); return }
            if flow.coreOnDevice {
                guard app.startDeviceCore() else { flow.report("A connection already exists. Open Settings to manage it."); return }
            } else {
                guard let candidate, app.update(config: candidate, onboardingOnlyIfAbsent: true) else { flow.report("Couldn't save the connection in Keychain. Try again."); return }
                TelevisionConnectionStore.clearPending(); TelevisionConnectionStore.finishRecovery(); app.start()
            }
            UserDefaults.standard.set(true, forKey: PlatformSetupPolicy.tvCompletedKey)
            UserDefaults.standard.removeObject(forKey: "flightday.onboarding.step")
            UserDefaults.standard.removeObject(forKey: "flightday.onboarding.draft")
            finish()
        default: break
        }
    }
    private func beginPairing() async {
        guard !accepting else { return }
        if fake { address = "http://192.0.2.41:8123" }
        guard let base = OnboardingAddress.normalize(address) else { flow.report("Enter a Home Assistant address"); return }
        handoff = false; discovery.stop(); flow.move(.signIn)
        await pairing.begin(base: base, name: "Apple TV")
    }
    private func accept(_ config: ConnectionConfig) async {
        guard !accepting, let connection = config.ha else { return }
        accepting = true; defer { accepting = false }
        candidate = config; address = config.haURL
        if fake { await connectRecording(ProcessInfo.processInfo.environment["FD_ONBOARDING_SCENARIO"] == "tv-wait" ? "tv-wait" : "tv-second"); return }
        if !fake && !TelevisionConnectionStore.stage(config) { flow.report("Couldn't keep this connection in Keychain. Try again."); return }
        do {
            let client = try await FlightDayClients.shared.client(connection)
            await flow.connect(client, clientID: ScreenPrefs.deviceID, pairedScreen: config.pairedScreen)
        } catch {
            if let reason = ScreenRecovery.detect(error, pairedScreen: connection.pairedScreen) { flow.enterRecovery(reason) }
            else { flow.report("Couldn't connect to Home Assistant. Try again.") }
        }
    }
    private func back() {
        switch flow.step {
        case .welcome: break
        case .find: flow.move(.welcome); discovery.stop()
        case .signIn: Task { await pairing.cancel() }; flow.move(.find)
        case .screen: flow.move(.welcome)
        case .integration, .integrations:
            // Keep an already-consumed connection secure. Going back never requests another token.
            flow.move(.screen)
        case .wake: flow.move(.find)
        case .done: flow.move(flow.coreOnDevice ? .wake : .screen)
        }
    }
    #if DEBUG
    @State private var recordedClient: OnboardingRecordedClient?
    @State private var recordedPairing: OnboardingRecordedPairing?
    #endif
    private func connectRecording(_ scenario: String) async {
        #if DEBUG
        let client = OnboardingRecordedClient(scenario: scenario); recordedClient = client
        await flow.connect(client, clientID: "synthetic-tv-install")
        #endif
    }
    private func resume() async {
        if fake {
            flow.screenName = "Apple TV"; flow.move(.welcome)
            #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            let frame = ProcessInfo.processInfo.environment["FD_ONBOARDING_FRAME"] ?? arguments.firstIndex(of: "-FDOnboardingFrame").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
            switch frame {
            case "handoff": handoff = true; flow.move(.find)
            case "signIn", "backoff", "too_many_screens": await beginPairing()
            case "removed": flow.enterRecovery(.removed)
            case "repair": flow.enterRecovery(.repairNeeded)
            case "screen", "done": await connectRecording("tv-second"); if frame == "done" { flow.move(.done) }
            case "integration": await connectRecording("tv-wait"); await flow.saveScreen()
            case "find": handoff = false; flow.move(.find)
            case "wake": flow.continueWithoutHomeAssistant()
            default: break
            }
            #endif
        } else if let pending = TelevisionConnectionStore.pending() {
            let resume = flow.step
            let draft = UserDefaults.standard.data(forKey: "flightday.onboarding.draft")
            await accept(pending)
            if flow.error == nil {
                flow.restoreDraft(draft)
                if resume == .integration && flow.firstHouse { flow.move(.integration) }
                else if resume == .done && !flow.firstHouse { flow.move(.done) }
            }
        } else if let reason = initialRecovery ?? TelevisionConnectionStore.recovery {
            address = TelevisionConnectionStore.recoveryURL ?? app.config.haURL
            flow.enterRecovery(reason)
        } else { flow.move(.welcome) }
    }
}

/// Only the approval URL goes into the QR. The polling secret never leaves the pairing actor.
private struct TelevisionSetupQR: View {
    let url: URL
    var label = "Scan with your phone to approve this screen"
    private var qr: CGImage? {
        let filter = CIFilter.qrCodeGenerator(); filter.message = Data(url.absoluteString.utf8); filter.correctionLevel = "M"
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)) else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }
    var body: some View {
        Group {
            if let qr { Image(decorative: qr, scale: 1).interpolation(.none).resizable().scaledToFit() }
            else { Text(url.absoluteString).foregroundStyle(.black) }
        }.padding(20).frame(width: 340, height: 340).background(.white)
            .accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityIdentifier("onboarding-pair-qr")
    }
}
/// Stable focus borders; night welcome never flashes a white system focus card or animates.
private struct TelevisionSetupButtonStyle: ButtonStyle {
    let dim: Bool
    func makeBody(configuration: Configuration) -> some View { FocusCard(configuration: configuration, dim: dim) }
    private struct FocusCard: View {
        let configuration: Configuration
        let dim: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label.font(.system(size: 28, weight: .medium))
                .padding(.horizontal, 24).padding(.vertical, 16)
                .foregroundStyle(Color(hex: dim ? "777f98" : "c6d1ec"))
                .background(Color(hex: focused ? "20283c" : "131827"), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color(hex: dim ? "535e78" : "89a9ff").opacity(focused ? 1 : 0.25), lineWidth: focused ? 3 : 1))
                .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
        }
    }
}
#endif
