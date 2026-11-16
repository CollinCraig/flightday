#if os(iOS) || os(macOS) || os(tvOS)
import SwiftUI
@preconcurrency import AVFoundation
import FlightDayCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Unwired background-only player. Never owns clock layout, an audio session, or house actions.
@MainActor final class WallpaperVideoPlayer: ObservableObject {
    let queue = AVQueuePlayer()
    @Published private(set) var displayReady = false
    @Published private(set) var credit = ""
    @Published private(set) var failed = false
    private func fail() { stop(); failed = true }
    private var looper: AVPlayerLooper?
    private var generation = UUID()
    var loadID: UUID { generation }
    private var looperObservation: NSKeyValueObservation?
    private var itemObservation: NSKeyValueObservation?

    func update(_ asset: WallpaperVideoLocalAsset?, frameBudget: Int, night: Bool, bedroom: Bool,
                foreground: Bool, reduceMotion: Bool) async -> WallpaperVideoPresentation {
        let mode = WallpaperVideoPolicy.presentation(feature: WallpaperFeature.available, demo: DemoHouse.enabled,
            verified: asset != nil, frameBudget: frameBudget, night: night, bedroom: bedroom, foreground: foreground, reduceMotion: reduceMotion)
        guard mode == .movie, let asset else { stop(); return mode }
        await prepare(asset, frameBudget: frameBudget)
        return mode
    }
    private func prepare(_ asset: WallpaperVideoLocalAsset, frameBudget: Int) async {
        stop()
        guard WallpaperFeature.available, !DemoHouse.enabled, frameBudget > 0, asset.file.codec != nil,
              asset.url.isFileURL else { return }
        let loadGeneration = generation
        do {
            // Reverify after a system purge or file replacement, immediately before creating the AVURLAsset.
            try WallpaperVideoHash.verify(asset.url, expected: asset.file)
            let movie = AVURLAsset(url: asset.url)
            let playable = try await movie.load(.isPlayable)
            let audio = try await movie.loadTracks(withMediaType: .audio)
            let video = try await movie.loadTracks(withMediaType: .video)
            let duration = try await movie.load(.duration)
            guard playable, audio.isEmpty, let track = video.first, duration.isNumeric,
                  duration.seconds >= 24, duration.seconds <= 30,
                  !Task.isCancelled, loadGeneration == generation else { if loadGeneration == generation { fail() }; return }
            let item = AVPlayerItem(asset: movie)
            if Double(frameBudget) < (asset.file.fps ?? 30) {
                // Preserve real-time playback while dropping composition frames to the phone's 15 fps budget.
                let composition = AVMutableVideoComposition()
                composition.renderSize = CGSize(width: CGFloat(asset.file.width), height: CGFloat(asset.file.height))
                composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(frameBudget))
                let instruction = AVMutableVideoCompositionInstruction()
                instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
                let transform = try await track.load(.preferredTransform)
                guard !Task.isCancelled, loadGeneration == generation else { return }
                layer.setTransform(transform, at: .zero)
                instruction.layerInstructions = [layer]; composition.instructions = [instruction]
                item.videoComposition = composition
            }
            guard loadGeneration == generation, !Task.isCancelled else { return }
            queue.isMuted = true
            queue.volume = 0
            queue.allowsExternalPlayback = false
            queue.audiovisualBackgroundPlaybackPolicy = .pauses
            queue.actionAtItemEnd = .none
            looper = AVPlayerLooper(player: queue, templateItem: item)
            credit = asset.credit // exact manifest credit, not reconstructed from metadata
            looperObservation = looper?.observe(\.status, options: [.initial, .new]) { [weak self] loop, _ in
                guard loop.status == .failed else { return }
                Task { @MainActor in if self?.generation == loadGeneration { self?.fail() } }
            }
            itemObservation = queue.observe(\.status, options: [.initial, .new]) { [weak self] player, _ in
                guard player.status == .failed else { return }
                Task { @MainActor in if self?.generation == loadGeneration { self?.fail() } }
            }
            queue.play()
        } catch { if generation == loadGeneration { fail() } }
    }
    func frameReady(_ ready: Bool) {
        displayReady = ready && looper != nil && queue.status != .failed
    }
    /// Call immediately on Night, LPM, low battery, thermal, Reduce Motion, background or occlusion.
    func stop() {
        generation = UUID(); displayReady = false; credit = ""; failed = false
        queue.pause(); looper?.disableLooping(); looper = nil
        queue.removeAllItems(); looperObservation = nil; itemObservation = nil
    }
}

/// The scene stays underneath until displayReady and the caller's 900 ms opaque handoff completes.
/// No video controls, clock, gestures, remote URLs or networking are present in this surface.
struct WallpaperVideoLayer: View {
    @ObservedObject var player: WallpaperVideoPlayer
    var body: some View {
        WallpaperVideoNativeLayer(player: player)
            .opacity(player.displayReady ? 1 : 0)
            .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}
/// Keep an opaque, frozen poster underneath at all times; it has no animation scheduler.
/// Fade only an incoming ready movie. A decoder failure cuts to the already opaque poster.
struct WallpaperVideoSurface<Poster: View>: View {
    @ObservedObject var player: WallpaperVideoPlayer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var opacity = 0.0
    @ViewBuilder let poster: () -> Poster
    var body: some View {
        ZStack {
            poster()
            WallpaperVideoLayer(player: player).opacity(opacity)
        }
        .clipped().allowsHitTesting(false)
        .onChange(of: player.displayReady, initial: true) { _, ready in
            if ready && !reduceMotion { withAnimation(.easeInOut(duration: 0.9)) { opacity = 1 } }
            else {
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { opacity = ready ? 1 : 0 }
            }
        }
    }
}
@MainActor private final class WallpaperVideoLayerObserver {
    var observation: NSKeyValueObservation?
    private var loadID: UUID?
    func connect(_ layer: AVPlayerLayer, to player: WallpaperVideoPlayer) {
        let loadGeneration = player.loadID
        guard loadGeneration != loadID else { return }
        loadID = loadGeneration; observation = nil
        layer.player = player.queue; layer.videoGravity = .resizeAspectFill
        observation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak player] layer, _ in
            let ready = layer.isReadyForDisplay
            Task { @MainActor in
                guard player?.loadID == loadGeneration else { return }
                player?.frameReady(ready)
            }
        }
    }
    func disconnect(_ layer: AVPlayerLayer) { observation = nil; loadID = nil; layer.player = nil }
}
#if os(macOS)
private final class WallpaperVideoNativeView: NSView {
    let movieLayer = AVPlayerLayer()
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.addSublayer(movieLayer) }
    required init?(coder: NSCoder) { return nil }
    override func layout() { super.layout(); movieLayer.frame = bounds }
}
private struct WallpaperVideoNativeLayer: NSViewRepresentable {
    let player: WallpaperVideoPlayer
    func makeCoordinator() -> WallpaperVideoLayerObserver { WallpaperVideoLayerObserver() }
    func makeNSView(context: Context) -> WallpaperVideoNativeView {
        let view = WallpaperVideoNativeView(frame: .zero); context.coordinator.connect(view.movieLayer, to: player); return view
    }
    func updateNSView(_ view: WallpaperVideoNativeView, context: Context) { context.coordinator.connect(view.movieLayer, to: player) }
    static func dismantleNSView(_ view: WallpaperVideoNativeView, coordinator: WallpaperVideoLayerObserver) { coordinator.disconnect(view.movieLayer) }
}
#else
private final class WallpaperVideoNativeView: UIView {
    let movieLayer = AVPlayerLayer()
    override init(frame: CGRect) { super.init(frame: frame); layer.addSublayer(movieLayer) }
    required init?(coder: NSCoder) { return nil }
    override func layoutSubviews() { super.layoutSubviews(); movieLayer.frame = bounds }
}
private struct WallpaperVideoNativeLayer: UIViewRepresentable {
    let player: WallpaperVideoPlayer
    func makeCoordinator() -> WallpaperVideoLayerObserver { WallpaperVideoLayerObserver() }
    func makeUIView(context: Context) -> WallpaperVideoNativeView {
        let view = WallpaperVideoNativeView(frame: .zero); context.coordinator.connect(view.movieLayer, to: player); return view
    }
    func updateUIView(_ view: WallpaperVideoNativeView, context: Context) { context.coordinator.connect(view.movieLayer, to: player) }
    static func dismantleUIView(_ view: WallpaperVideoNativeView, coordinator: WallpaperVideoLayerObserver) { coordinator.disconnect(view.movieLayer) }
}
#endif
#endif
