import SwiftUI
import FlightDayCore

/// The Launch Alarm animation: countdown → ignition → liftoff → morning briefing.
/// Drawn with Canvas so it is identical (and cheap) on phone, wall iPad, Mac, Apple TV and Watch.
public struct LaunchSequenceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    @Environment(\.calm) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var dawnBrightness = ScreenDawnBrightness()
    @State private var alarmAudio = ScreenAlarmAudio()
    let countdown: Double
    let launchAt: Date?
    var onSnooze: (() -> Void)?
    var onScrub: (() -> Void)?
    var onUp: (() -> Void)?
    var onAdvance: (() -> Void)?
    var onLaunchNow: (() -> Void)?
    var onDone: () -> Void
    @State private var start = Date.now
    @State private var skipped = false
    @State private var showingWakeControls = false
    @State private var controlsUntil = Date.distantPast
    @State private var controlsShown = false
    private var stripVisible: Bool {
        #if os(tvOS)
        onScrub == nil || !countingDown || controlsShown
        #else
        true
        #endif
    }
    @FocusState private var focus: Control?
    @FocusState private var sceneFocused: Bool
    enum Control { case snooze, scrub, up, advance, launchNow, delayWake }

    /// Preview: counts down from `countdown` seconds. Alarm: pass `launchAt` — the scene fades up from black over the ten
    /// minutes before it (stars, then the pad, then the ignition glow) and lifts off exactly then.
    public init(countdown: Double = 10, launchAt: Date? = nil, onSnooze: (() -> Void)? = nil, onScrub: (() -> Void)? = nil,
                onUp: (() -> Void)? = nil, onAdvance: (() -> Void)? = nil, onLaunchNow: (() -> Void)? = nil, onDone: @escaping () -> Void) {
        self.countdown = launchAt == nil ? countdown : 600
        self.launchAt = launchAt; self.onSnooze = onSnooze; self.onScrub = onScrub; self.onUp = onUp; self.onDone = onDone
        self.onAdvance = onAdvance; self.onLaunchNow = onLaunchNow
    }

    private var countingDown: Bool {
        guard let launchAt, !skipped else { return false }
        return DisplayClock.now.timeIntervalSince(launchAt) < ascentLength - 1
    }

    // Timeline in seconds relative to T-0.
    private let ignitionAt = -3.0, ascentLength = 6.0

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: skipped)) { ctx in
            let clock = DemoHouse.enabled ? DisplayClock.now : ctx.date
            let tt = skipped ? ascentLength + 1 : (launchAt.map { clock.timeIntervalSince($0) } ?? ctx.date.timeIntervalSince(start) - countdown)
            ZStack {
                #if os(iOS) || os(tvOS)
                if onScrub != nil, tt < ascentLength - 1 {
                    VStack(spacing: 0) {
                        ZStack {
                            #if os(tvOS)
                            NativeLaunchScene(seconds: tt, layer: .illustration)
                                .ignoresSafeArea(edges: [.top, .leading, .trailing])
                            #else
                            NativeLaunchScene(seconds: tt).ignoresSafeArea(edges: [.top, .leading, .trailing])
                            #endif
                            overlay(tt)
                        }
                        .clipped()
                        alarmControls(tt, inPanel: true)
                            .padding(.horizontal, 20 * u)
                            .padding(.top, 12 * u)
                            .frame(maxWidth: .infinity)
                            .background(Color(hex: "0b0d16"))
                    }
                    #if os(tvOS)
                    .background {
                        // Only the sky crosses overscan insets; illustration and UI retain their reserved safe layout.
                        NativeLaunchScene(seconds: tt, layer: .sky).ignoresSafeArea()
                    }
                    #endif
                } else {
                    NativeLaunchScene(seconds: tt).ignoresSafeArea()
                    overlay(tt)
                    alarmControls(tt)
                }
                #elseif os(watchOS)
                if onScrub != nil, tt < ascentLength - 1 {
                    watchAlarm(tt)
                } else {
                    NativeLaunchScene(seconds: tt).ignoresSafeArea()
                    overlay(tt)
                    alarmControls(tt)
                }
                #else
                NativeLaunchScene(seconds: tt).ignoresSafeArea()
                overlay(tt)
                alarmControls(tt)
                #endif
                if tt > ascentLength - 1 {
                    BriefingView(onSnooze: model.home.alarmIsUp ? nil : onSnooze,
                                 onUp: onUp,
                                 until: launchAt.map { model.home.briefingDuration.end(wake: model.home.briefingWake(fallback: $0)) }, onDone: onDone)
                        .opacity(min(1, max(0, tt - (ascentLength - 1))))
                }
            }
            .background(Color.black)
        }
        .task(id: "\(launchAt?.timeIntervalSince1970 ?? 0)-\(scenePhase == .active)-\(skipped)") {
            defer { dawnBrightness.restore(); alarmAudio.stop() }
            guard let launchAt, onScrub != nil, !skipped, scenePhase == .active else { return }
            while !Task.isCancelled {
                let seconds = DisplayClock.now.timeIntervalSince(launchAt)
                let duration = model.home.audioEvent?.duration ?? model.home.alarmContext?.duration ?? countdown
                let active = seconds < ascentLength && !model.home.alarmIsUp
                dawnBrightness.update(progress: 1 + seconds / max(1, duration), active: active)
                let allowed = model.home.audioEvent?.playsAudio(on: model.screen.wakeScreenID) == true
                    && !model.home.alarmIsUp && ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1"
                alarmAudio.update(seconds: seconds, allowed: allowed)
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
        .onDisappear { dawnBrightness.restore(); alarmAudio.stop() }
        .contentShape(Rectangle())
        .onTapGesture { if onScrub == nil, !skipped { skipped = true } else { showControls(); focus = .snooze } }
        #if os(tvOS)
        .onPlayPauseCommand { if onScrub != nil { onSnooze?() } else { skipped = true } }
        .focusable(onScrub != nil && focus == nil)
        .focused($sceneFocused)
        .defaultFocus($sceneFocused, true)
        .onMoveCommand { direction in
            // The scene owns swipes only while its buttons have no focus. Inside the strip,
            // the native focus engine owns all arrows, including Right.
            if let focus {
                showControls()
                if direction == .up, [.snooze, .scrub, .up].contains(focus), model.home.wakeControlsAvailable {
                    self.focus = .delayWake; return
                }
                if direction == .up, [.snooze, .scrub, .up, .delayWake].contains(focus) {
                    self.focus = nil; sceneFocused = true
                }
                return
            }
            let wasVisible = stripVisible
            showControls()
            guard wasVisible else {
                // Finish this directional event before assigning the default button, so the same
                // Right press cannot reveal the strip and also move from Snooze onto Scrub.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    if controlsShown { focus = .snooze }
                }
                return
            }
            if direction == .right, let launchAt, launchAt > .now { onAdvance?() }
            else { focus = .snooze }
        }
        .task(id: controlsUntil) {
            guard controlsShown else { return }
            try? await Task.sleep(for: .seconds(max(0, controlsUntil.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            controlsShown = false; focus = nil; sceneFocused = true
        }
        .onChange(of: focus) { _, _ in if controlsShown { controlsUntil = .now.addingTimeInterval(10) } }
        .task {
            // Wait for the alarm to replace the dashboard's focus environment before taking focus.
            guard onScrub != nil else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { sceneFocused = true }
        }
        .onLongPressGesture(minimumDuration: 1.2) { if countingDown { onScrub?() } else { onUp?() } }
        #endif
        #if os(tvOS) || os(macOS)
        .onExitCommand { if onScrub != nil, !model.home.alarmIsUp { onSnooze?() } else { onDone() } }
        #endif
        .onAppear {
            #if !os(tvOS)
            if onScrub != nil { focus = onSnooze != nil ? .snooze : .scrub }
            #endif
        }
        .accessibilityAction(named: "Skip to briefing") { if onScrub == nil { skipped = true } }
    }

    #if os(watchOS)
    /// One layout column. Native ScrollView gives the Digital Crown the full alarm, without overlay controls.
    private func watchAlarm(_ seconds: Double) -> some View {
        GeometryReader { geometry in
            ScrollView(.vertical) {
                VStack(spacing: 6) {
                    HStack {
                        Spacer(minLength: 4)
                        DemoHouseChip(compact: true)
                    }
                    Text("LAUNCH SEQUENCE").ofont(.eyebrow, .semibold).foregroundStyle(t.org)
                        .lineLimit(1).minimumScaleFactor(0.5).accessibilityIdentifier("watch-launch-title")
                    Text(countdownLabel(seconds)).ofont(.clockAlarm).foregroundStyle(t.fg2)
                        .lineLimit(1).minimumScaleFactor(0.1).frame(maxWidth: .infinity)
                        .accessibilityIdentifier("launch-countdown")
                    if case .snoozeDenied = model.home.wallEvent?.action {
                        Text("No more snoozes — the deadline is too close").ofont(.chip).multilineTextAlignment(.center)
                    } else if model.home.wallEvent?.final == true {
                        Text("Final snooze used").ofont(.chip)
                    }
                    if let onSnooze {
                        Button(action: onSnooze) {
                            Label("Snooze", systemImage: "zzz").ofont(.secondary, .semibold)
                                .frame(maxWidth: .infinity, minHeight: 32)
                        }
                        .buttonStyle(OButtonStyle(prominent: true))
                        .accessibilityLabel(model.home.snoozeLabel).accessibilityIdentifier("launch-action-snooze")
                    }
                    if let onScrub {
                        AlarmHoldButton("Scrub", symbol: "xmark", subtitle: ThemeCopy.text("alarm.scrub.subtitle"), fullWidth: true, action: onScrub)
                            .accessibilityLabel(ThemeCopy.text("alarm.scrub.subtitle.a11y"))
                            .accessibilityIdentifier("launch-action-scrub")
                    }
                    watchSecondaryActions(seconds)
                    // Below the actions, with its own viewport; no controls are drawn over the illustration.
                    NativeLaunchScene(seconds: seconds).frame(height: 160).clipped().accessibilityHidden(true)
                }
                .frame(width: max(1, geometry.size.width - 16))
                .padding(.horizontal, 8).padding(.vertical, 4)
            }
            .accessibilityIdentifier("watch-alarm-scroll")
        }
        .background(Color(hex: "0b0d16"))
    }
    private func watchSecondaryActions(_ seconds: Double) -> some View {
        VStack(spacing: 6) {
            if seconds < 0 {
                if let onAdvance {
                    Button(action: onAdvance) { Text("−1 min").ofont(.secondary, .semibold).frame(maxWidth: .infinity, minHeight: 32) }
                        .buttonStyle(OButtonStyle()).accessibilityLabel("Advance one minute").accessibilityIdentifier("launch-action-advance")
                }
                if let onLaunchNow {
                    Button(action: onLaunchNow) { Text("Launch now").ofont(.secondary, .semibold).frame(maxWidth: .infinity, minHeight: 32) }
                        .buttonStyle(OButtonStyle()).accessibilityIdentifier("launch-action-now")
                }
            }
            if let onUp {
                if model.home.alarmContext?.final == true, seconds >= 0 {
                    AlarmHoldButton("I'm up", symbol: "sun.max", fullWidth: true, action: onUp).accessibilityIdentifier("launch-action-up")
                } else {
                    Button(action: onUp) { Label("I'm up", systemImage: "sun.max").ofont(.secondary, .semibold).frame(maxWidth: .infinity, minHeight: 32) }
                        .buttonStyle(OButtonStyle()).accessibilityLabel("I'm up. Ends the alarm and shows the briefing")
                        .accessibilityIdentifier("launch-action-up")
                }
            }
            if let deadline = model.home.alarmContext?.deadline {
                TimeText("Up by \(Fmt.time(deadline)) · \(ClockPreferences.inline(model.home.alarmContext?.deadlineReasonText ?? ""))")
                    .ofont(.chip).foregroundStyle(t.fg).multilineTextAlignment(.center)
            }
        }
    }
    #endif

    private func countdownLabel(_ seconds: Double) -> String {
        launchAt.map { Countdown.label(to: $0, now: DisplayClock.now, alarm: true) } ?? "T-" + String(format: "%02d:%02d", max(0, Int(-seconds)) / 60, max(0, Int(-seconds)) % 60)
    }

    private func showControls() { controlsShown = true; controlsUntil = .now.addingTimeInterval(10) }

    /// Snooze and Scrub under the countdown. They stay readable while the scene is still dark.
    @ViewBuilder private func alarmControls(_ tt: Double, inPanel: Bool = false) -> some View {
        if let onScrub, tt < ascentLength - 1, stripVisible {
            #if os(watchOS)
            let compact = true
            #else
            let compact = false
            #endif
            VStack(spacing: 8 * u) {
                if !inPanel { Spacer() }
                #if os(iOS)
                WakeControlEntry(compact: true)
                #elseif os(tvOS)
                if model.home.wakeControlsAvailable {
                    Button { showingWakeControls = true } label: {
                        Text("Delay wake").frame(minWidth: 220, minHeight: 64).contentShape(Rectangle())
                    }
                        .buttonStyle(NightButtonStyle(tint: Color(hex: "b8665a"))).focused($focus, equals: .delayWake)
                        .foregroundStyle(Color(hex: "b8665a")).accessibilityIdentifier("alarm-wake-delay-open")
                        .sheet(isPresented: $showingWakeControls) { WakeDelaySheet().preferredColorScheme(.dark) }
                }
                #endif
                if case .snoozeDenied = model.home.wallEvent?.action {
                    Text("No more snoozes — the deadline is too close").ofont(.chip, .medium).foregroundStyle(t.org).multilineTextAlignment(.center)
                } else if model.home.wallEvent?.final == true {
                    Text("Final snooze used").ofont(.chip, .medium).foregroundStyle(t.org)
                }
                FlowLayout(spacing: (compact ? 6 : 10) * u) {
                    if let onSnooze {
                        Button(action: onSnooze) { Label(compact ? "Snooze" : model.home.snoozeLabel, systemImage: "zzz").ofont(.secondary, .semibold).labelStyle(.titleAndIcon).obuttonLabel(u) }
                            .buttonStyle(OButtonStyle(prominent: true))
                            .focused($focus, equals: .snooze)
                            .accessibilityLabel(model.home.snoozeLabel)
                            .accessibilityIdentifier("launch-action-snooze")
                    }
                    VStack(spacing: 4) {
                        #if os(iOS) || os(tvOS)
                        AlarmHoldButton("Scrub", symbol: "xmark", subtitle: ThemeCopy.text("alarm.scrub.subtitle"), action: onScrub)
                            .focused($focus, equals: .scrub)
                            .accessibilityLabel(ThemeCopy.text("alarm.scrub.subtitle.a11y"))
                            .accessibilityIdentifier("launch-action-scrub")
                        #else
                        AlarmHoldButton("Scrub", symbol: "xmark", action: onScrub)
                            .focused($focus, equals: .scrub)
                            .accessibilityLabel(ThemeCopy.text("alarm.scrub.subtitle.a11y"))
                        Text(ThemeCopy.text("alarm.scrub.subtitle")).ofont(.chip)
                        #endif
                    }
                    if let onUp {
                        if model.home.alarmContext?.final == true, tt >= 0 {
                            AlarmHoldButton("I'm up", symbol: "sun.max", action: onUp).focused($focus, equals: .up).accessibilityIdentifier("launch-action-up")
                        } else {
                            Button(action: onUp) { Label("I'm up", systemImage: "sun.max").ofont(.secondary, .semibold).iconOnly(compact).obuttonLabel(u) }
                                .buttonStyle(OButtonStyle())
                                .focused($focus, equals: .up).accessibilityIdentifier("launch-action-up")
                                .accessibilityLabel("I'm up. Ends the alarm and shows the briefing")
                        }
                    }
                }
                if tt < 0 {
                    HStack(spacing: 10 * u) {
                        if let onAdvance {
                            Button(action: onAdvance) { Text("−1 min").ofont(.secondary, .semibold).obuttonLabel(u) }
                                .buttonStyle(OButtonStyle()).focused($focus, equals: .advance).accessibilityLabel("Advance one minute").accessibilityIdentifier("launch-action-advance")
                        }
                        if let onLaunchNow {
                            Button(action: onLaunchNow) { Text("Launch now").ofont(.secondary, .semibold).obuttonLabel(u) }
                                .buttonStyle(OButtonStyle()).focused($focus, equals: .launchNow).accessibilityIdentifier("launch-action-now")
                        }
                    }
                }
                if let deadline = model.home.alarmContext?.deadline {
                    TimeText("Up by \(Fmt.time(deadline)) · \(ClockPreferences.inline(model.home.alarmContext?.deadlineReasonText ?? ""))")
                        .ofont(.chip).foregroundStyle(t.fg).multilineTextAlignment(.center)
                }
                #if os(tvOS)
                Text("Back / Play-Pause: Snooze · Up to scene, then right: −1 min · arrows in controls: move · hold Scrub to call off the morning").ofont(.eyebrow).foregroundStyle(t.mut)
                #elseif !os(watchOS)
                Text("Hold Scrub to call off the morning").ofont(.eyebrow).foregroundStyle(t.mut)
                #endif
            }
            .padding(.bottom, 14 * u)
            .opacity(min(1, max(0, (ascentLength - 1) - tt)) * max(0.6, min(1, (tt + 600) / 120)))
        }
    }

    @ViewBuilder private func overlay(_ seconds: Double) -> some View {
        if seconds < ascentLength - 1 {
            #if os(iOS) || os(tvOS)
            GeometryReader { geometry in
                #if os(iOS)
                let width: CGFloat? = horizontalSizeClass == .compact ? max(1, geometry.size.width - 40 * u) : nil
                #else
                let width: CGFloat? = nil
                #endif
                countdownOverlay(seconds, width: width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    #if DEBUG
                    .overlay(alignment: .topLeading) {
                        if ProcessInfo.processInfo.environment["FD_CAPTURE_ALARM_LAYOUT"] == "1" {
                            AlarmLayoutProbe(id: "launch-countdown-safe-frame", label: "Countdown safe area")
                                .frame(width: max(1, geometry.size.width - 40 * u), height: geometry.size.height)
                                .offset(x: 20 * u)

                        }
                    }
                    #endif
            }
            #else
            countdownOverlay(seconds, width: nil)
            #endif
        }
    }

    private func countdownOverlay(_ seconds: Double, width: CGFloat?) -> some View {
            VStack(spacing: 8) {
                Text(seconds < -3 ? "LAUNCH SEQUENCE" : seconds < 0 ? "IGNITION" : "LIFTOFF").ofont(.secondary, .semibold).tracking(5).foregroundStyle(t.org)
                Text(countdownLabel(seconds))
                    .ofont(.clockAlarm).foregroundStyle(t.fg2).lineLimit(1).minimumScaleFactor(width == nil ? 0.5 : 0.1)
                    .frame(width: width)
                    .accessibilityIdentifier("launch-countdown")
                if let deadline = model.home.alarmContext?.deadline { TimeText("up by \(Fmt.time(deadline))").ofont(.secondary).foregroundStyle(t.fg) }
                if model.home.entities[role: RolesStore.current.roles.sleep_speaker]?["is_volume_muted"].bool == true { Text("Speaker muted · the lights will still rise").ofont(.chip).foregroundStyle(t.org) }
                Spacer()
            }.padding(.top, 28 * u).allowsHitTesting(false)
    }
}

private extension View {
    /// Icon only on the Watch, where three labelled buttons do not fit; title and icon elsewhere.
    @ViewBuilder func iconOnly(_ on: Bool) -> some View {
        if on { labelStyle(.iconOnly) } else { labelStyle(.titleAndIcon) }
    }
}
