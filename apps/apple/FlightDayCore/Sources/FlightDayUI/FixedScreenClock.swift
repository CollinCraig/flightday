import SwiftUI
import FlightDayCore

/// A fixed primary reading with a reserved secondary-format line; never scales to digits.
struct FixedScreenClock: View {
    let parts: ClockParts
    let size: CGFloat
    init(_ parts: ClockParts, size: CGFloat) { self.parts = parts; self.size = size }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(parts.primary).font(.system(size: size, weight: .bold, design: .monospaced))
                .frame(height: size * 1.1, alignment: .leading)
            Text(parts.secondary ?? "").font(.system(size: size * 0.22, design: .monospaced))
                .frame(height: size * 0.3, alignment: .leading)
        }.monospacedDigit().lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: size * 1.4, alignment: .topLeading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore).accessibilityLabel(parts.text)
    }
}
