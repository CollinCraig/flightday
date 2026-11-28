import SwiftUI
import FlightDayCore
#if os(iOS)
import AVFAudio
#endif

/// Device-only dawn and audio. No HA action, event, speaker or light is reachable here.
public struct StandaloneAlarmView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dawn = ScreenDawnBrightness()
    @State private var player = LoopPlayer()
    @State private var soundStarted = false
    @State private var sting = AlarmStingPlayer()
    @State private var deliveryError: String?
    private let at: Date
    private let preview: Bool
    private let isolated: Bool
    private let onSnooze: (() -> Void)?
    private let done: () -> Void
    public init(at: Date, preview: Bool = false, isolated: Bool = false, onSnooze: (() -> Void)? = nil, done: @escaping () -> Void) {
        self.at = at; self.preview = preview; self.isolated = isolated; self.onSnooze = onSnooze; self.done = done
    }
    public var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = at.timeIntervalSince(context.date)
            let progress = min(1, max(0, 1 - remaining / (preview ? 50 : 60)))
            ZStack {
                Color.black.ignoresSafeArea()
                Color(red: 0.55, green: 0.22, blue: 0.05).opacity(progress * 0.65).ignoresSafeArea()
                VStack(spacing: 24) {
                    Image(systemName: remaining > 0 ? "sun.horizon.fill" : "sun.max.fill").font(.system(size: 72)).foregroundStyle(.orange)
                    Text(remaining > 0 ? "Dawn on this device" : "Good morning").font(.largeTitle.bold())
                    Text(remaining > 0 ? "Liftoff in \(Int(remaining.rounded(.up))) seconds" : "Your day is ready").monospacedDigit()
                    ProgressView(value: progress).tint(.orange).frame(maxWidth: 320)
                    if preview { Text("60-second preview · this device only") }
                    if ScreenAudioAssets.url("morning") == nil { Text("Alarm sound unavailable") }
                    if !preview && remaining <= 0 {
                        Button("Snooze 10 minutes") {
                            Task {
                                let saved = isolated ? true : await StandaloneAlarmDelivery.trySnooze()
                                if saved { (onSnooze ?? done)() }
                                else { deliveryError = "Couldn't snooze. Check notifications and try again." }
                            }
                        }
                    }
                    if let deliveryError { Text(deliveryError) }
                    Button(preview ? "Stop preview" : remaining > 0 ? "Close dawn · alarm stays on" : "I'm up", action: done).buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("standalone-alarm-stop")
                }.padding(24).foregroundStyle(.white)
            }
        }
        .accessibilityIdentifier("standalone-alarm")
        .task(id: "\(at.timeIntervalSince1970)-\(preview)-\(phase == .active)") {
            defer { dawn.restore(); stopSound() }
            guard phase == .active else { return }
            while !Task.isCancelled {
                let remaining = at.timeIntervalSinceNow
                let progress = min(1, max(0, 1 - remaining / (preview ? 50 : 60)))
                dawn.update(progress: progress, active: true)
                if remaining <= 0, !soundStarted, !isolated, (preview || !StandaloneAlarmDelivery.systemOwnsSound), ScreenAudioAssets.url("morning") != nil {
                    sting.play(volume: preview ? 0.25 : 1); soundStarted = true
                    StandaloneAlarmDelivery.setForegroundSoundActive(true)
                }
                if soundStarted, remaining <= -4, let url = ScreenAudioAssets.url("morning") {
                    player.play(url, volume: preview ? 0.25 : 1)
                }
                if preview && remaining <= -10 { done(); return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        .onDisappear { dawn.restore(); stopSound() }
    }
    private func stopSound() {
        player.stop(); sting.stop()
        StandaloneAlarmDelivery.setForegroundSoundActive(false)
        #if os(iOS)
        if soundStarted { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        #endif
        soundStarted = false
    }
}
