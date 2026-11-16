import Foundation
import CoreGraphics

/// Geometry depends only on the screen, never the current reading or optional content.
public struct AmbientLayout: Sendable {
    public let width: Double
    public let fontSize: Double
    public let rowHeight: Double
    public let clockHeight: Double
    public let height: Double
    public let inset: Double
    public init(width: Double, height: Double) {
        inset = min(32, width * 0.06)
        self.width = min(900, max(1, width - inset * 2))
        fontSize = min(112, self.width / 5.8, height * 0.18)
        rowHeight = min(26, height * 0.035)
        clockHeight = fontSize * 1.4
        self.height = clockHeight + rowHeight * 10
    }
    public func drift(at now: Date, calm: Bool, displayScale: Double = 1) -> CGSize {
        guard !calm else { return .zero }
        let step = ((Int(now.timeIntervalSince1970 / 900) % 4) + 4) % 4
        let pixels: CGSize = [CGSize.zero, CGSize(width: 1, height: 0), CGSize(width: 1, height: 1), CGSize(width: 0, height: 1)][step]
        return CGSize(width: pixels.width / max(1, displayScale), height: pixels.height / max(1, displayScale))
    }
    public func clockFrame(screenHeight: Double, at now: Date, calm: Bool, displayScale: Double = 1) -> CGRect {
        let offset = drift(at: now, calm: calm, displayScale: displayScale)
        let x = inset + Double(offset.width)
        let y = screenHeight - inset - height + rowHeight + Double(offset.height)
        return CGRect(x: x, y: y,
                      width: width, height: clockHeight)
    }
}
