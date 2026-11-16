import SwiftUI
import CryptoKit
import Observation
import FlightDayCore
#if os(iOS)
import UIKit
#endif

private struct AgentControlEnvironmentKey: EnvironmentKey {
    static let defaultValue: AgentControlModel? = nil
}
private struct AgentPresentationEnvironmentKey: EnvironmentKey { static let defaultValue = false }
private struct AgentReviewEnvironmentKey: EnvironmentKey { static let defaultValue: @MainActor () -> Void = {} }
extension EnvironmentValues {
    var agentControl: AgentControlModel? {
        get { self[AgentControlEnvironmentKey.self] }
        set { self[AgentControlEnvironmentKey.self] = newValue }
    }
    var agentPresentationAllowed: Bool {
        get { self[AgentPresentationEnvironmentKey.self] }
        set { self[AgentPresentationEnvironmentKey.self] = newValue }
    }
    var agentReview: @MainActor () -> Void {
        get { self[AgentReviewEnvironmentKey.self] }
        set { self[AgentReviewEnvironmentKey.self] = newValue }
    }
}

#if FLIGHTDAY_HOUSE && (os(iOS) || os(macOS))
// A modal does not end the foreground session. Scene changes stop it explicitly;
// releasing the owning dashboard cancels both tasks without retaining the view.
@MainActor @Observable private final class AgentRuntimeLifetime {
    var clock = Date()
    @ObservationIgnored private(set) var isRunning = false
    @ObservationIgnored private var network: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    func stop() { network?.cancel(); ticker?.cancel(); network = nil; ticker = nil; isRunning = false }
    deinit { network?.cancel(); ticker?.cancel() }
    func start(client: AgentControlModel, legacyConnection: HAConnection?) {
        stop(); isRunning = true
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.clock = .now
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
        network = Task { [client, legacyConnection] in
            while !Task.isCancelled {
                await client.refresh()
                guard !Task.isCancelled else { return }
                if client.featureVisible, let connection = legacyConnection {
                    let user = try? await haCommand(connection, ["type": .string("auth/current_user")])
                    guard !Task.isCancelled else { return }
                    client.policy.owner = user?["id"].string?.isEmpty == false
                    client.policy.admin = user?["is_admin"].bool == true
                }
                if client.featureVisible { await client.observe() }
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }
}

private struct AgentProductionRuntime: ViewModifier {
    let night: Bool
    let bedroom: Bool
    let quiet: Bool
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var phase
    @State private var agents: AgentControlModel?
    @State private var modelKey = ""
    @State private var lifetime = AgentRuntimeLifetime()

    private var capture: Bool { AgentProductionCapture.enabled }
    private var info: FlightDayInfo? {
        capture ? FlightDayInfo(contract: 3, principal: .admin) : app.home.clientInfo
    }
    private var signedIn: Bool {
        guard let info else { return false }
        return !info.readOnly && info.principal != .screen && !app.home.pairedScreen &&
            (capture || app.home.status.isConnected)
    }
    private var device: AgentAppleDevice {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
        #else
        .mac
        #endif
    }
    private var foregroundQuiet: Bool {
        if quiet { return true }
        let calendar = ClockPreferences.shared.calendar
        let hour = calendar.component(.hour, from: lifetime.clock)
        if hour >= 22 { return true }
        if app.home.alarmIsUp { return false }
        if let wake = app.home.effectiveWake.date, calendar.isDate(wake, inSameDayAs: lifetime.clock) {
            return lifetime.clock < wake.addingTimeInterval(1800)
        }
        // Missing wake metadata never brightens an uncertain overnight confirm.
        return hour < 12
    }
    private var policy: AgentSurfacePolicy {
        .init(device: device, owner: signedIn && info?.legacy != true,
              admin: signedIn && info?.principal == .admin,
              night: night, bedroom: bedroom, quiet: foregroundQuiet, appOpen: phase == .active)
    }
    private var key: String {
        // Credentials participate only through an in-memory hash, never a log or UI id.
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let bytes = try? encoder.encode(app.config) else { return "unavailable-configuration" }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return "\(digest)|\(night)|\(bedroom)|\(foregroundQuiet)|\(phase == .active)|\(signedIn)|\(info?.principal.rawValue ?? "unknown")|\(info?.legacy == true)|\(app.isDemo)|\(capture)"
    }
    private var presentationAllowed: Bool { !night && !bedroom && phase == .active && signedIn }
    func body(content: Content) -> some View {
        let currentKey = key
        content
            .safeAreaInset(edge: .top) { AgentApplicationBanner() }
            .environment(\.agentControl, modelKey == currentKey && presentationAllowed ? agents : nil)
            .environment(\.agentPresentationAllowed, presentationAllowed)
            .environment(\.agentReview, {
                router.ambient = false; router.sheet = nil; router.workspace = .status
            })
            .onAppear { configure(for: currentKey) }
            .onChange(of: currentKey) { _, value in configure(for: value) }
    }
    private func configure(for currentKey: String) {
        guard modelKey != currentKey || !lifetime.isRunning else { return }
        lifetime.stop(); agents?.hide(); agents = nil; modelKey = currentKey
        guard currentKey != "unavailable-configuration", presentationAllowed, !app.isDemo || capture else { return }
        let transport: any AgentControlTransport
        #if DEBUG
        if capture { transport = AgentProductionCapture.hub() }
        else {
            guard !app.config.wallhubToken.isEmpty,
                  let hub = WallhubClient(app.config.wallhubURL, token: app.config.wallhubToken) else { return }
            transport = hub.agentControlTransport()
        }
        #else
        guard !app.config.wallhubToken.isEmpty,
              let hub = WallhubClient(app.config.wallhubURL, token: app.config.wallhubToken) else { return }
        transport = hub.agentControlTransport()
        #endif
        let client = AgentControlModel(transport: transport, policy: policy)
        agents = client
        // Legacy info does not prove admin; the session uses the authenticated HA read.
        lifetime.start(client: client, legacyConnection: info?.legacy == true && !capture ? app.config.ha : nil)
    }
}
#endif

public extension View {
    @ViewBuilder func agentProduction(night: Bool, bedroom: Bool, quiet: Bool) -> some View {
        #if FLIGHTDAY_HOUSE && (os(iOS) || os(macOS))
        modifier(AgentProductionRuntime(night: night, bedroom: bedroom, quiet: quiet))
        #else
        self
        #endif
    }
}

struct AgentProductionEntry: View {
    @Environment(\.agentControl) private var agents
    @Environment(\.agentPresentationAllowed) private var allowed
    var body: some View {
        #if FLIGHTDAY_HOUSE && (os(iOS) || os(macOS))
        if allowed, let agents, agents.showsSettingsEntry {
            NavigationLink {
                AgentSettingsView(model: agents)
            } label: {
                HStack {
                    Label("Agents", systemImage: "person.crop.circle.badge.checkmark")
                    Spacer()
                    Text(agents.statusLabel).font(.caption).foregroundStyle(.secondary)
                }
            }.accessibilityIdentifier("integration-agents")
        }
        #endif
    }
}
struct AgentProductionStatus: View {
    @Environment(\.agentControl) private var agents
    @Environment(\.agentPresentationAllowed) private var allowed
    var body: some View {
        #if FLIGHTDAY_HOUSE && (os(iOS) || os(macOS))
        if allowed, let agents, agents.visible { AgentStatusCard(model: agents) }
        #endif
    }
}
struct AgentApplicationBanner: View {
    @Environment(\.agentControl) private var agents
    @Environment(\.agentPresentationAllowed) private var allowed
    @Environment(\.agentReview) private var review
    var body: some View {
        #if FLIGHTDAY_HOUSE && (os(iOS) || os(macOS))
        if allowed, let agents, agents.visible {
            AgentConfirmBanner(model: agents, openStatus: review)
        }
        #endif
    }
}
struct AgentProductionSampleChip: View {
    var body: some View {
        if AgentProductionCapture.enabled {
            Text("Demo · sample data").font(.caption).padding(.horizontal, 10).padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .accessibilityIdentifier("agents.production.sample")
        }
    }
}
