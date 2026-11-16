#if os(iOS) || os(tvOS) || os(macOS)
import SwiftUI
import QuartzCore
import FlightDayCore

/// A passive cadence probe only while the frame guard is on a photo fallback. It permits measured
/// recovery without reintroducing the expensive scene. Power, visibility and Night remove it entirely.
struct WallpaperFrameProbe: View {
    let telemetry: WallpaperFrameTelemetry
    var body: some View { WallpaperFrameProbeSurface(telemetry: telemetry).frame(width: 1, height: 1).allowsHitTesting(false).accessibilityHidden(true) }
}

@MainActor private final class WallpaperFrameProbeCoordinator: NSObject {
    let telemetry: WallpaperFrameTelemetry
    private var link: CADisplayLink?
    private var previous: TimeInterval?
    init(telemetry: WallpaperFrameTelemetry) { self.telemetry = telemetry }
    func start(_ next: CADisplayLink) {
        stop()
        link = next
        // preferredFramesPerSecond is unavailable on macOS; the range API exists on iOS, tvOS and macOS.
        next.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 15, preferred: 15)
        next.add(to: .main, forMode: .common)
    }
    func stop() { link?.invalidate(); link = nil; previous = nil }
    @objc func tick(_ sender: CADisplayLink) {
        let time = sender.timestamp
        defer { previous = time }
        guard let last = previous, time > last else { return }
        // Remove the intentional 15 Hz wait; retain excess scheduling delay above a normal 60 Hz frame.
        telemetry.record(duration: max(0, time-last-1.0/15)+1.0/60)
    }
}

#if os(macOS)
import AppKit
private struct WallpaperFrameProbeSurface: NSViewRepresentable {
    let telemetry: WallpaperFrameTelemetry
    func makeCoordinator() -> WallpaperFrameProbeCoordinator { WallpaperFrameProbeCoordinator(telemetry: telemetry) }
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.start(view.displayLink(target: context.coordinator, selector: #selector(WallpaperFrameProbeCoordinator.tick(_:))))
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
    static func dismantleNSView(_ view: NSView, coordinator: WallpaperFrameProbeCoordinator) { coordinator.stop() }
}
#else
import UIKit
private struct WallpaperFrameProbeSurface: UIViewRepresentable {
    let telemetry: WallpaperFrameTelemetry
    func makeCoordinator() -> WallpaperFrameProbeCoordinator { WallpaperFrameProbeCoordinator(telemetry: telemetry) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        context.coordinator.start(CADisplayLink(target: context.coordinator, selector: #selector(WallpaperFrameProbeCoordinator.tick(_:))))
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
    static func dismantleUIView(_ view: UIView, coordinator: WallpaperFrameProbeCoordinator) { coordinator.stop() }
}
#endif
#endif
