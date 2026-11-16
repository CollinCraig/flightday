import SwiftUI
import AVFoundation
import FlightDayCore
#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif

/// What a screen is doing for Sleep & Wake. Driven by the house-wide `omarchy_wall` Home Assistant event and by local buttons.
public enum NightState: Equatable, Sendable {
    case awake
    /// Pure black; optionally loops the sleep sound.
    case night(sound: String, soundURL: URL?, volume: Double?)
    /// Pure black, no sound.
    case blackout
    /// Launch Alarm: fades up from black and lifts off at this moment.
    case alarm(at: Date)
    /// Snoozed: dark, "Snoozed · liftoff HH:MM"; the one-minute countdown starts at `until`.
    case snoozed(until: Date)

    public var isAwake: Bool { self == .awake }

    /// True while the launch alarm (countdown, liftoff, briefing) or a snooze has this screen.
    public var inAlarm: Bool {
        switch self { case .alarm, .snoozed: true; default: false }
    }

    /// Applies an `omarchy_wall` event (wake v2 semantics, `docs/launch-alarm.md` in the panel project).
    /// `screenID` is this screen's id: a v2 alarm names the screens it is for, and a screen that is not one of them stays
    /// as it is (a living-room TV does not start the bedroom's alarm). `sleepSound` is the night sound Scrub returns to.
    public func applying(_ e: WallEvent, now: Date = .now, screenID: String? = nil, sleepSound: String? = nil) -> NightState {
        let targeted = screenID.map(e.targets) ?? true
        switch e.action {
        case .goodnight(let sound, let url, let volume): return .night(sound: sound, soundURL: url, volume: volume)
        case .backToBed(let sound): return targeted ? .night(sound: sound, soundURL: nil, volume: nil) : self
        case .launchSequence(let at):
            // The same liftoff announced twice (this screen's own countdown, then the house's) must not restart the scene.
            if !e.advanced, case .alarm(let current) = self, abs(current.timeIntervalSince(at)) < 5 { return self }
            if !targeted { return self }
            return .alarm(at: at)
        case .wake:
            // "wake" keeps a running count in step; it never ends the scene or the briefing early.
            return inAlarm ? self : .awake
        case .blackout: return .blackout
        // Scrub calls the alarm off and the house goes back to night (sleep mode stays on).
        case .scrub: return inAlarm ? .night(sound: sleepSound ?? "Off", soundURL: nil, volume: nil) : self
        // I'm up: straight to the briefing (it stays until Done); screens not in the alarm follow sleep mode going off.
        case .up:
            guard targeted else { return self }
            switch self {
            case .alarm(let at) where at.timeIntervalSince(now) > -7: return .alarm(at: now.addingTimeInterval(-7))
            case .snoozed: return .alarm(at: now.addingTimeInterval(-7))
            case .awake where e.launchAt.map({ Calendar.current.isDate($0, inSameDayAs: now) && $0 <= now }) == true:
                return .alarm(at: now.addingTimeInterval(-7))
            default: return self
            }
        // Snooze never puts a screen into night: only a screen in the alarm shows "Snoozed".
        case .snooze(let until): return inAlarm ? .snoozed(until: until) : self
        case .wakeDelayed, .wakeCancelled:
            return inAlarm && e.returnsToNight ? .night(sound: "Off", soundURL: nil, volume: nil) : self
        case .snoozeDenied: return self
        }
    }
}

/// Per-device night look: nothing drawn at all, or a dim StandBy-style red clock.
public enum NightLook: String, CaseIterable, Identifiable, Sendable {
    case black, clock
    public var id: String { rawValue }
    public var label: String { self == .black ? "Pure black" : "Night clock" }
    /// This screen's choice (kept with the rest of its settings).
    @MainActor public static var current: NightLook {
        get { NightLook(rawValue: AppModel.shared.screen.nightLook) ?? .black }
        set { AppModel.shared.screen.nightLook = newValue.rawValue }
    }
}

/// Night mode: a pure-black screen that keeps the device awake and (on Apple TV) loops the sleep sound.
/// Any touch or Siri Remote input shows a dim warm overlay for ten seconds: clock, sound, volume, tomorrow's wake time,
/// the alarm switch and "Wake up now".
public struct NightModeView: View {
    let state: NightState
    var playsSound: Bool
    var onWake: () -> Void
    var preview: Bool

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.uiScale) private var u
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var visibleUntil = Date.distantPast
    @State private var now = Date.now
    @State private var audio = LoopPlayer()
    @FocusState private var focus: Field?
    enum Field { case surface, alarm, wake }

    private let warm = Color(hex: "ff9e64")

    public init(state: NightState, playsSound: Bool, preview: Bool = false, onWake: @escaping () -> Void) {
        self.state = state; self.playsSound = playsSound; self.preview = preview; self.onWake = onWake
    }

    private var sound: (name: String, url: URL?, volume: Double?) {
        if case .night(let s, let url, let v) = state { return (s, url, v) }
        return ("Off", nil, nil)
    }
    private var showing: Bool { now < visibleUntil }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            // The whole screen is one target: a tap / click / Select reveals the overlay.
            Button(action: reveal) { Color.black.frame(maxWidth: .infinity, maxHeight: .infinity) }
                .buttonStyle(BareButtonStyle())
                .focused($focus, equals: .surface)
                .accessibilityLabel("Night mode. Activate to show the clock and wake controls")
            if !showing, model.screen.effectiveNightLook == .clock, state != .blackout { nightClock.allowsHitTesting(false).transition(.opacity) }
            if let message = model.home.wakeNightMessage {
                VStack { Text(message).font(.body).foregroundStyle(ONight.value(contrast == .increased)).multilineTextAlignment(.center).accessibilityIdentifier("wake-night-message"); Spacer() }
                    .padding(.horizontal, 100).padding(.top, 64).allowsHitTesting(false)
            }
            ScreenDimmer(night: true)
            if showing { overlay.transition(.opacity) }
        }
        .animation(.easeInOut(duration: 0.4), value: showing)
        #if os(tvOS)
        .onMoveCommand { _ in reveal() }
        .onPlayPauseCommand { reveal() }
        .onExitCommand { visibleUntil = .distantPast; focus = .surface }
        #endif
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                now = .now
                if !showing, focus != .surface { focus = .surface }
            }
        }
        .onAppear { focus = .surface; keepAwake(true); syncAudio() }
        .onDisappear { audio.stop(); keepAwake(false) }
        .onChange(of: state) { _, _ in syncAudio() }
        .onChange(of: scenePhase) { _, _ in syncAudio() }
        .onChange(of: model.home.wallEvent?.id) { _, _ in syncAudio() }
        .onChange(of: model.home.sleepVolume) { _, _ in syncAudio() }
    }

    private func reveal() {
        now = .now
        visibleUntil = Date.now.addingTimeInterval(10)
    }

    private func syncAudio() {
        let targeted = model.home.contract != 3 || model.home.audioEvent?.playsAudio(on: model.screen.wakeScreenID) == true
        guard playsSound, !preview, targeted, scenePhase == .active, sound.name != "Off",
              ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1", let url = sound.url else { audio.stop(); return }
        audio.play(url.scheme == "demo-sound" ? ScreenAudioAssets.demoSleep : url, volume: 1)
    }

    private func keepAwake(_ on: Bool) {
        #if canImport(UIKit) && !os(watchOS)
        UIApplication.shared.isIdleTimerDisabled = on || KeepAwake.always
        #endif
    }

    /// StandBy-style night clock: deep red on black, nudged a few pixels every 15 minutes. It is dim on purpose (it stays
    /// lit all night in a dark bedroom: 1.8:1). With Increase Contrast switched on it is drawn at the overlay's levels.
    private var nightClock: some View {
        let k = Int(now.timeIntervalSince1970 / 900) % 4
        let alarm = model.home.alarm
        let strong = contrast == .increased
        return VStack(spacing: 10 * u) {
            ClockLabel(ClockPreferences.parts(now)).ofont(.clockAmbient, .bold, mono: true).foregroundStyle(ONight.clock(strong)).minimumScaleFactor(0.4).lineLimit(1)
            if alarm.enabled { TimeText("Wake \(alarm.label)").ofont(.title, .medium).foregroundStyle(ONight.clock(strong)) }
        }
        .offset(x: [0, 3, 3, 0][k], y: [0, 0, 3, 3][k])
        .accessibilityHidden(true)
    }

    /// The overlay is read, not glanced past, so its text meets WCAG AA on black: 5.0:1 for the lines (amber at 68 %),
    /// 3.4:1 for the large clock (red at 72 %). Full strength with Increase Contrast.
    private var overlay: some View {
        Group {
            if preview {
                VStack { ClockLabel(ClockPreferences.parts(now)).font(.largeTitle); Button(GoodnightCopy.text("done"), action: onWake).frame(minHeight: 44) }
                    .foregroundStyle(ONight.value(contrast == .increased)).buttonStyle(NightButtonStyle(tint: ONight.value(contrast == .increased)))
            } else { GoodnightFlow(embedded: true) { visibleUntil = .distantPast } }
        }.accessibilityIdentifier("gn-night-overlay")
    }

}

struct NightButtonStyle: ButtonStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration, tint: tint) }
    struct Inner: View {
        let configuration: Configuration
        let tint: Color
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                // Label 5.2:1 and outline 3.1:1 on black when not focused (WCAG text and control-boundary levels).
                .foregroundStyle(tint)
                .background(tint.opacity(focused ? 0.22 : 0.08), in: Capsule())
                .overlay(Capsule().strokeBorder(tint.opacity(focused ? 0.8 : 0.5), lineWidth: focused ? 2 : 1))
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
        }
    }
}

/// Applies this screen's brightness setting. Apple TV has no brightness control and an iPad's belongs to its owner, so the
/// screen is dimmed in software: a black layer over everything, never fully opaque so the screen stays usable.
public struct ScreenDimmer: View {
    @Environment(AppModel.self) private var model
    var night: Bool
    public init(night: Bool = false) { self.night = night }
    public var body: some View {
        let percent = night ? (model.screen.nightBrightness ?? model.screen.brightness) : model.screen.brightness
        let dim = percent.map { min(0.88, max(0, Double(100 - $0) / 100) * 0.9) } ?? 0
        Color.black.opacity(dim).ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
            .animation(.easeInOut(duration: 0.6), value: dim)
    }
}

public extension ScreenPrefs {
    /// "Stay on": this screen keeps showing the dashboard when the house says goodnight.
    var staysOnAtNight: Bool { nightBehavior == "stay_on" }
    /// The night look after the screen's night behaviour is applied: "Dim" shows the night clock, "Off" is pure black,
    /// otherwise the look chosen for this screen.
    var effectiveNightLook: NightLook {
        switch nightBehavior {
        case "dim": .clock
        case "off": .black
        default: NightLook(rawValue: nightLook) ?? .black
        }
    }
}

/// App-wide "stay awake while frontmost" switch (Apple TV and wall iPads).
public enum KeepAwake {
    public nonisolated(unsafe) static var always = false
    @MainActor public static func apply(_ on: Bool) {
        always = on
        #if canImport(UIKit) && !os(watchOS)
        UIApplication.shared.isIdleTimerDisabled = on
        #endif
    }
}

#if os(watchOS)
/// The Watch never plays the sleep sound.
@MainActor
final class LoopPlayer {
    func play(_ url: URL, volume: Float) {}
    func stop() {}
}
#else
/// Gapless looped playback of one audio URL (sleep sounds).
@MainActor
final class LoopPlayer {
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var url: URL?

    func play(_ url: URL, volume: Float) {
        if self.url != url || player == nil {
            stop()
            #if !os(macOS)
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try? AVAudioSession.sharedInstance().setActive(true)
            #endif
            let item = AVPlayerItem(url: url)
            let p = AVQueuePlayer()
            looper = AVPlayerLooper(player: p, templateItem: item)
            player = p
            self.url = url
            #if DEBUG
            WakeNightEffectAudit.shared.soundChanges += 1
            #endif
            p.play()
        }
        player?.volume = volume
    }

    func stop() {
        #if DEBUG
        if player != nil { WakeNightEffectAudit.shared.soundChanges += 1 }
        #endif
        player?.pause()
        looper = nil
        player = nil
        url = nil
    }
}
#endif

/// The real Launch Alarm: the ten-minute fade-up, liftoff at `at`, then the briefing. During the countdown it offers
/// **Snooze 10 min** (default), deliberate **Scrub** and **I'm up**. Menu/Back snoozes; the briefing offers Snooze
/// and I'm up, then Done. Each action goes to the house (`script.launch_alarm_snooze` / `_scrub` / `_up`) and every screen
/// follows the event. Snooze is left out once the house says no more snoozes fit before the deadline.
public struct LaunchAlarmView: View {
    let at: Date
    var onDismiss: () -> Void
    @Environment(AppModel.self) private var model
    private var reference: Date { model.home.briefingWake(fallback: at) }
    public init(at: Date, onDismiss: @escaping () -> Void) { self.at = at; self.onDismiss = onDismiss }
    public var body: some View {
        LaunchSequenceView(launchAt: at,
                           onSnooze: model.home.canSnooze ? { Task { await model.home.snoozeAlarm() } } : nil,
                           onScrub: { Task { await model.home.scrubAlarm() } },
                           onUp: { Task { await model.home.alarmUp() } },
                           onAdvance: { Task { await model.home.advanceAlarm() } },
                           onLaunchNow: { Task { await model.home.advanceAlarm(launchNow: true) } },
                           onDone: {
                               model.home.dismissBriefing(wake: reference)
                               onDismiss()
                           })
            .task(id: reference) {
                if model.home.alarmIsUp,
                   model.home.briefingWasDismissed(wake: reference) || model.home.briefingDuration.end(wake: reference) <= .now { onDismiss() }
            }
    }
}

/// Between Snooze and the countdown: a dark screen with "Snoozed · liftoff HH:MM", the time left and **Scrub**.
/// If the house has not started the countdown a few seconds after `until` (house unreachable, or no snooze script),
/// this screen starts it itself, so a snooze always ends in a launch.
public struct SnoozedView: View {
    let until: Date
    @Environment(AppModel.self) private var model
    @Environment(\.uiScale) private var u
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var upFocused: Bool
    private let warm = Color(hex: "ff9e64")

    public init(until: Date) { self.until = until }

    private var launchAt: Date { until.addingTimeInterval(WallEvent.snoozeCountdown) }

    public var body: some View {
        let strong = contrast == .increased
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12 * u) {
                Image(systemName: "zzz").font(.system(size: 22 * u, weight: .semibold)).foregroundStyle(warm.opacity(strong ? 1 : 0.68))
                    .accessibilityHidden(true)
                TimeText("Snoozed · liftoff \(Fmt.time(launchAt))").ofont(.title, .semibold).foregroundStyle(warm.opacity(strong ? 1 : 0.8))
                    .multilineTextAlignment(.center).minimumScaleFactor(0.6)
                if let deadline = model.home.alarmContext?.deadline {
                    TimeText("up by \(Fmt.time(deadline)) · \(model.home.alarmContext?.final == true ? "final snooze" : "1 more snooze")").ofont(.secondary).foregroundStyle(warm)
                }
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let left = Int(max(0, until.timeIntervalSince(DemoHouse.enabled ? DisplayClock.now : ctx.date)))
                    Text("countdown in \(left / 60):" + String(format: "%02d", left % 60))
                        .ofont(.secondary, .medium, mono: true).foregroundStyle(warm.opacity(strong ? 0.9 : 0.6))
                }
                HStack(spacing: 10 * u) {
                    VStack(spacing: 4) {
                        AlarmHoldButton("Scrub", symbol: "xmark") { Task { await model.home.scrubAlarm() } }
                            .accessibilityLabel(ThemeCopy.text("alarm.scrub.subtitle.a11y"))
                        Text(ThemeCopy.text("alarm.scrub.subtitle")).ofont(.chip)
                    }
                    Button { Task { await model.home.alarmUp() } } label: {
                        Label("I'm up", systemImage: "sun.max").ofont(.secondary, .semibold).labelStyle(.titleAndIcon).obuttonLabel(u)
                    }
                    .buttonStyle(OButtonStyle())
                    .focused($upFocused)
                    .accessibilityLabel("I'm up. Ends the alarm and shows the briefing")
                }
                .padding(.top, 6 * u)
            }
            .padding(20 * u)
        }
        .accessibilityElement(children: .contain)
        .onAppear { upFocused = true }
        #if os(tvOS)
        // Back stays on this screen (it would otherwise leave the app); Scrub is one press away.
        .onExitCommand { upFocused = true }
        #endif
        .task(id: until) {
            let wait = until.timeIntervalSinceNow + 5
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled else { return }
            guard model.home.client == nil else { return }
            model.home.wallEvent = WallEvent(.launchSequence(at: launchAt))
        }
    }
}

/// The `.sequence` sheet on handheld screens: snoozed, the real alarm, or the preview.
public struct AlarmSheet: View {
    var previewCountdown: Double
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    public init(previewCountdown: Double = 10) { self.previewCountdown = previewCountdown }
    public var body: some View {
        content.interactiveDismissDisabled(router.alarmAt != nil || router.snoozedUntil != nil)
    }
    @ViewBuilder private var content: some View {
        if let until = router.snoozedUntil {
            SnoozedView(until: until)
        } else if let at = router.alarmAt {
            LaunchAlarmView(at: at) { router.alarmAt = nil; router.sheet = nil }
        } else {
            LaunchSequenceView(countdown: previewCountdown) { router.sheet = nil }
        }
    }
}

/// A button that draws only its label — no focus ring, no highlight (night mode and ambient must stay dark on Apple TV).
public struct BareButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}
