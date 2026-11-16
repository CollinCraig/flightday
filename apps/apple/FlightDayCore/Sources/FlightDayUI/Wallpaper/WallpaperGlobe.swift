#if canImport(SceneKit) && !os(watchOS)
import SwiftUI
import SceneKit
import FlightDayCore
import os

struct WallpaperGlobe: View {
    @Environment(AppModel.self) private var model
    let now: Date
    let fps: Int
    let telemetry: WallpaperFrameTelemetry
    var body: some View {
        var state = GlobeState()
        if let fix = model.space.iss, abs(now.timeIntervalSince(fix.timestamp)) < 120 {
            state.iss = GeoPoint(latitude: fix.latitude, longitude: fix.longitude)
            state.track = model.space.track
        }
        // A slowly moving viewpoint, independent of selection or clock layout. Wrap to avoid Float precision loss.
        state.home = GeoPoint(latitude: 15, longitude: (now.timeIntervalSince1970/240).truncatingRemainder(dividingBy: 360))
        state.sunBucket = Int(now.timeIntervalSince1970/600)
        return WallpaperGlobeSurface(state: state, fps: fps, telemetry: telemetry)
    }
}

@MainActor private final class WallpaperGlobeCoordinator {
    let controller = GlobeController()
    let frames: WallpaperGlobeFrames
    init(telemetry: WallpaperFrameTelemetry) { frames = WallpaperGlobeFrames(telemetry: telemetry) }
}

/// The actual SceneKit render callback cost. The caller's cap is not interpreted as slow rendering.
private final class WallpaperGlobeFrames: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    let telemetry: WallpaperFrameTelemetry
    private let start = OSAllocatedUnfairLock<TimeInterval?>(initialState: nil)
    init(telemetry: WallpaperFrameTelemetry) { self.telemetry = telemetry }
    func renderer(_ renderer: any SCNSceneRenderer, willRenderScene scene: SCNScene, atTime time: TimeInterval) {
        start.withLock { $0 = ProcessInfo.processInfo.systemUptime }
    }
    func renderer(_ renderer: any SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
        let end = ProcessInfo.processInfo.systemUptime
        if let began = start.withLock({ value in let old = value; value = nil; return old }) {
            telemetry.record(duration: max(0, end-began), at: end)
        }
    }
}

#if os(macOS)
private struct WallpaperGlobeSurface: NSViewRepresentable {
    let state: GlobeState
    let fps: Int
    let telemetry: WallpaperFrameTelemetry
    func makeCoordinator() -> WallpaperGlobeCoordinator { WallpaperGlobeCoordinator(telemetry: telemetry) }
    func makeNSView(context: Context) -> SCNView { configureWallpaperGlobe(context.coordinator) }
    func updateNSView(_ view: SCNView, context: Context) { updateWallpaperGlobe(view, context.coordinator.controller, state, fps) }
    static func dismantleNSView(_ view: SCNView, coordinator: WallpaperGlobeCoordinator) { view.isPlaying = false; view.delegate = nil; view.scene = nil }
}
#else
private struct WallpaperGlobeSurface: UIViewRepresentable {
    let state: GlobeState
    let fps: Int
    let telemetry: WallpaperFrameTelemetry
    func makeCoordinator() -> WallpaperGlobeCoordinator { WallpaperGlobeCoordinator(telemetry: telemetry) }
    func makeUIView(context: Context) -> SCNView { configureWallpaperGlobe(context.coordinator) }
    func updateUIView(_ view: SCNView, context: Context) { updateWallpaperGlobe(view, context.coordinator.controller, state, fps) }
    static func dismantleUIView(_ view: SCNView, coordinator: WallpaperGlobeCoordinator) { view.isPlaying = false; view.delegate = nil; view.scene = nil }
}
#endif
@MainActor private func configureWallpaperGlobe(_ coordinator: WallpaperGlobeCoordinator) -> SCNView {
    let view = SCNView()
    view.scene = coordinator.controller.scene
    view.pointOfView = coordinator.controller.cameraNode
    view.delegate = coordinator.frames
    view.backgroundColor = .black
    view.rendersContinuously = false
    view.antialiasingMode = .multisampling2X
    return view
}
@MainActor private func updateWallpaperGlobe(_ view: SCNView, _ controller: GlobeController, _ state: GlobeState, _ fps: Int) {
    view.preferredFramesPerSecond = max(1, fps)
    view.isPlaying = fps > 0
    controller.apply(state, palette: GlobePalette(accent: .orange, amber: .orange, green: .gray), animated: false)
}
#endif
