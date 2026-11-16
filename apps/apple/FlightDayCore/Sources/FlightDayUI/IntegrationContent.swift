import SwiftUI
import FlightDayCore

public struct IntegrationLines: View {
    let surface: String
    @Environment(AppModel.self) private var model
    @State private var showingMore = false
    public init(surface: String) { self.surface = surface }
    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let lines = model.home.integrationLines(on: surface, now: DemoHouse.enabled ? DemoHouse.now : context.date)
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(lines.prefix(3))) { line in row(line) }
                    if lines.count > 3 {
                        Button("More (\(lines.count - 3))") { showingMore = true }.buttonStyle(.plain)
                            .accessibilityIdentifier("integration-lines-more-" + surface)
                    }
                }
                .sheet(isPresented: $showingMore) {
                    ScrollView { VStack(alignment: .leading, spacing: 12) {
                        Button("Done") { showingMore = false }
                        ForEach(lines) { line in row(line) }
                    }.padding() }
                }
                .accessibilityIdentifier("integration-lines-" + surface)
            }
        }
        .modifier(NoticeCue())
    }
    private func row(_ line: FlightDayModel.Line) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if surface != "night", let symbol = FlightDayIcons.symbol(for: line.icon) { Image(systemName: symbol).accessibilityHidden(true) }
            TimeText(ClockPreferences.inline(line.text)).ofont(.secondary)
        }
        .foregroundStyle(surface == "night" ? Color(red: 0.48, green: 0.12, blue: 0.10) : Color.primary)
        .accessibilityElement(children: .combine)
    }
}

public struct IntegrationChecksCard: View {
    @Environment(AppModel.self) private var model
    public init() {}
    private var night: Bool { model.comfortScreenNight || model.home.sleepMode }
    public var body: some View {
        if model.home.contract == 3, RolesStore.current.modules.house_check, !model.houseCheckQuiet {
            Tile(night ? "House check" : ThemeCopy.text("integrations.house_check.name"), fill: false, accessibilityTitle: ThemeCopy.text("integrations.house_check.name.a11y")) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(ThemeCopy.text("integrations.house_check.name.subtitle")).ofont(.secondary).accessibilityLabel("House check")
                    if model.home.checks.isEmpty { Text(model.home.flightDayModel["checks"].isNull ? "Checks unavailable" : ThemeCopy.text("checks.empty")).ofont(.secondary) }
                    ForEach(model.home.checks) { check in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                if !night { Image(systemName: check.status == "problem" ? "exclamationmark.triangle" : "exclamationmark.circle").accessibilityHidden(true) }
                                Text(check.title).ofont(.body, .semibold)
                                Spacer(minLength: 4)
                                Text(check.status == "problem" ? ThemeCopy.text("checks.severity.problem") : check.status == "attention" ? ThemeCopy.text("checks.severity.attention") : "Status unavailable").ofont(.chip).accessibilityLabel(check.status == "problem" ? "Problem" : "Needs attention")
                            }
                            if !check.detail.isEmpty { TimeText(ClockPreferences.inline(check.detail)).ofont(.secondary) }
                            if let since = check.since { TimeText("Since " + ClockPreferences.time(since)).ofont(.chip) }
                            #if !os(watchOS)
                            if !night, let action = check.allowedAction {
                                Button(action.label) { Task { await model.home.runIntegrationCheck(check) } }
                                    .buttonStyle(OButtonStyle(padded: true))
                                    .disabled(!model.home.canRunIntegrationCheck(check))
                                    .accessibilityIdentifier("integration-check-action-" + check.id)
                            }
                            #endif
                        }
                    }
                    if let message = model.home.integrationMessage { Text(message).ofont(.chip) }
                }
                .foregroundStyle(night ? Color(red: 0.48, green: 0.12, blue: 0.10) : Color.primary)
            }.accessibilityIdentifier("integration-checks")
        }
    }
}

public struct IntegrationChecksBriefingLine: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    let close: () -> Void
    public init(close: @escaping () -> Void) { self.close = close }
    public var body: some View {
        if model.home.contract == 3, !model.home.sleepMode, !model.houseCheckQuiet, !model.home.checks.isEmpty {
            Button {
                close(); router.workspace = .status
            } label: {
                Text(ThemeCopy.text("briefing.checks_count").replacingOccurrences(of: "{n}", with: String(model.home.checks.count))).ofont(.secondary)
            }.buttonStyle(RowButtonStyle()).accessibilityIdentifier("integration-checks-briefing").accessibilityLabel("\(model.home.checks.count) things need attention")
        }
    }
}
