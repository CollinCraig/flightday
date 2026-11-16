import Foundation
import CoreGraphics

/// Where a point on (or above) the Earth lands on screen for the globe's camera.
///
/// Mirrors the SceneKit rig in `GlobeController`: the camera sits `distance` Earth radii from the centre, above
/// `focus` (latitude clamped to ±60°), with the field of view across the shorter side of the view. Kept here, free of SceneKit, so the label
/// overlay and the tests share one piece of maths.
public struct GlobeProjection: Sendable, Equatable {
    public var focus: GeoPoint
    public var distance: Double
    public var fieldOfView: Double
    public var size: CGSize

    public init(focus: GeoPoint, distance: Double, fieldOfView: Double = 34, size: CGSize) {
        self.focus = focus; self.distance = distance; self.fieldOfView = fieldOfView; self.size = size
    }

    /// Screen position of `point` at `radius` Earth radii, or nil when the Earth hides it or it falls off screen.
    public func project(_ point: GeoPoint, radius: Double = 1) -> CGPoint? {
        let r = Double.pi / 180
        let la = point.latitude * r, lo = point.longitude * r
        let x = radius * cos(la) * sin(lo), y = radius * sin(la), z = radius * cos(la) * cos(lo)
        // World → camera rig: undo the yaw (longitude), then the pitch (latitude).
        let th = focus.longitude * r, ph = max(-60, min(60, focus.latitude)) * r
        let x1 = x * cos(th) - z * sin(th), z1 = x * sin(th) + z * cos(th)
        let y2 = y * cos(ph) - z1 * sin(ph), z2 = y * sin(ph) + z1 * cos(ph)
        let depth = distance - z2
        guard depth > 0.05 else { return nil }
        // Hidden when the line of sight from the camera passes through the unit sphere before reaching the point.
        let dx = x1, dy = y2, dz = z2 - distance                       // camera → point
        let len2 = dx * dx + dy * dy + dz * dz
        let tClosest = (distance * -dz) / len2                         // closest approach to the centre, 0…1 along the segment
        if tClosest > 0, tClosest < 1 {
            let cx = tClosest * dx, cy = tClosest * dy, cz = distance + tClosest * dz
            if cx * cx + cy * cy + cz * cz < 0.998 { return nil }
        }
        // The field of view spans the shorter side, so the whole disc is in view in a tall tile as well as a wide one.
        let scale = Double(min(size.width, size.height)) / 2 / tan(fieldOfView * r / 2)
        let p = CGPoint(x: Double(size.width) / 2 + x1 / depth * scale, y: Double(size.height) / 2 - y2 / depth * scale)
        guard p.x >= 0, p.y >= 0, p.x <= size.width, p.y <= size.height else { return nil }
        return p
    }
}

/// Places text labels beside their markers without letting them overlap each other or cover another marker.
public enum GlobeLabelLayout {
    public struct Item: Sendable, Equatable {
        public var id: String
        public var anchor: CGPoint
        public var size: CGSize
        /// Lower numbers are placed first and win the room.
        public var priority: Int
        public init(id: String, anchor: CGPoint, size: CGSize, priority: Int) {
            self.id = id; self.anchor = anchor; self.size = size; self.priority = priority
        }
    }

    /// Label rectangles by id. A label that fits nowhere is left out rather than drawn on top of something.
    public static func place(_ items: [Item], in bounds: CGRect, gap: CGFloat = 6, dot: CGFloat = 5) -> [String: CGRect] {
        var placed: [String: CGRect] = [:]
        let order = items.enumerated().sorted { ($0.element.priority, $0.offset) < ($1.element.priority, $1.offset) }.map(\.element)
        for item in order {
            let others = items.filter { $0.id != item.id }
            // Start on the side facing away from the nearest other marker, so a neighbour's dot is never under the text.
            let nearest = others.min { hypot($0.anchor.x - item.anchor.x, $0.anchor.y - item.anchor.y) < hypot($1.anchor.x - item.anchor.x, $1.anchor.y - item.anchor.y) }
            let leftFirst = nearest.map { $0.anchor.x > item.anchor.x && hypot($0.anchor.x - item.anchor.x, $0.anchor.y - item.anchor.y) < item.size.width + 4 * gap } ?? false
            let w = item.size.width, h = item.size.height, a = item.anchor
            let right = CGRect(x: a.x + dot + gap, y: a.y - h / 2, width: w, height: h)
            let left = CGRect(x: a.x - dot - gap - w, y: a.y - h / 2, width: w, height: h)
            let above = CGRect(x: a.x - w / 2, y: a.y - dot - gap - h, width: w, height: h)
            let below = CGRect(x: a.x - w / 2, y: a.y + dot + gap, width: w, height: h)
            let upRight = right.offsetBy(dx: -gap, dy: -h / 2 - dot), downRight = right.offsetBy(dx: -gap, dy: h / 2 + dot)
            let upLeft = left.offsetBy(dx: gap, dy: -h / 2 - dot), downLeft = left.offsetBy(dx: gap, dy: h / 2 + dot)
            let candidates = leftFirst ? [left, right, upLeft, downLeft, upRight, downRight, above, below]
                                       : [right, left, upRight, downRight, upLeft, downLeft, above, below]
            let spot = candidates.first { rect in
                guard bounds.contains(rect) else { return false }
                let padded = rect.insetBy(dx: -2, dy: -1)
                if placed.values.contains(where: { $0.intersects(padded) }) { return false }
                return !others.contains { padded.intersects(CGRect(x: $0.anchor.x - dot, y: $0.anchor.y - dot, width: 2 * dot, height: 2 * dot)) }
            }
            if let spot { placed[item.id] = spot }
        }
        return placed
    }
}
