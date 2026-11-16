#if DEBUG && (os(iOS) || os(tvOS))
import SwiftUI
import UIKit

/// Transparent capture-only geometry. A real UIView supplies its laid-out screen bounds to XCTest.
struct AlarmLayoutProbe: UIViewRepresentable {
    let id: String
    let label: String
    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.backgroundColor = .clear
        view.isAccessibilityElement = true
        return view
    }
    func updateUIView(_ view: ProbeView, context: Context) {
        view.accessibilityIdentifier = id
        view.accessibilityLabel = label
    }
    final class ProbeView: UIView {
        override var accessibilityFrame: CGRect {
            get { convert(bounds, to: nil) }
            set { super.accessibilityFrame = newValue }
        }
    }
}
#endif
