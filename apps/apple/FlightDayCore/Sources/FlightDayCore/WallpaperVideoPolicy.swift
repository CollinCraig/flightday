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
    /// The enabled pack whose cached clip and poster may play, preferring the requested one. Public track: only a pack the
    /// current index still lists at the version that is cached. A pack dropped from the index, an older cached version, an
    /// empty index or no index at all plays nothing: cached files are ignored and the wallpaper shows its scenes instead
    /// (FD-STORE-7). House track: any enabled pack, as before.
    public static func playablePack(requested: String?, enabled: Set<String>, cachedVersions: [String: String],
                                    listed: [WallpaperVideoIndex.Entry]?) -> String? {
        let allowed = enabled.filter { pack in
            guard let version = cachedVersions[pack] else { return false }
            return (listed ?? []).contains { $0.pack == pack && $0.version == version }
        }
        return requested.flatMap { allowed.contains($0) ? $0 : nil } ?? allowed.sorted().first
    }
}
