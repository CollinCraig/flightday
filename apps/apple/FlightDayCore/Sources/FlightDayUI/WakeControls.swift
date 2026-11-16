import SwiftUI
import FlightDayCore

public struct BackToBedButton: View {
    @Environment(AppModel.self) private var model
    public init() {}
    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            if model.home.canBackToBed {
                Button { Task { await model.home.backToBed() } } label: {
                    Label("Back to bed", systemImage: "bed.double").padding(10)
                }
                .buttonStyle(OButtonStyle())
                .accessibilityHint("Returns only the bedroom to night. Does not set another alarm.")
            }
        }
    }
}

public struct SonosVolumeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    public init() {}
    public var body: some View {
        if RolesStore.current.roles.sleep_speaker != nil {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Sonos volume").ofont(.secondary, .medium)
                    Spacer(minLength: 4)
                    Text(model.home.sonosVolumeLabel).ofont(.body, .semibold, mono: true)
                }
                HStack {
                    Button { adjust(-2) } label: { Image(systemName: "minus").padding(10) }
                        .accessibilityLabel("Sonos quieter")
                    Button { adjust(2) } label: { Image(systemName: "plus").padding(10) }
                        .accessibilityLabel("Sonos louder")
                }
                .buttonStyle(OButtonStyle())
                .disabled(model.home.sonosVolume == nil)
                if model.home.sonosVolume != nil, model.home.entities[role: RolesStore.current.roles.sleep_speaker]?["is_volume_muted"].bool == true {
                    Text("Muted · the lights will still rise").ofont(.chip).foregroundStyle(theme.org)
                    Button("Unmute speaker") { Task { await model.home.sleepSpeaker( "volume_mute", data: ["is_volume_muted": false]) } }
                        .buttonStyle(OButtonStyle())
                }
            }
            .foregroundStyle(theme.fg2)

        }
    }
    private func adjust(_ delta: Double) {
        guard let current = model.home.sonosVolume else { return }
        Task { await model.home.setSonosVolume(current + delta) }
    }
}

public struct WakeSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    public init() {}
    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(model.home.week) { day in
                VStack(alignment: .leading, spacing: 8) {
                    Text(day.name.capitalized).ofont(.body, .semibold).foregroundStyle(theme.fg2)
                    FlowLayout(spacing: 6) {
                        ForEach(model.home.crewOptions(for: day.name)) { crew in
                            Button { Task { await model.home.setCrew(crew, day: day.name) } } label: {
                                Text(crew.label).ofont(.secondary).padding(8)
                            }
                            .buttonStyle(OButtonStyle(prominent: model.home.crew(for: day.name) == crew))
                            .accessibilityLabel("\(day.name) crew \(crew.label)")
                        }
                    }
                    TimeText("Must be up by · \(model.home.upBy(for: day.name))").ofont(.secondary).foregroundStyle(theme.fg)
                    FlowLayout(spacing: 6) {
                        Button("−15 min") { Task { await model.home.shiftUpBy(day, minutes: -15) } }
                        Button("+15 min") { Task { await model.home.shiftUpBy(day, minutes: 15) } }
                        Button("Clear") { Task { await model.home.shiftUpBy(day, minutes: nil) } }
                    }
                    .buttonStyle(OButtonStyle())
                }
                Hairline()
            }
            number("Snooze", id: "snooze_minutes")
            number("Snooze window", id: "snooze_window")
            number("Ready lead", id: "launch_ready_lead")
            Text("Briefing stays up").ofont(.body).foregroundStyle(theme.fg2)
            FlowLayout(spacing: 6) {
                ForEach(BriefingDuration.allCases) { duration in
                    Button(duration.label) { Task { await model.home.setBriefingDuration(duration) } }
                        .buttonStyle(OButtonStyle(prominent: model.home.briefingDuration == duration)).ofont(.button)
                }
            }
            Text("An unset deadline uses your calendar and snooze window. A quiet launch needs the chosen crew member's phone or Watch setup; otherwise the house launches for everyone.")
                .ofont(.chip).foregroundStyle(theme.fg)
        }
        .disabled(!model.home.status.isConnected)
    }
    @ViewBuilder private func number(_ title: String, id: String) -> some View {
        if let entity = model.home.entities["input_number.\(id)"], let value = Double(entity.state) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(title) · \(Int(value)) min").ofont(.secondary).foregroundStyle(theme.fg2)
                HStack {
                    Button { change(id, value, -(entity["step"].double ?? 1)) } label: { Image(systemName: "minus").padding(8) }
                        .accessibilityLabel("\(title) fewer minutes")
                    Button { change(id, value, entity["step"].double ?? 1) } label: { Image(systemName: "plus").padding(8) }
                        .accessibilityLabel("\(title) more minutes")
                }
                .buttonStyle(OButtonStyle())
            }
        }
    }
    private func change(_ id: String, _ value: Double, _ delta: Double) {
        Task { await model.home.setWakeNumber(id, value: value + delta) }
    }
}

public struct WakeHistoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    public init() {}
    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Last seven mornings").ofont(.body, .semibold).foregroundStyle(theme.fg2)
            if model.home.mornings.isEmpty {
                Text(!model.home.status.isConnected ? "Connect to the house to read morning history" : model.home.morningHistoryUnavailable ? "Morning history is unavailable" : "No mornings recorded yet")
                    .ofont(.chip).foregroundStyle(theme.fg)
            } else {
                ForEach(model.home.mornings) { morning in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(String(morning.id.prefix(10))) · \(morning.crew)").ofont(.secondary, .semibold).foregroundStyle(theme.fg2)
                        TimeText("Liftoff \(ClockPreferences.helperTime(morning.liftoff)) · \(morning.outcome == "up" ? "up \(ClockPreferences.helperTime(morning.up))" : "scrubbed") · \(morning.snoozes) snooze\(morning.snoozes == 1 ? "" : "s")")
                            .ofont(.chip).foregroundStyle(theme.fg)
                        if let time = morning.backToBed { TimeText("Back to bed \(ClockPreferences.helperTime(time))").ofont(.chip).foregroundStyle(theme.fg) }
                        if let night = model.home.goodnights.first(where: { $0.id == String(morning.id.prefix(10)) }) {
                            TimeText(night.text).ofont(.chip).foregroundStyle(theme.fg)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if model.home.morningHistoryUnavailable { Text("History unavailable · latest saved morning only").ofont(.chip).foregroundStyle(theme.org) }
            }
        }
        .task { await model.home.refreshMornings() }
    }
}

public struct GoodnightLogView: View {
    @Environment(AppModel.self) private var model
    let latestOnly: Bool
    public init(latestOnly: Bool = false) { self.latestOnly = latestOnly }
    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(latestOnly ? "Last night log" : "Recorded Goodnights").ofont(.body, .semibold)
            ForEach(Array(model.home.goodnights.prefix(latestOnly ? 1 : 7))) { record in
                TimeText(record.id + " · " + record.text).ofont(.secondary)
            }
            if model.home.goodnights.isEmpty {
                Text(model.home.morningHistoryUnavailable ? "History unavailable · target not recorded" : "No recorded Goodnight transitions").ofont(.secondary)
            }
        }.task { await model.home.refreshMornings() }
    }
}

public struct AlarmHoldButton: View {
    let title: String
    let symbol: String
    let subtitle: String?
    let fullWidth: Bool
    let action: () -> Void
    @State private var pressing = false
    public init(_ title: String, symbol: String, subtitle: String? = nil, fullWidth: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.subtitle = subtitle; self.fullWidth = fullWidth; self.action = action
    }
    public var body: some View {
        Button {} label: {
            VStack(spacing: 3) {
                Label(title, systemImage: symbol).ofont(.secondary, .semibold)
                if let subtitle { Text(subtitle).ofont(.chip) }
                Text("Hold 1.2 s").ofont(.eyebrow)
                GeometryReader { geometry in
                    Capsule().fill(Color.primary.opacity(0.7)).frame(width: pressing ? geometry.size.width : 0)
                        .animation(pressing ? .linear(duration: 1.2) : nil, value: pressing)
                }
                .frame(width: 80, height: 2)
            }
            .fixedSize(horizontal: !fullWidth, vertical: false).padding(10)
            .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .buttonStyle(OButtonStyle())
        .onLongPressGesture(minimumDuration: 1.2, pressing: { pressing = $0 }, perform: action)
        .accessibilityLabel("\(title). Hold to confirm")
        .accessibilityAction(named: "Confirm \(title)", action)
    }
}
