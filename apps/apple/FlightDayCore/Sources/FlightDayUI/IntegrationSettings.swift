import SwiftUI
import FlightDayCore

public struct IntegrationSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.agentControl) private var agentControl
    @Environment(\.agentPresentationAllowed) private var agentAllowed
    public init() {}
    private var night: Bool { model.comfortScreenNight || model.home.sleepMode }
    public var body: some View {
        NavigationStack {
            List {
                AgentProductionEntry()
                if model.home.integrations.isEmpty && !(agentAllowed && agentControl?.showsSettingsEntry == true) {
                    Text("Connect Flight Day for Home Assistant to manage integrations.")
                }
                ForEach(model.home.integrations.filter { !["agents", "agent_control", "flightday_agents"].contains($0.id) }) { integration in
                    NavigationLink {
                        IntegrationDetail(id: integration.id)
                    } label: {
                        IntegrationListRow(integration: integration, night: night)
                    }
                    .accessibilityIdentifier("integration-" + integration.id)
                    .listRowBackground(night ? Color.black : Color.clear)
                }
                Section {
                    if night { Text("Build your own · flightday.app/integrations") }
                    else { Link("Build your own", destination: URL(string: "https://flightday.app/integrations")!) }
                    if let version = model.home.clientInfo?.version { Text("Flight Day for Home Assistant " + version).font(.caption) }
                }
            }
            .navigationTitle("Integrations")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .foregroundStyle(night ? Color(red: 0.48, green: 0.12, blue: 0.10) : Color.primary)
            .preferredColorScheme(night ? .dark : nil)
        }
        .safeAreaInset(edge: .top) {
            VStack(spacing: 4) { AgentProductionSampleChip(); AgentApplicationBanner() }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 480)
        #endif
        .accessibilityIdentifier("integration-settings")
    }
}

private struct IntegrationListRow: View {
    let integration: FlightDayModel.Integration
    let night: Bool
    private var title: String {
        if integration.id == "house_check", !night { return ThemeCopy.text("integrations.house_check.name") }
        return integration.name
    }
    private var accessibilityTitle: String { integration.id == "house_check" ? "House check" : integration.name }
    private var summary: String { ClockPreferences.inline(integration.summary) }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            heading
            if integration.id == "house_check" { Text(ThemeCopy.text("integrations.house_check.name.subtitle")).font(.caption) }
            if integration.kind == "external" { Text(provider(integration)).font(.caption) }
            if !summary.isEmpty { Text(summary).font(.subheadline).fixedSize(horizontal: false, vertical: true) }
        }
    }
    private var heading: some View {
        HStack {
            Text(title).font(.headline).accessibilityLabel(accessibilityTitle)
            if integration.id == "smart_comfort" { Text("Labs").font(.caption) }
            Spacer()
            IntegrationStatus(integration.status, night: night)
        }
    }
}

private func provider(_ integration: FlightDayModel.Integration) -> String {
    ["user", "automation", "script"].contains(integration.provider) ? "By you" : integration.provider == "flightday" ? "Flight Day" : integration.provider.replacingOccurrences(of: "integration:", with: "")
}

private struct IntegrationStatus: View {
    let status: FlightDayModel.Integration.Status
    let night: Bool
    init(_ status: FlightDayModel.Integration.Status, night: Bool) { self.status = status; self.night = night }
    private var text: String {
        switch status { case .on: "On"; case .off: "Off"; case .needsSetup: "Needs setup"; case .unavailable: "Unavailable"; case .error: "Error"; case .unknown: "Status unavailable" }
    }
    private var color: Color {
        if night { return Color(red: 0.48, green: 0.12, blue: 0.10) }
        switch status { case .on: return .green; case .off: return .secondary; case .error: return .red; default: return .orange }
    }
    var body: some View { Text(text).font(.caption).foregroundStyle(color).accessibilityLabel(text) }
}

private struct IntegrationDetail: View {
    let id: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var removing = false
    private var integration: FlightDayModel.Integration? { model.home.integrations.first { $0.id == id } }
    private var night: Bool { model.comfortScreenNight || model.home.sleepMode }
    private var mayEdit: Bool {
        #if os(watchOS)
        false
        #else
        model.home.canManageIntegrations && !night
        #endif
    }
    var body: some View {
        List {
            if let integration {
                Section {
                    IntegrationStatus(integration.status, night: night)
                    if id == "house_check" { Text(ThemeCopy.text("integrations.house_check.name.subtitle")).accessibilityLabel("House check") }
                    Text(ClockPreferences.inline(integration.summary))
                    if id == "smart_comfort" { Text("Labs · starts in shadow mode").font(.caption) }
                    if let missing = FlightDayIntegrationPolicy.missingRequirement(id, model: model.home.flightDayModel, states: model.home.entities) { Text(missing).font(.subheadline) }
                    if mayEdit {
                        Toggle("Enabled", isOn: Binding(get: { self.integration?.enabled ?? false }, set: { enabled in Task { await model.home.setIntegration(id, enabled: enabled) } }))
                            .disabled(model.home.integrationPending)
                            .accessibilityIdentifier("integration-toggle-" + id)
                    } else if !night {
                        #if os(watchOS)
                        Text("View only on Apple Watch").font(.caption)
                        #else
                        Text("Ask a Home Assistant admin to change this").font(.caption)
                        #endif
                    }
                }
                if !integration.uses.isEmpty {
                    Section("Uses") {
                        ForEach(integration.uses, id: \.self) { key in
                            VStack(alignment: .leading) {
                                Text(key.replacingOccurrences(of: "_", with: " ").capitalized)
                                Text(roleValue(key)).font(.caption)
                            }
                        }
                        if !night, let url = roomsURL { Link("Rooms & devices", destination: url) }
                    }
                }
                if id == "weather" { weatherSources }
                Section("About") {
                    Text(provider(integration))
                    if let version = integration.version { Text("Version " + version) }
                    if let at = integration.lastPostAt { TimeText("Last update · " + ClockPreferences.time(at)) }
                    if !night, let docs = integration.docs { Link("Documentation", destination: docs) }
                }
                if integration.kind == "external", mayEdit {
                    Section {
                        Button("Remove integration", role: .destructive) { removing = true }
                            .disabled(model.home.integrationPending)
                            .accessibilityIdentifier("integration-remove-" + id)
                    }
                }
                if model.home.integrationPending { ProgressView("Saving…") }
                if let message = model.home.integrationMessage { Text(message).font(.caption) }
            } else { Text("This integration has been removed") }
        }
        .navigationTitle(id == "house_check" && !night ? ThemeCopy.text("integrations.house_check.name") : (integration?.name ?? "Integration"))
        .foregroundStyle(night ? Color(red: 0.48, green: 0.12, blue: 0.10) : Color.primary)
        .preferredColorScheme(night ? .dark : nil)
        .confirmationDialog("Remove this integration and its lines and checks?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { Task { if await model.home.removeIntegration(id) { dismiss() } } }
        }
    }
    private var roomsURL: URL? {
        #if os(tvOS) || os(watchOS)
        nil
        #else
        guard !model.isDemo, !model.home.pairedScreen, let base = model.config.ha?.baseURL else { return nil }
        return base.appendingPathComponent("config/areas")
        #endif
    }
    private func roleValue(_ key: String) -> String {
        let value = model.home.flightDayModel["config"]["roles"][key]
        if let id = value.string { return model.home.entities[id]?.name ?? (id == "open_meteo" ? "Open-Meteo" : id == "screens" ? "This device" : "Configured") }
        if !value.array.isEmpty { return "\(value.array.count) configured" }
        if !value.object.isEmpty { return "Configured" }
        return "Not set · add in Rooms & devices"
    }
    private var weatherIDs: [String] { model.home.flightDayModel["config"]["roles"]["weather"].array.compactMap(\.string) }
    @ViewBuilder private var weatherSources: some View {
        Section("Weather sources") {
            ForEach(weatherIDs, id: \.self) { source in
                HStack {
                    Text(source == "open_meteo" ? "Open-Meteo · always available" : model.home.entities[source]?.name ?? "Home forecast")
                    Spacer()
                    if mayEdit, source != "open_meteo" {
                        Button { changeSource(source, moveUp: true) } label: { Image(systemName: "arrow.up") }.accessibilityLabel("Move source earlier")
                            .disabled(model.home.integrationPending || weatherIDs.first == source)
                        Button("Off") { changeSource(source, moveUp: false) }.disabled(model.home.integrationPending)
                    }
                }
            }
            if mayEdit {
                ForEach(model.home.entities.values.filter { $0.domain == "weather" && !weatherIDs.contains($0.id) }.sorted { $0.name < $1.name }) { source in
                    Button("Use " + source.name) { saveWeather(Array(weatherIDs.filter { $0 != "open_meteo" }) + [source.id, "open_meteo"]) }
                        .disabled(model.home.integrationPending)
                }
            }
        }
    }
    private func changeSource(_ id: String, moveUp: Bool) {
        var sources = weatherIDs
        guard let index = sources.firstIndex(of: id), id != "open_meteo" else { return }
        if moveUp, index > 0 { sources.swapAt(index, index - 1) }
        else if !moveUp { sources.remove(at: index) }
        saveWeather(sources)
    }
    private func saveWeather(_ sources: [String]) {
        Task { await model.home.updateIntegrationConfig(["roles": ["weather": .array(sources.map(JSONValue.string))]]) }
    }
}

public struct DemoExtensionsSettings: View {
    @Environment(AppModel.self) private var model
    public init() {}
    public var body: some View {
        if model.isDemo {
            #if os(watchOS)
            EmptyView()
            #elseif os(tvOS)
            Section("Extensions") { extensionsBody }.accessibilityIdentifier("demo-extensions")
            #else
            DisclosureGroup("Extensions") { extensionsBody }.accessibilityIdentifier("demo-extensions")
            #endif
        }
    }

    @ViewBuilder private var extensionsBody: some View {
        #if !os(watchOS)
            Group {
                Button("Post a sample line") { Task { await model.home.postDemoSampleLine() } }
                    .disabled(model.home.pairedScreen || model.home.integrationPending || !model.home.status.isConnected)
                    .accessibilityIdentifier("demo-post-sample-line")
                if model.home.pairedScreen { Text("Post from your phone").font(.caption) }
                Text("Plays the recorded Bin day example. Sample data stays in the demo house.").font(.caption)
                if let message = model.home.integrationMessage { Text(message).font(.caption) }
            }
        #endif
    }
}
