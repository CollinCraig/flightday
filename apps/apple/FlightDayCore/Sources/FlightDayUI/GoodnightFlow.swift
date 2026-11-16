import SwiftUI
import FlightDayCore
#if os(iOS)
import UIKit
#endif

public struct GoodnightFlow: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let onDone: () -> Void
    private let embedded: Bool
    private let preview: Bool
    @State private var initial: GoodnightSnapshot?
    @State private var draft: GoodnightDraft?
    @State private var draftTouched = false
    @State private var confirmation = false
    @State private var result: Bool?
    @State private var pending = false
    @State private var lastValueInput = -Double.infinity
    #if DEBUG
    @State private var effectBaseline: [Int]?
    private var effectValue: String {
        let before = effectBaseline ?? WakeNightEffectAudit.shared.counts, after = WakeNightEffectAudit.shared.counts
        return "brightness:\(after[0] - before[0]);sound:\(after[1] - before[1]);night:\(night);applying:\(pending)"
    }
    #endif
    @State private var more = false
    @State private var editor: Editor?
    @State private var showDelay = false
    @State private var watchMore = false
    @State private var openedAt = ProcessInfo.processInfo.systemUptime
    #if os(watchOS)
    @State private var editingCrown = false
    @State private var crown = 0.0
    @FocusState private var crownFocus: Bool
    #endif
    @FocusState private var focus: Field?
    private enum Field: Hashable { case wake, alarm, sound, scope, primary, more, detail(String), close }
    private enum Editor: String, Identifiable { case time, schedule, comfort, settings, clock, cabinClimate; var id: String { rawValue } }
    public init(embedded: Bool = false, preview: Bool = false, onDone: @escaping () -> Void) { self.embedded = embedded; self.preview = preview; self.onDone = onDone }
    private var now: Date { DemoHouse.enabled ? DemoHouse.now : .now }
    private var snapshot: GoodnightSnapshot { initial ?? model.home.goodnightSnapshot(now: now) }
    private var value: GoodnightDraft { draft ?? GoodnightDraft(snapshot) }
    private var personal: Bool {
        #if os(watchOS)
        true
        #elseif os(iOS)
        snapshot.roleConfig["screens"].array.first { $0["id"].string == model.screen.wakeScreenID }?["kind"].string != "wall"
        #else
        false
        #endif
    }
    private var pad: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }
    private var night: Bool { confirmation || GoodnightPolicy.night(sleeping: model.home.sleepMode, personal: personal, bedroom: RolesStore.current.isBedroomScreen(model.screen.wakeScreenID), now: now) }
    private var ink: Color { night ? Color(hex: contrast == .increased ? "e06a3c" : "c2502e") : theme.fg2 }
    private var labelInk: Color { night ? Color(hex: contrast == .increased ? "c2502e" : "9a4428") : theme.fg }
    private var border: Color { night ? Color(hex: contrast == .increased ? "5a2619" : "3a1811") : theme.line }
    private var background: Color { night ? .black : theme.bg4 }
    private var nightTheme: Theme {
        Theme(id: "goodnight-night", name: "Goodnight", bg: .black, bg2: .black, bg3: .black, bg4: .black, sel: .black,
              line: border, dim: labelInk, mut: labelInk, fg: labelInk, fg2: ink, acc: .black, red: ink, yel: ink, org: ink, grn: ink, cyn: ink, mag: ink,
              onAcc: ink, surface: .console, mono: false, radius: 10, backdropID: "still")
    }
    private var sleeping: Bool { model.home.sleepMode }
    private var holdClimate: Bool { snapshot.connected && GoodnightPolicy.needsClimateChoice(state: model.home.smartComfort.state) }
    private func c(_ key: String, _ fields: [String: String] = [:]) -> String { GoodnightCopy.text(key, fields) }
    private func change(_ work: (inout GoodnightDraft) -> Void) { var next = value; work(&next); draft = next; draftTouched = true }

    public var body: some View {
        GeometryReader { geometry in
            let tv = PlatformSize.current == .tv
            let secondColumn = more && (tv || pad && geometry.size.width >= 500) && !typeSize.isAccessibilitySize
            VStack(spacing: 12) {
                header
                if confirmation { confirmationView }
                else {
                    HStack(alignment: .top, spacing: tv ? 54 : 24) {
                        mainColumn(width: geometry.size.width, expandedBelow: more && !secondColumn)
                        if secondColumn { ScrollView { moreOptions }.frame(maxWidth: .infinity).accessibilityElement(children: .contain).accessibilityIdentifier("gn-second-column") }
                    }
                }
            }
            .padding(PlatformSize.current == .watch ? 8 : tv ? 32 : 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(background.ignoresSafeArea()).foregroundStyle(ink).tint(ink)
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("goodnight-screen")
        .buttonRepeatBehavior(.disabled)
        .buttonStyle(GoodnightButtonStyle(night: night, ink: ink, border: border, fill: theme.bg3, increased: contrast == .increased))
        .environment(\.theme, night ? nightTheme : theme)
        .preferredColorScheme(.dark)
        .font(PlatformSize.current == .tv ? .system(size: 40) : .body)
        .onAppear { open() }
        #if DEBUG
        .accessibilityValue(effectValue)
        .onAppear { if effectBaseline == nil { effectBaseline = WakeNightEffectAudit.shared.counts } }
        #endif
        .onDisappear { if editor == nil && !showDelay && !watchMore { initial = nil; draft = nil; draftTouched = false; more = false } }
        .onChange(of: model.home.status.isConnected) { _, _ in refreshSnapshot() }
        .onChange(of: model.home.flightDayModel) { _, _ in refreshSnapshot() }
        .onChange(of: model.home.entities) { _, _ in refreshSnapshot() }
        .onChange(of: model.home.sleepMode) { _, _ in if !confirmation { initial = model.home.goodnightSnapshot(now: now); draft = GoodnightDraft(snapshot) } }
        .sheet(item: $editor) { item in editorView(item).environment(model).environment(router).environment(\.theme, night ? nightTheme : theme) }
        .sheet(isPresented: $showDelay) { WakeDelaySheet().environment(model) }
        #if os(iOS)
        .presentationDetents(more || typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationBackground(background)
        #endif
        #if os(tvOS)
        .defaultFocus($focus, .primary)
        .onExitCommand { if more { more = false; focus = .more } else { onDone() } }
        .onMoveCommand { direction in
            if direction == .up || direction == .down { moveFocus(direction == .down ? 1 : -1) }
        }
        #endif
        #if os(watchOS)
        .navigationDestination(isPresented: $watchMore) { ScrollView { moreOptions.padding(8) }.background(background).foregroundStyle(ink) }
        #endif
    }
    private var header: some View {
        HStack {
            Text(c("title")).font(PlatformSize.current == .tv ? .system(size: 40, weight: .semibold) : .headline).accessibilityAddTraits(.isHeader)
            Spacer()
            if !embedded {
                if model.isDemo {
                    Text(PlatformSize.current == .watch ? "Demo" : "Demo house · sample data")
                        .font(.caption).foregroundStyle(labelInk).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .overlay(Capsule().stroke(border))
                        .accessibilityIdentifier("demo-house-chip")
                }
                #if !os(watchOS) && !os(tvOS)
                Button(c("close"), action: onDone).frame(minWidth: 44, minHeight: 44).focused($focus, equals: .close).accessibilityIdentifier("gn-close")
                #endif
            }
        }.foregroundStyle(ink)
    }
    private func mainColumn(width: CGFloat, expandedBelow: Bool) -> some View {
        let tv = PlatformSize.current == .tv
        let sticky = typeSize.isAccessibilitySize || PlatformSize.current == .phone && !pad && !more
        return ScrollView {
            VStack(spacing: tv ? 18 : 14) {
                wakeBlock(width: width)
                preferences
                if !sticky { primary }
                if !sticky || more { moreButton }
                if expandedBelow { moreOptions }
            }
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            if sticky { VStack(spacing: 6) { primary; if !more { moreButton } }.background(background) }
        }
        .frame(maxWidth: .infinity)
    }
    private func wakeBlock(width: CGFloat) -> some View {
        VStack(spacing: 8) {
            if sleeping {
                Text(WakeCopy.nextLine(model.home.effectiveWake)).font(.title3).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("gn-next-wake")
                if model.home.wakeControlsAvailable { button(WakeCopy.text("wake.delay"), id: "gn-delay") { showDelay = true } }
            } else {
                Text(snapshot.caption).font(PlatformSize.current == .tv ? .system(size: max(28, width * 0.015)) : .caption).foregroundStyle(labelInk)
                HStack(spacing: 8) {
                    #if !os(watchOS) && !os(tvOS)
                    Button { change { $0.shift(-15) } } label: { Text("−").font(.title).frame(width: 44, height: 44) }
                        .disabled(value.wake == nil).accessibilityLabel(c("earlier")).accessibilityIdentifier("gn-earlier")
                    #endif
                    Button { editTime() } label: {
                        Text(value.wake.map { ClockPreferences.time($0) } ?? "—")
                            .font(.system(size: PlatformSize.current == .tv ? max(72, width * 0.07) : PlatformSize.current == .watch ? 36 : 52, weight: .bold, design: .monospaced))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.5).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .focused($focus, equals: .wake).accessibilityIdentifier("gn-wake")
                    .accessibilityLabel(value.wake.map { c("wake_time_label", ["time": ClockPreferences.time($0), "day": snapshot.caption.replacingOccurrences(of: c("wake") + " · ", with: "")]) } ?? c("choose_wake"))
                    #if os(tvOS)
                    .onMoveCommand { direction in if direction == .left || direction == .right, valueInputAllowed() { change { $0.shift(direction == .left ? -15 : 15) } } }
                    #endif
                    #if os(watchOS)
                    .focusable(editingCrown).focused($crownFocus)
                    .digitalCrownRotation($crown, from: -720, through: 720, by: 5, sensitivity: .medium, isContinuous: true, isHapticFeedbackEnabled: false)
                    .onChange(of: crown) { old, new in if editingCrown { change { $0.shift(Int(new - old)) } } }
                    #endif
                    #if !os(watchOS) && !os(tvOS)
                    Button { change { $0.shift(15) } } label: { Text("+").font(.title).frame(width: 44, height: 44) }
                        .disabled(value.wake == nil).accessibilityLabel(c("later")).accessibilityIdentifier("gn-later")
                    #endif
                }
                Text(value.subline(snapshot)).font(PlatformSize.current == .tv ? .system(size: max(32, width * 0.02)) : .subheadline).foregroundStyle(labelInk).fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("gn-wake-block")
    }
    private var preferences: some View {
        VStack(spacing: 8) {
            #if os(watchOS)
            if typeSize.isAccessibilitySize { alarmPreference; soundPreference }
            else { HStack(spacing: 6) { if !sleeping { alarmPreference }; soundPreference } }
            #else
            if !sleeping { alarmPreference }
            soundPreference
            if !sleeping { scopePreference }
            #endif
        }.accessibilityElement(children: .contain).accessibilityIdentifier("gn-preferences")
    }
    private var alarmPreference: some View {
        Button { change { $0.alarm.toggle(); $0.alarmTouched = true } } label: { row(c("alarm"), value.alarm ? c("on") : c("off")) }
            .disabled(value.wake == nil).focused($focus, equals: .alarm).accessibilityIdentifier("gn-alarm")
            .accessibilityLabel(c("alarm") + ", " + (value.alarm ? c("on") : c("off")))
            #if os(tvOS)
            .onMoveCommand { if $0 == .left || $0 == .right, valueInputAllowed() { change { $0.alarm.toggle(); $0.alarmTouched = true } } }
            #endif
    }
    private var soundPreference: some View {
        Button { toggleSound() } label: {
            row(c(PlatformSize.current == .watch ? "sound_short" : "sound"), value.sound == "Off" ? c("off") : c("on"), subtitle: value.sound == "Off" ? nil : snapshot.roleConfig["roles"]["sleep_sound_on"].string == "screens" ? c("sound_here") : value.sound)
        }.focused($focus, equals: .sound).accessibilityIdentifier("gn-sound")
            .accessibilityLabel(c("sound") + ", " + value.sound + ", " + (value.sound == "Off" ? c("off") : c("on")))
            #if os(tvOS)
            .onMoveCommand { if $0 == .left || $0 == .right, valueInputAllowed() { toggleSound() } }
            #endif
    }
    @ViewBuilder private var scopePreference: some View {
        if let label = snapshot.powerLabelKey {
            if snapshot.supportsScope {
                Button { change { $0.scope = $0.scope == "house" ? "bedroom" : "house" } } label: { row(c(label), value.scope == "house" ? c("whole_house") : c("bedroom_only")) }
                    .focused($focus, equals: .scope).accessibilityIdentifier("gn-power")
                    #if os(tvOS)
                    .onMoveCommand { if $0 == .left || $0 == .right, valueInputAllowed() { change { $0.scope = $0.scope == "house" ? "bedroom" : "house" } } }
                    #endif
            } else { Text(c(label) + " · " + c("whole_house")).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12).accessibilityIdentifier("gn-power-plain") }
        }
    }
    private var primary: some View {
        VStack(spacing: 6) {
            Button(sleeping ? c("wake_now") : c("title")) { press() }
                .font(PlatformSize.current == .tv ? .system(size: 40, weight: .semibold) : .headline).frame(maxWidth: .infinity, minHeight: PlatformSize.current == .tv ? 96 : 52)
                .focused($focus, equals: .primary).disabled(pending).accessibilityIdentifier("gn-go")
                .accessibilityLabel(sleeping ? c("wake_now") : c("go_label", ["power": snapshot.powerLabelKey.map { c($0) } ?? "", "sound": value.sound, "alarm": value.alarm ? value.wake.map { ClockPreferences.time($0) } ?? c("off") : c("off")]))
            if model.home.canBackToBed {
                button(c("back_to_bed"), id: "gn-back-to-bed") { if !preview { Task { await model.home.backToBed() } } }
            }
            if !snapshot.connected { Text(c("offline")).font(.footnote).foregroundStyle(labelInk).accessibilityIdentifier("gn-offline") }
        }
    }
    private var moreButton: some View {
        Button(more ? c("fewer") : c("more")) {
            #if os(watchOS)
            watchMore = true
            #else
            more.toggle(); if more { Task { await Task.yield(); focus = firstMoreFocus } } else { focus = .more }
            #endif
        }.frame(maxWidth: .infinity, minHeight: 44).focused($focus, equals: .more)
            .accessibilityLabel(more ? c("expanded") : c("collapsed")).accessibilityIdentifier("gn-more")
    }
    private func row(_ title: String, _ value: String, subtitle: String? = nil) -> some View {
        Group {
            if typeSize.isAccessibilitySize || PlatformSize.current == .watch {
                VStack(alignment: .leading, spacing: 4) { Text(title); Text(value).fontWeight(.semibold); if let subtitle { Text(subtitle).font(.caption).foregroundStyle(labelInk) } }
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 4) { Text(title); if let subtitle { Text(subtitle).font(.caption).foregroundStyle(labelInk) } }
                    Spacer(minLength: 12); Text(value).fontWeight(.semibold)
                }
            }
        }
        .font(PlatformSize.current == .tv ? .system(size: 40) : .body)
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, minHeight: PlatformSize.current == .tv ? 96 : 44, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 4).accessibilityElement(children: .combine)
    }
    private func button(_ text: String, id: String, subtitle: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { row(text, "", subtitle: subtitle) }.accessibilityIdentifier(id).focused($focus, equals: .detail(id.replacingOccurrences(of: "gn-", with: "")))
        #if os(tvOS)
        .onMoveCommand { direction in
            guard direction == .left || direction == .right else { return }
            guard valueInputAllowed() else { return }
            let delta = direction == .left ? -1 : 1
            switch id {
            case "gn-sound-choice": cycleSound(delta)
            case "gn-who": changeWho(delta)
            case "gn-look": model.screen.nightLook = model.screen.nightLook == "clock" ? "black" : "clock"
            case "gn-volume-down", "gn-volume-up": changeVolume(Double(delta * 2))
            default: if direction == .left { focus = .more }
            }
        }
        #endif
    }
    private func group<V: View>(_ key: String, @ViewBuilder content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(c(key)).font(.headline).foregroundStyle(labelInk).accessibilityAddTraits(.isHeader); content() }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10).accessibilityElement(children: .contain).accessibilityIdentifier("gn-group-" + key)
    }
    private var firstMoreFocus: Field {
        if sleeping { return .detail("who") }
        if (value.changed(from: snapshot) || snapshot.changedForDay) && snapshot.weeklyWake != nil { return .detail("weekly") }
        if model.agenda.firstEvent(on: snapshot.day) != nil { return .detail("first-event") }
        if snapshot.quickTime(weekend: false) != nil { return .detail("weekday") }
        if snapshot.quickTime(weekend: true) != nil { return .detail("weekend") }
        return .detail("who")
    }
    private var moreOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            wakeOptions
            soundOptions
            houseOptions
            screenOptions
            tryOptions
            group("alarm_settings") { button(c("alarm_settings"), id: "gn-alarm-settings", subtitle: c("alarm_settings_sub")) { editor = .settings } }
            #if os(watchOS)
            group("last_night") { GoodnightLogView(latestOnly: true).accessibilityIdentifier("gn-last-night"); SleepTile() }
            #endif
        }.accessibilityElement(children: .contain).accessibilityIdentifier("gn-more-content")
    }
    private var wakeOptions: some View {
        group("wake") {
            #if os(watchOS)
            scopePreference
            #endif
            button(c("weekly", ["time": snapshot.weeklyWake.map { ClockPreferences.time($0) } ?? c("unavailable")]), id: "gn-weekly") {
                change { $0.wake = snapshot.weeklyWake; $0.useWeekly = true; $0.alarm = snapshot.weeklyWake.map { snapshot.weeklyAlarm(on: $0) } ?? false; $0.alarmTouched = false }
            }.disabled(sleeping || !(value.changed(from: snapshot) || snapshot.changedForDay) || snapshot.weeklyWake == nil)
            if let event = model.agenda.firstEvent(on: snapshot.day) {
                let at = event.start.addingTimeInterval(-90 * 60)
                button(c("before_event", ["time": ClockPreferences.time(at)]), id: "gn-first-event", subtitle: event.title + " · " + ClockPreferences.time(event.start)) { change { $0.wake = at; $0.useWeekly = false } }.disabled(sleeping)
            }
            if let time = snapshot.quickTime(weekend: false) { button(c("weekday", ["time": time.label]), id: "gn-weekday") { pick(time) }.disabled(sleeping) }
            if let time = snapshot.quickTime(weekend: true) { button(c("weekend", ["time": time.label]), id: "gn-weekend") { pick(time) }.disabled(sleeping) }
            whoAndUpBy
            if model.home.wakeControlsAvailable { button(WakeCopy.text("wake.delay"), id: "gn-delay-more") { showDelay = true } }
            button(c("schedule"), id: "gn-schedule", subtitle: model.home.bedtimeSummary(wake: value.wake)) { editor = .schedule }
        }
    }
    private var whoAndUpBy: some View {
        let day = HAClient.weekdays[snapshot.calendar.component(.weekday, from: snapshot.day) - 1]
        let who = model.home.crew(for: day)
        return VStack(spacing: 8) {
            button(c("who") + " · " + (["both", "everyone"].contains(who.rawValue) && RolesStore.current.people.count == 2 ? c("both") : who.label), id: "gn-who") {
                changeWho(1)
            }
            Text(c("every_day", ["day": day.capitalized])).font(.caption).foregroundStyle(labelInk)
            HStack {
                Button("−") { changeUpBy(-15) }.frame(minWidth: 44, minHeight: 44).accessibilityLabel(c("earlier"))
                Text(c("up_by") + " · " + model.home.upBy(for: day)).frame(maxWidth: .infinity).accessibilityIdentifier("gn-up-by")
                Button("+") { changeUpBy(15) }.frame(minWidth: 44, minHeight: 44).accessibilityLabel(c("later"))
            }
        }.disabled(!snapshot.connected || preview)
    }
    private var soundOptions: some View {
        group("sound") {
            button(c("sound_choice") + " · " + value.sound, id: "gn-sound-choice") {
                cycleSound(1)
            }.disabled(snapshot.sounds.isEmpty)
            if model.home.sonosVolume != nil {
                HStack { button("−", id: "gn-volume-down") { changeVolume(-2) }; Text(c("volume") + " · " + model.home.sonosVolumeLabel).accessibilityIdentifier("gn-volume"); button("+", id: "gn-volume-up") { changeVolume(2) } }
            } else { Text(c("volume") + " · " + c("device_volume")).accessibilityIdentifier("gn-volume") }
            if model.home.entities[role: RolesStore.current.roles.sleep_speaker]?["is_volume_muted"].bool == true {
                button(c("unmute"), id: "gn-unmute") { if !preview { Task { await model.home.sleepSpeaker("volume_mute", data: ["is_volume_muted": false]) } } }
            }
        }
    }
    private var houseOptions: some View {
        group("house") {
            if let line = thermostatLine { row(c("thermostat"), line).accessibilityIdentifier("gn-thermostat") }
            if !GoodnightPolicy.goodnightClimateInConfirmation, RolesStore.current.roles.thermostat != nil {
                button(c("cabin_climate"), id: "gn-cabin-climate") { editor = .cabinClimate }
            }
            if RolesStore.current.roles.thermostat != nil && RolesStore.current.modules.comfort_schedule { button(c("comfort"), id: "gn-comfort") { editor = .comfort } }
        }
    }
    private var screenOptions: some View {
        group("screen") {
            button(c("when_woken") + " · " + (model.screen.nightLook == "clock" ? c("night_clock") : c("black")), id: "gn-look") { model.screen.nightLook = model.screen.nightLook == "clock" ? "black" : "clock" }
            #if os(watchOS)
            button(c("time_format"), id: "gn-time-format", subtitle: ClockPreferences.shared.deviceOverride.label) { editor = .clock }
            #endif
        }
    }
    private var tryOptions: some View {
        group("try") {
            button(c("try_night"), id: "gn-preview-night") { router.previewNight = true; onDone() }
            button(c("try_alarm"), id: "gn-preview-alarm") { router.alarmAt = nil; router.sheet = .sequence }
        }
    }
    private var thermostatLine: String? {
        guard RolesStore.current.roles.thermostat != nil, RolesStore.current.modules.smart_comfort || RolesStore.current.modules.comfort_schedule else { return nil }
        if model.home.smartComfort.state == "fresh_air" { return c("fresh_air") }
        if model.home.entities[role: RolesStore.current.roles.thermostat]?.state == "off" { return c("stays_off") }
        guard RolesStore.current.modules.comfort_schedule, snapshot.entity("comfort_schedule")?.isOn == true, let target = snapshot.entity("temp_night").flatMap({ Double($0.state) }), target.isFinite else { return nil }
        return c("night_temperature", ["temperature": String(format: "%g", target)])
    }
    private var confirmationLines: [(String, String)] { GoodnightConfirmation.lines(snapshot: snapshot, draft: value, thermostat: thermostatLine) }
    private var confirmationView: some View {
        ScrollView {
            VStack(spacing: 10) {
                if result != false {
                    ForEach(Array(confirmationLines.enumerated()), id: \.offset) { index, line in row(line.0, line.1).accessibilityIdentifier("gn-confirm-line-" + String(index)) }
                }
                if result == false {
                    Text(c("refused")).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("gn-refused")
                    button(c("done"), id: "gn-refused-done", action: finish)
                }
                if !snapshot.connected { Text(c("offline")) }
                if result != nil, GoodnightPolicy.goodnightClimateInConfirmation, holdClimate {
                    GoodnightComfortLine().accessibilityIdentifier("gn-climate-held")
                    button(c("done"), id: "gn-done", action: finish)
                }
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("gn-confirmation")
    }
    @ViewBuilder private func editorView(_ item: Editor) -> some View {
        switch item {
        case .time: GoodnightTimePicker(date: value.wake ?? snapshot.day, ink: ink, background: background) { pick($0) }
        case .schedule: SleepScheduleView()
        case .comfort: ScrollView { ClimatePreferencesView().padding() }
        case .settings: ScrollView { WakeSettingsView().padding() }
        case .clock: ScrollView { ClockSettingsView().padding() }
        case .cabinClimate:
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(c("cabin_climate")).font(.headline)
                    GoodnightComfortLine().accessibilityIdentifier("cabin-climate-choices")
                    Button(c("close")) { editor = nil }.frame(minHeight: 44)
                }.padding()
            }
        }
    }
    private func refreshSnapshot() {
        guard !pending, !confirmation else { return }
        let selected = value, fresh = model.home.goodnightSnapshot(now: now)
        initial = fresh; draft = draftTouched ? selected : GoodnightDraft(fresh)
    }
    private func open() { more = false; if initial == nil { let current = model.home.goodnightSnapshot(now: now); initial = current; draft = GoodnightDraft(current); more = false; openedAt = ProcessInfo.processInfo.systemUptime; focus = .primary } }
    private func editTime() {
        #if os(watchOS)
        if value.wake == nil { change { $0.wake = snapshot.day } }
        editingCrown.toggle()
        if editingCrown {
            // Install the focusable control before requesting Crown focus.
            Task { @MainActor in await Task.yield(); crownFocus = true }
        } else { crownFocus = false }
        #else
        editor = .time
        #endif
    }
    private func pick(_ time: ScheduleTime) { change { $0.wake = snapshot.calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: snapshot.day); $0.useWeekly = false } }
    private func changeUpBy(_ minutes: Int) { guard !preview, let day = model.home.week.first(where: { $0.name == HAClient.weekdays[snapshot.calendar.component(.weekday, from: snapshot.day) - 1] }) else { return }; Task { await model.home.shiftUpBy(day, minutes: minutes) } }
    private func toggleSound() {
        change { $0.toggleSound(last: UserDefaults.standard.string(forKey: "goodnight.sound.last"), options: snapshot.sounds) }
        saveSoundIfSleeping()
    }
    private func changeVolume(_ delta: Double) { guard !preview, let volume = model.home.sonosVolume else { return }; Task { await model.home.setSonosVolume(volume + delta) } }
    private func finish() {
        if embedded { confirmation = false; result = nil; pending = false; initial = nil; draft = nil; draftTouched = false; more = false; open() }
        onDone()
    }
    private func valueInputAllowed() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard GoodnightPolicy.acceptsSelect(openedAt: openedAt, now: now), now - lastValueInput >= 0.15 else { return false }
        lastValueInput = now; return true
    }
    private func changeWho(_ delta: Int) {
        guard !preview else { return }
        let day = HAClient.weekdays[snapshot.calendar.component(.weekday, from: snapshot.day) - 1]
        let choices = model.home.crewOptions(for: day), index = model.home.crewOptions(for: day).firstIndex(of: model.home.crew(for: day)) ?? 0
        guard !choices.isEmpty else { return }
        Task { await model.home.setCrew(choices[(index + delta + choices.count) % choices.count], day: day) }
    }
    private func cycleSound(_ delta: Int) {
        guard !snapshot.sounds.isEmpty else { return }
        let index = snapshot.sounds.firstIndex(of: value.sound) ?? (delta > 0 ? -1 : 0)
        change { $0.sound = snapshot.sounds[(index + delta + snapshot.sounds.count) % snapshot.sounds.count] }
        saveSoundIfSleeping()
    }
    private func saveSoundIfSleeping() {
        guard sleeping && !preview else { return }
        let selected = value.sound
        Task { if await model.home.setSleepSound(selected, volume: nil), selected != "Off" { UserDefaults.standard.set(selected, forKey: "goodnight.sound.last") } }
    }
    #if os(tvOS)
    private func moveFocus(_ delta: Int) {
        let defaultRows: [Field] = sleeping ? (model.home.wakeControlsAvailable ? [.detail("delay")] : []) + [.sound, .primary] + (model.home.canBackToBed ? [.detail("back-to-bed")] : []) + [.more] : [.wake, .alarm, .sound] + (snapshot.supportsScope && snapshot.powerLabelKey != nil ? [.scope] : []) + [.primary] + (model.home.canBackToBed ? [.detail("back-to-bed")] : []) + [.more]
        // Up/down clamps to the first/last default row. SwiftUI's native engine scrolls the second column.
        guard !more, let current = focus, let index = defaultRows.firstIndex(of: current) else { return }
        focus = defaultRows[max(0, min(defaultRows.count - 1, index + delta))]
    }
    #endif
    private func press() {
        guard !pending, GoodnightPolicy.acceptsSelect(openedAt: openedAt, now: ProcessInfo.processInfo.systemUptime) else { return }
        if sleeping { Task { if !preview { await model.home.wake() }; finish() }; return }
        pending = true; confirmation = true
        let plan = model.home.goodnightSnapshot(now: now), selected = value
        if !plan.connected || preview { result = true; router.previewNight = true }
        else {
            Task {
                let success = await model.home.runGoodnight(plan, draft: selected)
                if result == nil { result = success }
                if success, selected.sound != "Off" { UserDefaults.standard.set(selected.sound, forKey: "goodnight.sound.last") }
            }
        }
        Task {
            try? await Task.sleep(for: .seconds(GoodnightPolicy.confirmationSeconds))
            if result == nil { result = false }
            pending = false
            if result == true && !holdClimate { finish() }
        }
    }
}
private enum PlatformSize { case phone, watch, tv
    static var current: Self {
        #if os(watchOS)
        .watch
        #elseif os(tvOS)
        .tv
        #else
        .phone
        #endif
    }
}
private struct GoodnightButtonStyle: ButtonStyle {
    let night: Bool; let ink: Color; let border: Color; let fill: Color; let increased: Bool
    func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration, night: night, ink: ink, border: border, fill: fill, increased: increased) }
    private struct Inner: View {
        let configuration: ButtonStyleConfiguration
        let night: Bool; let ink: Color; let border: Color; let fill: Color; let increased: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label.padding(.horizontal, 4).frame(minHeight: 44).contentShape(Rectangle())
                .background(night ? Color.black : fill, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(focused && night ? Color(hex: increased ? "9a4428" : "7d3522") : focused ? ink : border, lineWidth: focused || configuration.isPressed ? 3 : 1))
                .foregroundStyle(ink)
        }
    }
}
private struct GoodnightTimePicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var hour: Int; @State private var minute: Int
    let ink: Color; let background: Color; let apply: (ScheduleTime) -> Void
    init(date: Date, ink: Color, background: Color, apply: @escaping (ScheduleTime) -> Void) {
        let calendar = ClockPreferences.shared.calendar
        _hour = State(initialValue: calendar.component(.hour, from: date)); _minute = State(initialValue: calendar.component(.minute, from: date))
        self.ink = ink; self.background = background; self.apply = apply
    }
    var body: some View {
        VStack(spacing: 18) {
            Text(GoodnightCopy.text("wake")).font(.headline)
            Picker(GoodnightCopy.text("hour"), selection: $hour) { ForEach(0..<24) { Text(ClockPreferences.parts(hour: $0, minute: 0).text).foregroundStyle(ink).tag($0) } }
            Picker(GoodnightCopy.text("minute"), selection: $minute) { ForEach(0..<60) { Text(String(format: "%02d", $0)).foregroundStyle(ink).tag($0) } }
            Button(GoodnightCopy.text("apply")) { if let time = ScheduleTime(hour: hour, minute: minute) { apply(time); dismiss() } }.frame(minHeight: 44)
            Button(GoodnightCopy.text("close")) { dismiss() }.frame(minHeight: 44)
        }.padding().foregroundStyle(ink).background(background.ignoresSafeArea()).preferredColorScheme(.dark)
    }
}
