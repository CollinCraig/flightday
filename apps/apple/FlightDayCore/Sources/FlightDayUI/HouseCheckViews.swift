import SwiftUI
import FlightDayCore

extension AppModel {
    public var houseCheckQuiet: Bool {
        HouseCheck.quiet(bedroom: RolesStore.current.isBedroomScreen(screen.wakeScreenID), sleeping: home.sleepMode)
    }
}

public struct HouseCheckAgain: View {
    @Environment(AppModel.self) private var model
    @State private var pending = false
    @State private var message: String?
    public init() {}
    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(pending ? "Requesting…" : "Check again") {
                pending = true
                Task {
                    let client = WallhubClient(model.config.wallhubURL, token: model.config.wallhubToken)
                    let result = await client?.requestHouseCheck() ?? .unavailable
                    message = result.message
                    pending = false
                }
            }
            .buttonStyle(OButtonStyle(padded: true))
            .disabled(pending || model.config.wallhubToken.isEmpty)
            .accessibilityIdentifier("house-check-again")
            if model.config.wallhubToken.isEmpty { Text("Add the wallhub preferences token in Settings to check again.").ofont(.chip) }
            if let message { TimeText(message).ofont(.chip) }
        }
    }
}

public struct HouseCheckCard: View {
    @Environment(AppModel.self) private var model
    @State private var destination: HouseCheck.Link = .none
    @State private var showing = false
    @State private var message: String?
    public init() {}
    public var body: some View {
        if model.home.contract == 3 { IntegrationChecksCard() }
        else if RolesStore.current.modules.house_check, !model.houseCheckQuiet {
            let check = model.home.houseCheck
            Tile(model.home.sleepMode ? "House check" : ThemeCopy.text("integrations.house_check.name"), fill: false, accessibilityTitle: ThemeCopy.text("integrations.house_check.name.a11y")) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(ThemeCopy.text("integrations.house_check.name.subtitle")).ofont(.secondary).accessibilityLabel("House check")
                    if check.state != .ok {
                        TimeText((check.state == .allClear ? ThemeCopy.text("checks.empty") : check.statusLine) + ([HouseCheck.State.allClear, .failed].contains(check.state) ? check.checkedAt.map { " · " + Fmt.time($0) } ?? "" : "")).ofont(.body)
                    }
                    ForEach(check.items) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                destination = item.link
                                showing = true
                            } label: {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(item.text).multilineTextAlignment(.leading)
                                    Spacer(minLength: 8)
                                    Text("›")
                                }.ofont(.body)
                            }
                            .buttonStyle(RowButtonStyle())
                            .accessibilityHint("Opens details")
                            .accessibilityIdentifier("house-check-open-" + item.id)
                            Button(item.category.hasPrefix("backup") ? "Dismiss for 30 days" : "Dismiss for a week") {
                                Task {
                                    let ok = await model.home.editHouseCheck(.dismiss(item.id), by: ScreenPrefs.deviceID)
                                    message = ok ? "Dismissal sent to the house" : "Could not dismiss this check"
                                }
                            }
                            .buttonStyle(OButtonStyle(padded: true))
                            .disabled(model.home.houseCheckPending || !model.home.status.isConnected)
                        }
                    }
                    if check.state == .ok {
                        FlowLayout(spacing: 6) {
                            TimeText((check.checkedAt.map { "Checked " + Fmt.time($0) } ?? "Check time unavailable") + " · " + check.summaryCredit + " ·").ofont(.chip)
                            HouseCheckAgain()
                        }
                    } else { HouseCheckAgain() }
                    if let message { Text(message).ofont(.chip) }
                }
            }
            .accessibilityIdentifier("house-check-card")
            #if os(tvOS)
            .focusSection()
            #endif
            .sheet(isPresented: $showing) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Button("Done") { showing = false }.buttonStyle(OButtonStyle(padded: true))
                        HouseCheckDestination(link: destination)
                    }.padding(22)
                }
            }
        }
    }
}

/// The allow-listed destination opens a panel; no device service runs when a link is followed.
private struct HouseCheckDestination: View {
    @Environment(AppModel.self) private var model
    let link: HouseCheck.Link
    var body: some View {
        switch link {
        case .vacuum: RoborockView()
        case .climate, .rooms: ComfortPanel()
        case .settings: HouseCheckSettings()
        case .roomSensors:
            Text("Room sensors").ofont(.title)
            Text("Room sensors are supplied by the Apple Home automation.").ofont(.body)
            entities(RolesStore.current.roles.indoor_temperature.flatMap { [$0.temperature] + [$0.humidity].compactMap { $0 } })
        case .automations:
            Text("Automations").ofont(.title)
            entities(model.home.entities.keys.filter { $0.hasPrefix("automation.") || $0.hasPrefix("script.") }.sorted())
        case .devices:
            Text("Devices").ofont(.title)
            entities(Array(Set(model.home.houseCheck.items.flatMap(\.entityIDs))).sorted())
        case .none: Text("No details available for this check.").ofont(.body)
        }
    }
    private func entities(_ ids: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(ids, id: \.self) { id in
                if let entity = model.home.entities[id] { Text(entity.name + " · " + entity.state).ofont(.body) }
                else { Text("Waiting for the house").ofont(.body) }
            }
        }
    }
}

public struct HouseCheckBriefingLine: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    let close: () -> Void
    public init(close: @escaping () -> Void) { self.close = close }
    public var body: some View {
        #if !os(watchOS)
        if model.home.contract != 3, !model.home.sleepMode, !model.houseCheckQuiet, model.home.houseCheck.briefingLine != nil {
            let count = model.home.houseCheck.items.count
            Button { close(); router.workspace = .status } label: { Text(ThemeCopy.format("briefing.checks_count", ["n": String(count)])).ofont(.secondary) }
                .accessibilityLabel("\(count) things need attention")
                .buttonStyle(RowButtonStyle()).accessibilityIdentifier("house-check-briefing")
        }
        #endif
    }
}

public struct HouseCheckSettings: View {
    @Environment(AppModel.self) private var model
    @State private var message: String?
    public init() {}
    private func edit(_ value: HouseCheck.Edit) {
        Task {
            let ok = await model.home.editHouseCheck(value, by: ScreenPrefs.deviceID)
            message = ok ? "Change sent to the house" : "Could not save this change"
        }
    }
    public var body: some View {
        let check = model.home.houseCheck
        VStack(alignment: .leading, spacing: 12) {
            if !check.available { Text("Waiting for House check to be connected.").ofont(.secondary) }
            if let bounds = check.batteryControl(entities: model.home.entities, connected: model.home.status.isConnected) {
                HStack {
                    Text("Battery low below \(Int(bounds.value))%").ofont(.body)
                    Button("−") { edit(.threshold(bounds.value - bounds.step)) }.accessibilityLabel("Lower battery threshold").disabled(bounds.value - bounds.step < bounds.minimum)
                    Button("+") { edit(.threshold(bounds.value + bounds.step)) }.accessibilityLabel("Raise battery threshold").disabled(bounds.value + bounds.step > bounds.maximum)
                }.buttonStyle(OButtonStyle(padded: true))
            } else { Text("Battery threshold · waiting for the house").ofont(.secondary) }
            Text("Ignore list").ofont(.body)
            if check.canEditIgnore(entities: model.home.entities, connected: model.home.status.isConnected) {
                let ignored = HouseCheck.ignored(model.home.entities[HouseCheck.ignoreID])
                ForEach(model.home.devices) { device in
                    Toggle(device.name, isOn: Binding(get: { ignored.contains(device.id) }, set: { edit(.ignore(device.id, $0)) }))
                }
                if model.home.devices.isEmpty { Text("Waiting for the device list").ofont(.secondary) }
                ForEach(ignored.filter { id in !model.home.devices.contains { $0.id == id } }, id: \.self) { id in
                    Button("Stop ignoring " + (model.home.entities[id]?.name ?? id)) { edit(.ignore(id, false)) }.buttonStyle(OButtonStyle(padded: true))
                }
            } else { Text("Ignore list · waiting for the house").ofont(.secondary) }
            Text("Dismissed items").ofont(.body)
            if check.dismissed.isEmpty { Text(check.available ? "No dismissed items reported" : "Waiting for the house").ofont(.secondary) }
            ForEach(check.dismissed) { item in
                HStack {
                    Text(item.label).ofont(.secondary)
                    Button("Undo") { edit(.undo(item.id)) }.buttonStyle(OButtonStyle(padded: true))
                }
            }
            if !check.errorsChecked { Text("Automation errors: not checked yet").ofont(.secondary) }
            TimeText(check.checkedAt.map { "Last run · " + Fmt.time($0) } ?? "Last run · not run yet today").ofont(.secondary)
            Text(check.reason.map { "Reason · " + $0 } ?? "Reason · not reported").ofont(.secondary)
            HouseCheckAgain()
            if let message { Text(message).ofont(.chip) }
        }
        .disabled(model.home.houseCheckPending)
        .accessibilityIdentifier("house-check-settings")
    }
}
