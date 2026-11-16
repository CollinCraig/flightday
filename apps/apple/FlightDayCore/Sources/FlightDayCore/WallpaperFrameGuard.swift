import Foundation
import os

/// Render costs, not animation intervals: a deliberate 15 fps cap must not look like a 66 ms slow frame.
public struct WallpaperFrameReport: Sendable {
    public let count: Int
    public let p95: TimeInterval
    public let elapsed: TimeInterval
    public var fps: Double { elapsed > 0 ? Double(count) / elapsed : 0 }
    public init(count: Int, p95: TimeInterval, elapsed: TimeInterval) {
        self.count = count; self.p95 = p95; self.elapsed = elapsed
    }
}

/// Callable from Canvas and SceneKit render callbacks; no actor-isolated values or UI state.
public final class WallpaperFrameTelemetry: Sendable {
    private struct Window: Sendable {
        var start: TimeInterval?
        var durations: [TimeInterval] = []
        var count = 0
    }
    private let lock = OSAllocatedUnfairLock(initialState: Window())
    public init() {}
    public func record(duration: TimeInterval, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard duration.isFinite, duration >= 0 else { return }
        lock.withLock { window in
            if window.start == nil { window.start = time }
            window.count += 1
            // Bounded storage even if the app is stalled before the reporting task can run.
            if window.durations.count < 600 { window.durations.append(duration) }
            else { window.durations[(window.count - 1) % 600] = duration }
        }
    }
    public func drain(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> WallpaperFrameReport {
        lock.withLock { window in
            let sorted = window.durations.sorted()
            let p95 = sorted.isEmpty ? 0 : sorted[max(0, Int(ceil(Double(sorted.count) * 0.95)) - 1)]
            let elapsed = window.start.map { max(0, time - $0) } ?? 0
            let report = WallpaperFrameReport(count: window.count, p95: p95, elapsed: elapsed)
            window = Window(start: time)
            return report
        }
    }
}

/// Ten continuous seconds of slow render costs steps down. Missing samples never count as recovery.
public struct WallpaperFrameGuard: Sendable {
    public enum Level: Int, Sendable, CaseIterable {
        case scenes30, scenes15, animated, still
    }
    public private(set) var level: Level = .scenes30
    private var slowSince: Date?
    private var goodSince: Date?
    public init() {}
    @discardableResult
    public mutating func observe(_ report: WallpaperFrameReport, now: Date) -> Bool {
        guard report.count > 0 else { slowSince = nil; goodSince = nil; return false }
        if report.p95 > 0.034 {
            goodSince = nil
            if slowSince == nil { slowSince = now }
            if now.timeIntervalSince(slowSince!) >= 10, level != .still {
                level = Level(rawValue: level.rawValue + 1) ?? .still
                slowSince = nil
                return true
            }
        } else {
            slowSince = nil
            if goodSince == nil { goodSince = now }
            if now.timeIntervalSince(goodSince!) >= 600, level != .scenes30 {
                level = Level(rawValue: level.rawValue - 1) ?? .scenes30
                goodSince = nil
                return true
            }
        }
        return false
    }
}

public enum WallpaperDisplayPlan: Equatable, Hashable, Sendable {
    case black
    case poster(scene: String)
    case scene(name: String, fps: Int)
    case animatedPhoto
    case stillPhoto
    public static func resolve(scene: String, night: Bool, bedroom: Bool, fps: Int,
                               level: WallpaperFrameGuard.Level) -> Self {
        if night && bedroom { return .black }
        let chosen = night ? "stars" : scene
        guard fps > 0 else { return .poster(scene: chosen) }
        // Night never falls back to bright photographic art.
        if night { return level.rawValue >= WallpaperFrameGuard.Level.animated.rawValue ? .poster(scene: "stars") : .scene(name: "stars", fps: min(10, fps)) }
        switch level {
        case .scenes30: return .scene(name: chosen, fps: fps)
        case .scenes15: return .scene(name: chosen, fps: min(15, fps))
        case .animated: return .animatedPhoto
        case .still: return .stillPhoto
        }
    }
}
