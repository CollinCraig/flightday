import SwiftUI
import FlightDayCore

#if FLIGHTDAY_HOUSE
public struct MachinesTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    public init() {}
    public var body: some View {
        Tile("Machines", fill: false) {
            VStack(alignment: .leading, spacing: 12) {
                let hosts = model.usage?.allHosts ?? []
                if hosts.isEmpty { Text("Machines aren't connected").ofont(.body).foregroundStyle(theme.mut) }
                ForEach(hosts) { host in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(host.host).ofont(.body).foregroundStyle(theme.fg2)
                        if let machine = host.machine {
                            Text([machine.os, machine.load1.map { "load \(String(format: "%.1f", $0))" }, machine.memUsedPct.map { "memory \(Int($0))%" }, machine.diskFreeGb.map { "\(Int($0)) GB free" }].compactMap { $0 }.joined(separator: " · ")).ofont(.secondary).foregroundStyle(theme.fg).lineLimit(2)
                        }
                        if let text = host.generatedAt, let date = ISO.parse(text) { AsOf(date, stale: Date.now.timeIntervalSince(date) > 600) }
                    }
                }
            }
        }
    }
}
#else
public struct MachinesTile: View { public init() {}
    public var body: some View { EmptyView() }
}
#endif

#if FLIGHTDAY_HOUSE
public struct BuildsTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    public init() {}
    public var body: some View {
        Tile("Builds & PRs", fill: false) {
            VStack(alignment: .leading, spacing: 10) {
                if let at = model.usage?.generated { AsOf(at, stale: model.wallhub != .connected || Date.now.timeIntervalSince(at) > 600) }
                if !model.buildsAvailable { Text("Builds & PRs aren't connected").ofont(.body).foregroundStyle(theme.mut) }
                else if model.builds.isEmpty { Text("No pull requests reported").ofont(.body).foregroundStyle(theme.mut) }
                ForEach(model.builds) { build in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(build.name).ofont(.body).foregroundStyle(theme.fg2)
                        HStack { Chip(build.label, color: build.state == "fail" ? theme.red : nil); Text(build.detail).ofont(.secondary).foregroundStyle(theme.fg) }
                        if let url = build.url { Link("Open", destination: url).ofont(.button) }
                    }
                    .opacity(model.wallhub == .connected ? 1 : 0.7)
                }
                Text("CI build feed not connected").ofont(.secondary).foregroundStyle(theme.mut)
            }
        }
    }
}
#else
public struct BuildsTile: View { public init() {}
    public var body: some View { EmptyView() }
}
#endif

public struct InternetTile: View {
    @Environment(\.theme) private var theme
    @State private var internet = "Not checked"
    @State private var latency: Int?
    public init() {}
    public var body: some View {
        Tile("Internet", fill: false) {
            VStack(alignment: .leading, spacing: 8) {
                Text(internet).ofont(.body).foregroundStyle(theme.fg2)
                Text(latency.map { "Hub latency · \($0) ms" } ?? "Hub not reachable").ofont(.secondary).foregroundStyle(theme.fg)
            }
        }
        .task {
            if AgentProductionCapture.enabled { internet = "Sample data"; return }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 8
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            if let base = Hub.base {
                let start = Date.now
                if let (_, response) = try? await session.data(from: base.appendingPathComponent("healthz")), (response as? HTTPURLResponse)?.statusCode == 200 { latency = Int(Date.now.timeIntervalSince(start) * 1000) }
            }
            if let url = URL(string: "https://www.apple.com/library/test/success.html"), let (data, response) = try? await session.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200, String(decoding: data, as: UTF8.self).contains("Success") { internet = "Internet reachable" }
            else { internet = "Internet not reachable" }
        }
    }
}

public struct ParityStatus: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let wide: Bool
    public init(wide: Bool) { self.wide = wide }
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                AgentProductionStatus()
                WakeControlEntry()
                HouseCheckCard()
                let missing = [model.home.status == .notConfigured || model.home.status.isConnected ? nil : "Home Assistant", model.config.wallhubURL.isEmpty || model.wallhub == .connected ? nil : "Flight Day Hub", !model.personalContext.showsBuilderDesk || model.buildsAvailable ? nil : "Builds & PRs"].compactMap { $0 }
                if !missing.isEmpty { Text("Not connected: " + missing.joined(separator: ", ")).ofont(.secondary).foregroundStyle(theme.mut) }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .top), count: wide ? 3 : 1), alignment: .leading, spacing: 17) {
                    if model.personalContext.showsBuilderDesk { LimitsTile(); AgentsTile(); BuildsTile(); MachinesTile() }
                    if RolesStore.current.modules.ai_brief { AITile() }
                    IntegrationsTile(); InternetTile(); CommsView()
                    Tile(model.home.sleepMode ? "Sleep and wake history" : ThemeCopy.text("status.sleep.title"), fill: false, accessibilityTitle: ThemeCopy.text("status.sleep.title.a11y")) { Text(ThemeCopy.text("status.sleep.title.subtitle")).ofont(.secondary); WakeHistoryView() }.accessibilityLabel("Sleep and wake history")
                    if !model.comfortQuiet, RolesStore.current.roles.thermostat != nil, RolesStore.current.modules.smart_comfort { Tile("Comfort", fill: false) { ComfortPanel() } }
                    if model.personalContext.showsBuilderDesk, model.usage != nil { UsageTile() }
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}
