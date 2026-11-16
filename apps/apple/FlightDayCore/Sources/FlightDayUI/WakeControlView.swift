import SwiftUI
import FlightDayCore
#if os(iOS)
import UIKit
#endif

public struct WakeControlEntry: View {
    @Environment(AppModel.self) private var model
    @State private var showing = false
    let compact: Bool
    public init(compact: Bool = false) {
        self.compact = compact
        #if DEBUG
        _showing = State(initialValue: DemoHouse.enabled && ProcessInfo.processInfo.environment["FD_CAPTURE_WAKE_SHEET"] == "1")
        #endif
    }
    public var body: some View {
        if model.home.wakeControlsAvailable || model.home.contract == 3 && model.home.flightDayModel["launch"].object.keys.contains("next_wake") {
            VStack(alignment: .leading, spacing: 10) {
                if !compact { Text(summary(model.home.effectiveWake)).accessibilityIdentifier("next-wake-summary") }
                if model.home.wakeControlsAvailable {
                Button { showing = true } label: {
                    Text(ThemeCopy.text("wake.delay")).frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
                }
                .accessibilityLabel(ThemeCopy.text("wake.delay")).accessibilityIdentifier("wake-delay-open")
                }
            }
            .sheet(isPresented: $showing) { WakeDelaySheet().preferredColorScheme(.dark) }
        }
    }
    private func summary(_ wake: EffectiveWake) -> String { WakeCopy.nextLine(wake) }
}

public struct WakeDelaySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var service: (any WakeControlService)?
    @State private var flow: WakeDelayFlow?
    @State private var cancelFlow: WakeCancelFlow?
    @State private var cancelling = false
    @State private var hour = 0
    @State private var minute = 0
    #if os(tvOS)
    @FocusState private var tvFocus: WakeTVFocus?
    #endif
    @State private var localMessage: String?
    @State private var picking = false
    @State private var selected = Date.now
    @State private var bounds: WakeDelayBounds?
    @State private var pickerUnavailable = false
    @State private var rows: [WakeRun] = []
    @State private var historyMessage: String?
    #if DEBUG
    @State private var effectBaseline: [Int]?
    private var effectValue: String {
        let baseline = effectBaseline ?? WakeNightEffectAudit.shared.counts
        let now = WakeNightEffectAudit.shared.counts
        return "brightness:\(now[0] - baseline[0]);sound:\(now[1] - baseline[1])"
    }
    #endif
    private let ink = Color(red: 0.72, green: 0.40, blue: 0.35)
    private var busy: Bool { flow?.working == true || cancelFlow?.working == true }
    public init() {}
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                targets
                cancellation
                delayPreview
                if busy { Text("Waiting for the house…") }
                history
                action("Done") { dismiss() }
            }.padding(24)
        }
        .accessibilityIdentifier("wake-delay-sheet")
        #if DEBUG
        .accessibilityValue(effectValue)
        .onAppear { if effectBaseline == nil { effectBaseline = WakeNightEffectAudit.shared.counts } }
        #endif
        .background(Color.black.ignoresSafeArea()).foregroundStyle(ink).tint(ink).preferredColorScheme(.dark)
        #if os(iOS)
        .presentationBackground(.black)
        #endif
        #if os(tvOS)
        .defaultFocus($tvFocus, .delay15)
        .onChange(of: flow?.preview) { _, reply in if reply != nil { tvFocus = .confirm } }
        .onChange(of: cancelFlow?.prompt) { _, prompt in if prompt != nil { tvFocus = .confirm } }
        #endif
        .onChange(of: flow?.unauthorized) { _, denied in if denied == true { model.home.suppressWakeControls(); dismiss() } }
        .onChange(of: cancelFlow?.unauthorized) { _, denied in if denied == true { model.home.suppressWakeControls(); dismiss() } }
        .task { await load() }
        .onChange(of: model.home.flightDayModel) { _, _ in
            guard model.home.contract == 3, !model.home.wakeControlCapture else { return }
            let updated = try? WakeDelayBounds(launch: model.home.flightDayModel["launch"])
            guard updated != bounds else { return }; bounds = updated; pickerUnavailable = updated == nil || updated?.hours().isEmpty == true
            if let bounds { selected = bounds.seed; hour = ClockPreferences.shared.calendar.component(.hour, from: selected); minute = ClockPreferences.shared.calendar.component(.minute, from: selected) }
        }
    }
    @ViewBuilder private var targets: some View {
        Text(ThemeCopy.text("wake.delay")).font(.title2)
        ForEach([15, 30, 60], id: \.self) { minutes in action("+\(minutes) minutes") { select(.minutes(minutes)) } }
        action("Pick a time") { picking.toggle() }.disabled(model.home.effectiveWake.date == nil || pickerUnavailable)
        if picking {
            if let bounds { Text("Between \(Fmt.time(bounds.earliest)) and \(Fmt.time(bounds.latest))").font(.footnote)
                if let upBy = bounds.upBy { Text("Up by \(Fmt.time(upBy))").font(.footnote) }
            }
            if pickerUnavailable { Text("Wake time limits are unavailable.") } else { timePicker }
        }
    }
    @ViewBuilder private var cancellation: some View {
        action(ThemeCopy.text("wake.cancel_today")) { cancelling = true; flow?.clear(); Task { await cancelFlow?.preview() } }
        if cancelling, let prompt = cancelFlow?.prompt {
            Text(prompt).accessibilityIdentifier("wake-cancel-preview")
            action("Confirm") { confirmCancel() }.accessibilityIdentifier("wake-cancel-confirm")
        }
        if cancelling, let message = cancelFlow?.message { Text(message).accessibilityIdentifier("wake-cancel-error") }
        if cancelling, let reply = cancelFlow?.result { Text(WakeSpeech.cancelResult(reply)).accessibilityIdentifier("wake-cancel-result") }
    }
    @ViewBuilder private var delayPreview: some View {
        if let preview = flow?.preview, let at = preview.wakeAt {
            Text(ThemeCopy.format("wake.delay_preview", ["time": Fmt.time(at)])).accessibilityIdentifier("wake-delay-preview")
            warnings(preview)
            action("Confirm") { confirm() }.accessibilityIdentifier("wake-delay-confirm")
        }
        if let text = localMessage ?? flow?.message { Text(text).accessibilityIdentifier("wake-delay-error") }
        if flow?.needsForce == true { action("Move anyway") { Task { await flow?.moveAnyway() } }.accessibilityIdentifier("wake-delay-force") }
        if let reply = flow?.result, let at = reply.wakeAt {
            Text(ThemeCopy.format("wake.delayed", ["time": Fmt.time(at)]) + (reply.backToSleep ? " · Back to sleep" : "")).accessibilityIdentifier("wake-delay-message")
            warnings(reply)
        }
    }
    @ViewBuilder private var history: some View {
        Text("What ran · last 7 days").font(.headline)
        if DemoHouse.enabled { Text("Demo · sample history") }
        ForEach(rows) { row in Text("\(row.action) · \(row.at.formatted(.dateTime.weekday(.abbreviated))) \(Fmt.time(row.at)) (\(row.by))") }
        if let historyMessage { Text(historyMessage) }
    }
    private var pickerHours: [Int] { bounds?.hours() ?? Array(0..<24) }
    private var pickerMinutes: [Int] { bounds?.minutes(hour: hour) ?? Array(0..<60) }
    @ViewBuilder private var timePicker: some View {
        #if os(tvOS)
        Picker("Hour", selection: $hour) {
            ForEach(pickerHours, id: \.self) { ClockLabel(ClockPreferences.parts(hour: $0, minute: 0)).tag($0) }
        }.focused($tvFocus, equals: .hour).disabled(busy)
            .onChange(of: hour) { _, _ in if !pickerMinutes.contains(minute) { minute = pickerMinutes.first ?? 0 }; flow?.clear() }
        Picker("Minute", selection: $minute) {
            ForEach(pickerMinutes, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
        }.focused($tvFocus, equals: .minute).disabled(busy)
            .onChange(of: minute) { _, _ in flow?.clear() }
        action("Preview time") {
            if let bounds, let at = bounds.date(hour: hour, minute: minute) { select(.at(at)) }
            else if bounds == nil { select(.at(String(format: "%02d:%02d", hour, minute))) }
        }
        #else
        if let bounds {
            DatePicker("Wake time", selection: $selected, in: bounds.earliest...bounds.latest, displayedComponents: .hourAndMinute)
                .disabled(busy).onChange(of: selected) { _, _ in flow?.clear() }
        } else {
            DatePicker("Wake time", selection: $selected, displayedComponents: .hourAndMinute)
                .disabled(busy).onChange(of: selected) { _, _ in flow?.clear() }
        }
        action("Preview time") {
            if let bounds {
                guard bounds.contains(selected) else { localMessage = "Choose a later time within today's limits."; return }
                select(.at(selected))
            } else if let time = ScheduleTime(clock: selected) { select(.at(String(time.wire.prefix(5)))) }
        }
        #endif
    }
    #if os(tvOS)
    private func focusID(_ title: String) -> WakeTVFocus {
        switch title {
        case "+15 minutes": .delay15
        case "+30 minutes": .delay30
        case "+60 minutes": .delay60
        case "Pick a time": .pick
        case "Preview time": .preview
        case "Cancel today's wake": .cancel
        case "Move anyway": .force
        case "Confirm": .confirm
        default: .done
        }
    }
    #endif
    private func confirmCancel() {
        let origin = model.home.client?.connection
        Task {
            await cancelFlow?.confirm()
            if let reply = cancelFlow?.result, origin == model.home.client?.connection {
                model.home.acceptWakeCancel(reply, origin: origin); await reloadHistory()
            }
        }
    }
    private var deviceLabel: String {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #elseif os(watchOS)
        "Watch"
        #elseif os(tvOS)
        "Apple TV"
        #else
        "Mac"
        #endif
    }
    private func action(_ title: String, _ work: @escaping () -> Void) -> some View {
        Button(action: work) {
            HStack { Text(title); Spacer(minLength: 0) }
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .contentShape(Rectangle())
        }
        #if os(iOS)
        .buttonStyle(.bordered).controlSize(.large)
        #elseif os(tvOS)
        .buttonStyle(NightButtonStyle(tint: ink)).focused($tvFocus, equals: focusID(title))
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(title).disabled(busy)
    }
    private func warnings(_ reply: WakeDelayReply) -> some View {
        ForEach(Array(reply.warningText.enumerated()), id: \.offset) { _, text in Text(text).font(.footnote) }
    }
    private func select(_ target: WakeDelayTarget) {
        cancelling = false; localMessage = nil
        guard let flow else { localMessage = "Wake control is unavailable"; return }
        Task { await flow.select(target) }
    }
    private func confirm() {
        guard let flow else { return }
        let origin = model.home.client?.connection, demo = DemoHouse.enabled
        Task {
            await flow.confirm()
            guard origin == model.home.client?.connection, demo == DemoHouse.enabled else { self.flow = nil; localMessage = "Connection changed. Check the wake before retrying."; return }
            if let reply = flow.result { model.home.acceptWakeDelay(reply, origin: origin); await reloadHistory() }
        }
    }
    private func load() async {
        let service: any WakeControlService
        do { service = try model.home.makeWakeControlService(); self.service = service; flow = WakeDelayFlow(service: service, by: deviceLabel); cancelFlow = WakeCancelFlow(service: service, by: deviceLabel)
            do { bounds = try await service.delayBounds(); pickerUnavailable = bounds?.hours().isEmpty == true }
            catch { pickerUnavailable = true }
            let seed = bounds?.seed ?? model.home.effectiveWake.date ?? .now
            selected = seed
            hour = ClockPreferences.shared.calendar.component(.hour, from: seed); minute = ClockPreferences.shared.calendar.component(.minute, from: seed)
        }
        catch { localMessage = "Wake control is unavailable"; historyMessage = "Log unavailable"; return }
        await reloadHistory()
    }
    private func reloadHistory() async {
        guard let service else { return }
        historyMessage = nil
        let until = Date.now
        let since = ClockPreferences.shared.calendar.date(byAdding: .day, value: -7, to: until) ?? until.addingTimeInterval(-7 * 86400)
        do { rows = try await service.history(since: since, until: until); if rows.isEmpty { historyMessage = "No wake events recorded in the last 7 days." } }
        catch { rows = []; historyMessage = "Log unavailable" }
    }
}
