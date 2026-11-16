import Foundation
import Darwin

/// Disk-backed GET cache shared by apps, widgets and extensions.
///
/// Launch Library 2 allows roughly 15 anonymous requests an hour per IP and the whole house shares one address,
/// so every caller goes through here: fresh copies are served from disk, a stale copy is returned when offline or
/// rate-limited, and a 429 puts the host into backoff.
public actor NetCache {
    public static let shared = NetCache()

    public struct Entry: Sendable {
        public let data: Data
        public let fetchedAt: Date
        public let stale: Bool
        public var age: TimeInterval { Date.now.timeIntervalSince(fetchedAt) }
    }

    public enum NetError: Error, LocalizedError {
        case http(Int)
        case rateLimited
        case offline(String)
        public var errorDescription: String? {
            switch self {
            case .http(let c): "HTTP \(c)"
            case .rateLimited: "rate limited"
            case .offline(let m): m
            }
        }
    }

    private let dir: URL
    private let session: URLSession
    private var backoff: [String: Date] = [:]
    private var inflight: [String: Task<Entry, Error>] = [:]

    public init() {
        dir = SharedContainer.baseURL.appendingPathComponent("net", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.waitsForConnectivity = false
        cfg.httpAdditionalHeaders = ["User-Agent": "OmarchyWall/1.0 (Apple)"]
        session = URLSession(configuration: cfg)
    }

    private nonisolated func file(_ key: String) -> URL { dir.appendingPathComponent(DemoHouse.cachePrefix + key + ".json") }

    /// Synchronous disk read — safe from widget timeline providers.
    public nonisolated func cached(_ key: String) -> Entry? {
        let f = file(key)
        guard let data = try? Data(contentsOf: f),
              let at = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
        return Entry(data: data, fetchedAt: at, stale: true)
    }

    /// Returns the cached copy when younger than `ttl`, otherwise fetches. On failure a stale copy is returned if one exists.
    public func get(_ url: URL, key: String, ttl: TimeInterval, headers: [String: String] = [:]) async throws -> Entry {
        if DemoHouse.enabled {
            if key == "nws-alerts" || DemoHouse.selection.space == .snapshot {
                let at = key == "nws-alerts" ? DemoHouse.now : (try DemoFixture.readSnapshot())["captured_at"].date ?? DemoHouse.now
                return Entry(data: try await DemoHouse.transport.cachedPayload(key), fetchedAt: at, stale: true)
            }
            let host = url.host ?? ""
            let allowed = ["ll.thespacedevs.com", "api.spaceflightnewsapi.net", "api.wheretheiss.at", "api.nasa.gov", "images-assets.nasa.gov", "images-api.nasa.gov"]
            guard url.scheme == "https", allowed.contains(host) else { throw NetError.offline("Only public space feeds are available in demo") }
            if host == "ll.thespacedevs.com", let cached = cached(key), cached.age < max(ttl, 900) { return cached }
            if host == "ll.thespacedevs.com", !reserveDemoLaunchLibrary() { if let cached = cached(key) { return cached }; throw NetError.rateLimited }
        }
        let disk = cached(key)
        if let disk, disk.age < ttl { return Entry(data: disk.data, fetchedAt: disk.fetchedAt, stale: false) }
        if let t = inflight[key] { return try await t.value }
        let host = url.host ?? ""
        if let until = backoff[host], until > .now {
            if let disk { return disk }
            throw NetError.rateLimited
        }
        let session = self.session
        let target = file(key)
        let task = Task<Entry, Error> {
            var req = URLRequest(url: url)
            headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 429 { throw NetError.rateLimited }
            guard (200..<300).contains(code) else { throw NetError.http(code) }
            try? data.write(to: target, options: .atomic)
            return Entry(data: data, fetchedAt: .now, stale: false)
        }
        inflight[key] = task
        defer { inflight[key] = nil }
        do {
            return try await task.value
        } catch {
            if case NetError.rateLimited = error { backoff[host] = Date.now.addingTimeInterval(20 * 60) }
            else if case NetError.http(let c) = error, c >= 500 { backoff[host] = Date.now.addingTimeInterval(120) }
            if let disk { return disk }
            if let e = error as? NetError { throw e }
            throw NetError.offline(error.localizedDescription)
        }
    }

    /// Process-shared rolling budget: reserve before every LL attempt, including failed requests.
    private func reserveDemoLaunchLibrary() -> Bool {
        let lockURL = dir.appendingPathComponent("demo-ll-budget.lock")
        let descriptor = Darwin.open(lockURL.path, O_CREAT | O_RDWR, mode_t(0o600))
        guard descriptor >= 0 else { return false }
        defer { Darwin.close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return false }
        defer { flock(descriptor, LOCK_UN) }
        let timestamp = dir.appendingPathComponent("demo-ll-budget.timestamp")
        if let data = try? Data(contentsOf: timestamp), let string = String(data: data, encoding: .utf8), let unix = Double(string), Date.now.timeIntervalSince1970 - unix < 900 { return false }
        do { try Data(String(Date.now.timeIntervalSince1970).utf8).write(to: timestamp, options: .atomic); return true }
        catch { return false }
    }

    /// Stores a payload obtained elsewhere (wallhub) under a cache key, with its real fetch time.
    public nonisolated func store(_ data: Data, key: String, fetchedAt: Date = .now) {
        let f = file(key)
        try? data.write(to: f, options: .atomic)
        try? FileManager.default.setAttributes([.modificationDate: fetchedAt], ofItemAtPath: f.path)
    }

    /// Image bytes with a long-lived disk cache (backgrounds, logos, launch photos).
    public func image(_ url: URL, ttl: TimeInterval = 7 * 86400) async -> Data? {
        let key = "img-" + Self.slug(url.absoluteString)
        return try? await get(url, key: key, ttl: ttl).data
    }

    public nonisolated func cachedImage(_ url: URL) -> Data? {
        cached("img-" + Self.slug(url.absoluteString))?.data
    }

    public static func slug(_ s: String) -> String {
        // FNV-1a 64 — stable across launches and processes (Hasher is seeded per process).
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 36)
    }
}
