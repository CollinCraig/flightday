import SwiftUI
import FlightDayCore

extension AppModel {
    public var comfortQuiet: Bool {
        SmartComfort.quiet(bedroom: RolesStore.current.isBedroomScreen(screen.wakeScreenID), sleeping: home.sleepMode, night: comfortScreenNight)
    }
}

public struct ComfortActionButton: View {
    @Environment(AppModel.self) private var model
    let action: ComfortAction
    public init(_ action: ComfortAction) { self.action = action }
    public var body: some View {
        Button(action.label) { Task { await model.home.comfortAction(action, by: ScreenPrefs.deviceID) } }
            .buttonStyle(OButtonStyle(padded: true))
            .disabled(model.home.comfortPending || SmartComfort.command(action, by: ScreenPrefs.deviceID, entities: model.home.entities, connected: model.home.status.isConnected) == nil)
    }
}

public struct ComfortNotice: View {
    @Environment(AppModel.self) private var model
    public init() {}
    public var body: some View {
        let notice = model.home.smartComfort.data["notice"]
        if RolesStore.current.roles.thermostat != nil, RolesStore.current.modules.smart_comfort, !model.comfortQuiet, !model.home.sleepMode, let text = notice["text"].string, !text.isEmpty, notice["kind"].string != "none" {
            VStack(alignment: .leading, spacing: 8) {
                TimeText(ClockPreferences.inline(text)).ofont(.secondary)
                FlowLayout(spacing: 8) {
                    ForEach(notice["actions"].array.compactMap { $0.string.flatMap(ComfortAction.init) }, id: \.self) { ComfortActionButton($0) }
                }
            }.padding(12).tileBackground().accessibilityElement(children: .contain)
        }
    }
}

public struct ComfortPanel: View {
    @Environment(AppModel.self) private var model
    let details: Bool
    @State private var why = false
    public init(details: Bool = true) { self.details = details }
    public var body: some View {
        let comfort = model.home.smartComfort
        if !model.comfortQuiet, RolesStore.current.roles.thermostat != nil, RolesStore.current.modules.smart_comfort {
            VStack(alignment: .leading, spacing: 10) {
                TimeText(ClockPreferences.inline(model.home.status.isConnected ? comfort.statusLine : "Comfort offline")).ofont(.body)
                if ["manual_hold", "manual_off"].contains(comfort.state) { ComfortActionButton(.resume) }
                if comfort.state == "manual_hold", let label = comfort.data["hold_label"].string { TimeText(ClockPreferences.inline(label)).ofont(.secondary) }
                if comfort.data["shadow"].bool == true { Text("Auto · watching only").ofont(.chip) }
                if comfort.data["fresh_air"]["good"].bool == true, let summary = comfort.data["fresh_air"]["summary"].string {
                    TimeText(ClockPreferences.inline(summary)).ofont(.secondary)
                    FlowLayout(spacing: 8) { ComfortActionButton(.freshAir); ComfortActionButton(.notToday) }
                } else if comfort.state == "fresh_air" { ComfortActionButton(.closeUp) }
                else if details, ["auto", "manual_hold", "manual_off"].contains(comfort.state) { ComfortActionButton(.freshAir) }
                if details {
                    TimeText(ClockPreferences.inline(comfort.planLine)).ofont(.secondary)
                    if let reason = comfort.plan["reason"].string, !reason.isEmpty { TimeText(ClockPreferences.inline(reason)).ofont(.chip) }
                    if ["active", "suggested"].contains(comfort.planState) {
                        Button(why ? "Hide why" : "Why ›") { why.toggle() }.buttonStyle(OButtonStyle(padded: true))
                        if why {
                            ForEach(Array(comfort.planItems.enumerated()), id: \.offset) { _, item in
                                if let text = item["text"].string { TimeText(ClockPreferences.inline([item["time"].string.map(ClockPreferences.helperTime), text].compactMap { $0 }.joined(separator: " · "))).ofont(.secondary) }
                            }
                            if let confidence = comfort.plan["confidence"].string ?? comfort.plan["plan"]["confidence"].string { Text("Confidence · " + confidence).ofont(.chip) }
                            Text("AI suggestion, checked by the house rules").ofont(.chip)
                        }
                        ComfortActionButton(.skip)
                        if comfort.planState == "suggested" { ComfortSettingRow(id: "input_boolean.comfort_ai_plan", title: "Use AI plan") }
                    }
                    ComfortRooms()
                }
            }
        }
    }
}

public struct ComfortRooms: View {
    @Environment(AppModel.self) private var model
    public init() {}
    public var body: some View {
        if RolesStore.current.modules.room_sensors, !RolesStore.current.roles.indoor_temperature.isEmpty {
            let comfort = model.home.smartComfort
            VStack(alignment: .leading, spacing: 8) {
                Text("Rooms").ofont(.body, .semibold)
                Text(comfort.roomNotice).ofont(.secondary)
                ForEach(Array(comfort.indoor["rooms"].array.enumerated()), id: \.offset) { _, room in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(room["label"].string ?? room["room"].string ?? "Room").ofont(.body)
                        Text(room["temp"].double.map { String(format: "%.1f°", $0) } ?? "Unavailable").ofont(.secondary)
                        if let rh = room["rh"].double { Text("\(Int(rh.rounded()))% humidity").ofont(.secondary) }
                        Text(room["age_min"].double.map { "\(Int($0.rounded())) min ago" } ?? "No report").ofont(.chip)
                        if room["fresh"].bool != true { Text("Stale · not counted").ofont(.chip) }
                        if room["suspect"].bool == true { Text("Suspect").ofont(.chip) }
                        if room["room"].string == "porch", room["in_blend"].bool != true { Text(comfort.data["door"].string == "closed" ? "Door closed · not counted" : "Not counted").ofont(.chip) }
                    }
                    .opacity(room["fresh"].bool == true ? 1 : 0.6)
                    .accessibilityElement(children: .combine)
                    #if os(tvOS)
                    .focusable()
                    #endif
                }
                let used = comfort.indoor["used"].array.map { item in
                    (item["room"].string ?? "Room").capitalized + (item["weight"].double.map { " × \(String(format: "%g", $0))" } ?? "")
                }
                Text("Comfort uses: " + (used.isEmpty ? "unavailable" : used.joined(separator: " · "))).ofont(.chip)
                if let temp = comfort.indoor["temp"].double { Text("Rooms \(String(format: "%.1f", temp))°" + (comfort.indoor["rh"].double.map { " · \(Int($0.rounded()))%" } ?? "")).ofont(.secondary) }
            }

        }
    }
}

public struct ComfortSettingRow: View {
    @Environment(AppModel.self) private var model
    let id: String
    let title: String
    @State private var message: String?
    public init(id: String, title: String) { self.id = id; self.title = title }
    public var body: some View {
        let helper = model.home.entities[id]
        VStack(alignment: .leading, spacing: 8) {
            Text(title).ofont(.secondary)
            if let helper, !helper.isUnavailable {
                if helper.domain == "input_boolean" {
                    Button(helper.isOn ? "On" : "Off") { save(.bool(!helper.isOn)) }.buttonStyle(OButtonStyle(prominent: helper.isOn, padded: true))
                } else if helper.domain == "input_select" {
                    FlowLayout(spacing: 6) {
                        ForEach(helper["options"].array.compactMap(\.string), id: \.self) { option in
                            Button(label(option)) { save(.string(option)) }.buttonStyle(OButtonStyle(prominent: helper.state == option, padded: true))
                        }
                    }
                } else {
                    HStack {
                        Button("−") { shift(-1, helper) }.accessibilityLabel(title + " lower")
                        Text(helper.state + (helper["unit_of_measurement"].string ?? "")).ofont(.body)
                        Button("+") { shift(1, helper) }.accessibilityLabel(title + " higher")
                    }.buttonStyle(OButtonStyle(padded: true))
                }
            } else { Text("Unavailable").ofont(.chip) }
            if let message { Text(message).ofont(.chip) }
        }.disabled(!model.home.status.isConnected || model.home.comfortPending)
    }
    private func label(_ raw: String) -> String {
        ["next_period": "Until next period", "1": "1 h", "2": "2 h", "4": "4 h", "whole_home": "Whole home", "dry": "Dry only", "normal": "Normal", "relaxed": "Relaxed"][raw] ?? raw.capitalized
    }
    private func shift(_ direction: Double, _ helper: HAEntity) {
        guard let value = Double(helper.state), let step = helper["step"].double else { return }
        save(.number(value + direction * step))
    }
    private func save(_ value: JSONValue) {
        Task {
            let ok = await model.home.saveComfortSetting(id: id, value: value)
            message = ok ? "Confirmed by the house" : model.home.lastError ?? "Could not save"
        }
    }
}

public struct SmartComfortSettings: View {
    @Environment(AppModel.self) private var model
    @State private var message: String?
    public init() {}
    public var body: some View {
        let comfort = model.home.smartComfort
        VStack(alignment: .leading, spacing: 14) {
            ComfortPanel()
            if let at = comfort.plan["received_at"].string.flatMap(ISO.parse) {
                TimeText("Last plan \(Fmt.time(at)) · \(comfort.plan["model"].string ?? "AI")").ofont(.chip)
            }
            ForEach(SmartComfort.settings, id: \.id) { setting in ComfortSettingRow(id: setting.id, title: setting.label) }
            Text("Phone notifications require a connected phone notification service.").ofont(.chip)
            Button("Re-plan now") { advertised("replan") }.buttonStyle(OButtonStyle(padded: true))
                .disabled(comfort.advertisedAction("replan", by: ScreenPrefs.deviceID, entities: model.home.entities, connected: model.home.status.isConnected) == nil || model.home.comfortPending)
            Text("What I’ve noticed").ofont(.body, .semibold)
            ForEach(Array(comfort.plan["insights"].array.enumerated()), id: \.offset) { _, insight in if let text = insight.string { TimeText(ClockPreferences.inline(text)).ofont(.secondary) } }
            if comfort.plan["insights"].array.isEmpty && comfort.plan["proposals"].array.isEmpty { Text("No observations yet").ofont(.secondary) }
            ForEach(Array(comfort.plan["proposals"].array.enumerated()), id: \.offset) { _, proposal in
                if let key = proposal["key"].string {
                    TimeText(ClockPreferences.inline("Suggestion: \(key.replacingOccurrences(of: "_", with: " ")) · \(proposal["value"].string ?? "") — \(proposal["why"].string ?? "")")).ofont(.secondary)
                    Button("Apply") { Task { _ = await model.home.applyComfortProposal(key: key, value: proposal["value"]) } }
                        .disabled(comfort.proposal(key: key, value: proposal["value"], entities: model.home.entities, connected: model.home.status.isConnected) == nil || model.home.comfortPending)
                    Button("Dismiss") { advertised("dismiss", fields: ["key": .string(key), "value": proposal["value"]]) }
                        .disabled(comfort.advertisedAction("dismiss", by: ScreenPrefs.deviceID, entities: model.home.entities, connected: model.home.status.isConnected) == nil || model.home.comfortPending)
                }
            }
            if let message { Text(message).ofont(.secondary) }
            if let error = model.home.lastError { Text(error).ofont(.secondary) }
        }.buttonStyle(OButtonStyle(padded: true))
    }
    private func advertised(_ key: String, fields: [String: JSONValue] = [:]) {
        Task {
            let ok = await model.home.advertisedComfortAction(key, fields: fields, by: ScreenPrefs.deviceID)
            message = ok ? "Request sent · status comes from the house" : model.home.lastError ?? "Unavailable"
        }
    }
}

/// Deliberate choices remain on the initiating screen; no clock or default changes Off or Fresh air.
public struct GoodnightComfortLine: View {
    @Environment(AppModel.self) private var model
    public init() {}
    public var body: some View {
        if RolesStore.current.roles.thermostat != nil, RolesStore.current.modules.smart_comfort || RolesStore.current.modules.comfort_schedule {
            let comfort = model.home.smartComfort
            let night = model.home.entities["input_number.night_temperature"].flatMap { Double($0.state) }.flatMap { $0.isFinite ? "Night \(String(format: "%g", $0))°" : nil } ?? "Night target"
            VStack(alignment: .leading, spacing: 8) {
                if comfort.state == "manual_off" {
                    Text("Thermostat is off. \(night) won’t run.").ofont(.secondary)
                    FlowLayout(spacing: 8) { ComfortActionButton(.resume); ComfortActionButton(.keepOff) }
                } else if comfort.state == "fresh_air" {
                    Text("Fresh air is on — the door may be open. \(night) won’t run.").ofont(.secondary)
                    FlowLayout(spacing: 8) { ComfortActionButton(.closeUp); ComfortActionButton(.leaveIt) }
                } else if ["auto", "manual_hold"].contains(comfort.state) {
                    Text(night + " · Auto" + (comfort.data["shadow"].bool == true ? " (watching only)" : "")).ofont(.secondary)
                } else { TimeText(ClockPreferences.inline(comfort.statusLine)).ofont(.secondary) }
                if let error = model.home.lastError { Text(error).ofont(.secondary) }
            }

        }
    }
}

public struct HomeHealthGlance: View {
    @Environment(AppModel.self) private var model
    public init() {}
    public var body: some View {
        if !model.comfortQuiet {
            VStack(alignment: .leading, spacing: 8) {
                ComfortPanel(details: false)
                if let line = model.home.roborock.homeLine { Text(line).ofont(.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
