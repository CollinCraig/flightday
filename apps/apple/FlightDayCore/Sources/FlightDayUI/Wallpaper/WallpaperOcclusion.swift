#if os(macOS)
import AppKit
import SwiftUI

struct WallpaperOcclusion: NSViewRepresentable {
    @Binding var occluded: Bool
    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.changed = { value in Task { @MainActor in occluded = value } }
        return view
    }
    func updateNSView(_ view: ObserverView, context: Context) {}
    final class ObserverView: NSView {
        var changed: ((Bool) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(update), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            update()
        }
        @objc private func update() { changed?(window?.occlusionState.contains(.visible) != true) }
        deinit { NotificationCenter.default.removeObserver(self) }
    }
}
#endif
