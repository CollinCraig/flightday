import SwiftUI
import FlightDayCore

public struct BedtimeSummary: View {
    @Environment(AppModel.self) private var model
    let wake: Date?
    public init(wake: Date? = nil) { self.wake = wake }
    public var body: some View {
        if let summary = model.home.bedtimeSummary(wake: wake) { TimeText(summary).ofont(.secondary) }
    }
}

public struct ScheduleEntry: View {
    @State private var showing = false
    public init() {}
    public var body: some View {
        Button("Schedule") { showing = true }.buttonStyle(OButtonStyle(padded: true)).padding(.vertical, 8)
            .sheet(isPresented: $showing) { SleepScheduleView() }
    }
}

/// Draft controls are local. Each Apply sends one grouped request; HA owns the stored values.
public struct SleepScheduleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @State private var custom = false
    @State private var pending = false
    @State private var message: String?
    @State private var edit: TimeDraft?
    public init() {}
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Schedule").ofont(.title)
                Text("Bedtime is a target for the night before each wake day. Only you start Goodnight.").ofont(.secondary)
                ComfortEntry()
                tomorrow
                Button(custom ? "Group matching weekdays" : "Customize days") { custom.toggle() }
                    .disabled(custom && SleepSchedule.weekdaysDiffer(model.home.scheduleDays))
                ForEach(SleepSchedule.groups(model.home.scheduleDays, custom: custom)) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(group.name).ofont(.body, .semibold)
                        TimeText(group.summary()).ofont(.secondary)
                        Button(group.enabled ? "Alarm on" : "Alarm off") {
                            send { try SleepSchedule.command(entities: model.home.entities, connected: model.home.status.isConnected, days: group.days.map(\.id), field: .enabled, enabled: !group.enabled) }
                        }
                        timeRow("Wake", time: group.wake, days: group.days.map(\.id), field: .wake)
                        timeRow("Bedtime · the night before", time: group.bedtime, days: group.days.map(\.id), field: .bedtime)
                    }.disabled(!group.ready || pending)
                    Hairline()
                }
                if pending { ProgressView("Saving · waiting for the house") }
                if let message { Text(message).ofont(.secondary).foregroundStyle(theme.org) }
                if !model.home.status.isConnected { Text("Connect to the house to edit the schedule").ofont(.secondary) }
                GoodnightLogView()
                Button("Done") { dismiss() }
            }.buttonStyle(OButtonStyle(padded: true)).padding(20).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
        }.background(theme.bg4).foregroundStyle(theme.fg2)
            .sheet(item: $edit) { draft in
                ExactTimeEditor(title: draft.title, time: draft.time) { time in
                    send {
                        if draft.tomorrow { return try SleepSchedule.overrideCommand(entities: model.home.entities, connected: model.home.status.isConnected, time: time) }
                        return try SleepSchedule.command(entities: model.home.entities, connected: model.home.status.isConnected, days: draft.days, field: draft.field, time: time)
                    }
                }
            }
    }
    private var tomorrow: some View {
        let helper = model.home.entities["input_datetime.launch_override"]
        let cal = ClockPreferences.shared.calendar
        let tomorrow = cal.date(byAdding: .day, value: 1, to: .now)!
        let overridden = helper?.helperDate.map { cal.isDate($0, inSameDayAs: tomorrow) } == true
        let alarm = model.home.tomorrowAlarm
        return VStack(alignment: .leading, spacing: 10) {
            TimeText("Tomorrow: \(alarm.timeText)" + (overridden ? " (just once)" : " · weekly plan")).ofont(.body)
            Button("Change tomorrow (just once)") {
                edit = TimeDraft(title: "Tomorrow (just once)", time: ScheduleTime(hour: alarm.hour, minute: alarm.minute)!, days: [], field: .wake, tomorrow: true)
            }
            if overridden { Button("Use weekly plan") { send { try SleepSchedule.overrideCommand(entities: model.home.entities, connected: model.home.status.isConnected, time: nil) } } }
        }.disabled(pending || !model.home.status.isConnected || helper == nil || helper?.isUnavailable == true)
    }
    private func timeRow(_ title: String, time: ScheduleTime?, days: [String], field: ScheduleField) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TimeText("\(title) · \(time?.label ?? "Unavailable")").ofont(.secondary)
            FlowLayout(spacing: 8) {
                Button("−15 min") { if let time { change(time.shifted(minutes: -15), days: days, field: field) } }
                Button("Exact \(title.lowercased())") { if let time { edit = TimeDraft(title: title, time: time, days: days, field: field) } }
                Button("+15 min") { if let time { change(time.shifted(minutes: 15), days: days, field: field) } }
            }
        }
    }
    private func change(_ time: ScheduleTime, days: [String], field: ScheduleField) {
        send { try SleepSchedule.command(entities: model.home.entities, connected: model.home.status.isConnected, days: days, field: field, time: time) }
    }
    private func send(_ make: () throws -> ScheduleWrite) {
        guard !pending else { return }
        do {
            let command = try make(); pending = true; message = nil
            Task {
                let ok = await model.home.perform(command)
                message = ok ? "Request sent · values update from the house" : model.home.lastError ?? "Could not save"
                pending = false
            }
        } catch { message = error.localizedDescription }
    }
    private struct TimeDraft: Identifiable {
        let id = UUID(); let title: String; let time: ScheduleTime; let days: [String]; let field: ScheduleField; var tomorrow = false
    }
}

public struct ExactTimeEditor: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let apply: (ScheduleTime) -> Void
    @State private var hour: Int
    @State private var minute: Int
    public init(title: String, time: ScheduleTime, apply: @escaping (ScheduleTime) -> Void) {
        self.title = title; self.apply = apply; _hour = State(initialValue: time.hour); _minute = State(initialValue: time.minute)
    }
    public var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text(title).font(.headline)
                ClockLabel(ClockPreferences.parts(hour: hour, minute: minute)).font(.title)
                Picker("Hour", selection: $hour) { ForEach(0..<24) { ClockLabel(ClockPreferences.parts(hour: $0, minute: 0)).tag($0) } }
                Picker("Minute", selection: $minute) { ForEach(0..<60) { Text(String(format: "%02d", $0)).tag($0) } }
                Button("Apply") { apply(ScheduleTime(hour: hour, minute: minute)!); dismiss() }
                Button("Cancel", role: .cancel) { dismiss() }
            }.buttonStyle(OButtonStyle(padded: true)).padding(20)
        }
    }
}

public struct ClockSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var pending = false
    @State private var message: String?
    public init() {}
    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Time format").ofont(.body, .semibold)
            #if os(tvOS)
            ForEach(ClockOverride.allCases) { choice in
                Button(choice.label) { ClockPreferences.shared.setOverride(choice) }
                    .buttonStyle(OButtonStyle(prominent: ClockPreferences.shared.deviceOverride == choice, padded: true))
            }
            #else
            Picker("This device", selection: Binding(get: { ClockPreferences.shared.deviceOverride }, set: { ClockPreferences.shared.setOverride($0) })) {
                ForEach(ClockOverride.allCases) { Text($0.label).tag($0) }
            }
            #endif
            Text("System follows this device’s 12/24-hour setting. Follow house uses the shared setting, or 12-hour when offline.").ofont(.chip)
            Text("House: \(model.home.status.isConnected ? ClockOverride(rawValue: model.home.entities["input_select.time_format"]?.state ?? "12h")?.label ?? "12-hour" : "12-hour · offline fallback")").ofont(.secondary)
            TimeText(Fmt.time(.now)).ofont(.body)
            Hairline()
            Text("House time format").ofont(.body, .semibold)
            Text("Changes every screen that follows the house. This device’s override stays local.").ofont(.chip)
            FlowLayout(spacing: 8) {
                ForEach(ClockMode.allCases.filter { $0 != .system }, id: \.self) { mode in
                    let label = ClockOverride(rawValue: mode.rawValue)!.label
                    Button(label) { setHouse(mode) }
                        .accessibilityLabel("House time format: \(label)")
                        .accessibilityIdentifier("house-clock-\(mode.rawValue)")
                        .buttonStyle(OButtonStyle(prominent: model.home.entities[HouseClock.helperID]?.state == mode.rawValue, padded: true))
                        .disabled(pending || (try? HouseClock.command(mode, entities: model.home.entities, connected: model.home.status.isConnected)) == nil)
                }
            }
            if pending { ProgressView("Waiting for the house") }
            if let message { Text(message).ofont(.secondary) }
        }.padding(.vertical, 10)
    }
    private func setHouse(_ mode: ClockMode) {
        guard !pending else { return }
        do {
            let command = try HouseClock.command(mode, entities: model.home.entities, connected: model.home.status.isConnected)
            pending = true; message = nil
            Task {
                let ok = await model.home.perform(command)
                message = ok ? "House format confirmed" : model.home.lastError ?? "Could not change house format"
                pending = false
            }
        } catch { message = error.localizedDescription }
    }
}
