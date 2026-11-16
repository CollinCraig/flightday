import Foundation

public enum WallpaperVideoPresentation: Equatable, Sendable {
    case scenes, movie, poster(dim: Double), black
}
public enum WallpaperVideoPolicy {
    /// Caller gets budget/foreground from the FE-A15 governor, not a second independent pause timer.
    public static func presentation(feature: Bool, demo: Bool, verified: Bool, frameBudget: Int,
                                    night: Bool, bedroom: Bool, foreground: Bool, reduceMotion: Bool) -> WallpaperVideoPresentation {
        guard feature, !demo else { return .scenes }
        if night { return bedroom ? .black : .poster(dim: 0.1) }
        guard verified, foreground, !reduceMotion, frameBudget > 0 else { return .scenes }
        return .movie
    }
    public static func shouldCheckIndex(lastAttempt: Date?, now: Date, idle: Bool, wifi: Bool, demo: Bool) -> Bool {
        guard idle, wifi, !demo else { return false }
        return lastAttempt.map { now.timeIntervalSince($0) >= 86_400 } ?? true
    }
}
