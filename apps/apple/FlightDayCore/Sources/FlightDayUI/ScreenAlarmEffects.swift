import SwiftUI
#if DEBUG
import Observation
@Observable @MainActor final class WakeNightEffectAudit {
    static let shared = WakeNightEffectAudit()
    var brightnessChanges = 0
    var soundChanges = 0
    var counts: [Int] { [brightnessChanges, soundChanges] }
}
#endif
import FlightDayCore
#if os(iOS)
import UIKit
#endif
#if !os(watchOS)
import AVFoundation
#endif

/// Scoped to the visible countdown: leaving it or backgrounding restores the previous brightness.
@MainActor final class ScreenDawnBrightness {
    #if os(iOS)
    private weak var screen: UIScreen?
    private var previous: CGFloat?
    #endif
    func update(progress: Double, active: Bool) {
        #if os(iOS)
        guard active else { restore(); return }
        if previous == nil {
            screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }?.screen
            previous = screen?.brightness
        }
        if let previous {
            #if DEBUG
            WakeNightEffectAudit.shared.brightnessChanges += 1
            #endif
            screen?.brightness = previous + (1 - previous) * CGFloat(min(1, max(0, progress)))
        }
        #endif
    }
    func restore() {
        #if os(iOS)
        if let previous {
            #if DEBUG
            WakeNightEffectAudit.shared.brightnessChanges += 1
            #endif
            screen?.brightness = previous
        }
        previous = nil; screen = nil
        #endif
    }
}

@MainActor final class AlarmStingPlayer {
    #if !os(watchOS)
    private var player: AVAudioPlayer?
    #endif
    func play(volume: Float = 1) {
        #if !os(watchOS)
        guard let url = FlightDaySound.cueURL else { return }
        player = try? AVAudioPlayer(contentsOf: url)
        #if DEBUG
        WakeNightEffectAudit.shared.soundChanges += 1
        #endif
        player?.volume = volume; player?.numberOfLoops = 0; player?.play()
        #endif
    }
    func stop() {
        #if !os(watchOS)
        #if DEBUG
        if player?.isPlaying == true { WakeNightEffectAudit.shared.soundChanges += 1 }
        #endif
        player?.stop(); player = nil
        #endif
    }
}

enum ScreenAudioAssets {
    static func url(_ name: String) -> URL? { Bundle.module.url(forResource: name, withExtension: "m4a") }
    // Local, deterministic sample rain; demo never tries to fetch sound from a saved HA connection.
    static var demoSleep: URL {
        let url = SharedContainer.baseURL.appendingPathComponent("demo-sleep.wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let samples = 44_100 * 4, bytes = samples * 2
        var data = Data("RIFF".utf8)
        func word(_ number: UInt32, count: Int) { for shift in 0..<count { data.append(UInt8(truncatingIfNeeded: number >> (shift * 8))) } }
        word(UInt32(36 + bytes), count: 4); data.append(Data("WAVEfmt ".utf8)); word(16, count: 4)
        word(1, count: 2); word(1, count: 2); word(44_100, count: 4); word(88_200, count: 4)
        word(2, count: 2); word(16, count: 2); data.append(Data("data".utf8)); word(UInt32(bytes), count: 4)
        var seed: UInt32 = 1, filtered = 0.0
        for index in 0..<samples {
            seed = 1_664_525 &* seed &+ 1_013_904_223
            filtered = filtered * 0.85 + (Double(seed) / Double(UInt32.max) - 0.5) * 0.15
            let fade = min(1.0, Double(min(index, samples - 1 - index)) / 1_000)
            word(UInt32(UInt16(bitPattern: Int16(filtered * fade * 10_000))), count: 2)
        }
        try? data.write(to: url, options: .atomic)
        return url
    }
}

/// Desktop/TV use local assets at device volume; phones/watches use the system notification path.
@MainActor final class ScreenAlarmAudio {
    #if os(macOS) || os(tvOS)
    private let morning = LoopPlayer()
    private var rumble: AVAudioPlayer?
    private var started = false
    private var cue = AlarmOpeningCue()
    private let sting = AlarmStingPlayer()
    #endif
    func update(seconds: Double, allowed: Bool) {
        #if os(macOS) || os(tvOS)
        guard allowed, seconds < 80 else { stop(); return }
        if cue.take(seconds: seconds, allowed: allowed) { sting.play() }
        if seconds < -8.5 {
            if let url = ScreenAudioAssets.url("morning") { morning.play(url, volume: 1) }
        } else if !started {
            morning.stop(); started = true
            if let url = ScreenAudioAssets.url("liftoff") {
                rumble = try? AVAudioPlayer(contentsOf: url)
                #if DEBUG
                WakeNightEffectAudit.shared.soundChanges += 1
                #endif
                rumble?.volume = 1; rumble?.currentTime = max(0, seconds + 8.5); rumble?.play()
            }
        }
        #endif
    }
    func stop() {
        #if os(macOS) || os(tvOS)
        #if DEBUG
        if rumble?.isPlaying == true { WakeNightEffectAudit.shared.soundChanges += 1 }
        #endif
        morning.stop(); rumble?.stop(); rumble = nil; started = false; sting.stop(); cue = AlarmOpeningCue()
        #endif
    }
}
