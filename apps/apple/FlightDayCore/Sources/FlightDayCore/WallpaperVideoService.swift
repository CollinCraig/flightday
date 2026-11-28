#if os(iOS) || os(macOS) || os(tvOS)
import Foundation
import Network
import os

private final class WallpaperVideoNetwork: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let state = OSAllocatedUnfairLock(initialState: (wifi: false, cellular: false))
    init() {
        monitor.pathUpdateHandler = { [state] path in state.withLock { $0 = (path.status == .satisfied && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)), path.usesInterfaceType(.cellular)) } }
        monitor.start(queue: DispatchQueue(label: "app.flightday.video.network"))
    }
    var connection: (wifi: Bool, cellular: Bool) { state.withLock { $0 } }
    deinit { monitor.cancel() }
}
public struct WallpaperVideoLibraryState: Sendable {
    public let options: WallpaperVideoOptions
    public let packs: [WallpaperVideoIndex.Entry]
    public let asset: WallpaperVideoLocalAsset?
    public let poster: WallpaperVideoLocalAsset?
    public let revision: Int
}
/// One actor owns cache metadata and the background session for the entire app.
public actor WallpaperVideoService {
    public static let shared = WallpaperVideoService()
    public static let sessionIdentifier = "app.flightday.wallpaper.video.v1"
    private let network = WallpaperVideoNetwork()
    private var cache: WallpaperVideoCache?
    private var downloads: WallpaperVideoDownloads?
    private var index: WallpaperVideoIndex?
    private var lastAttempt: Date?
    private var metadataRoot: URL?
    private var restoredIndex = false
    private var backgroundCompletion: (@MainActor @Sendable () -> Void)?
    private func store() throws -> WallpaperVideoCache {
        if let cache { return cache }
        let fm = FileManager.default
        #if os(iOS)
        let device: WallpaperVideoDevice = .pad // actual device is supplied to enable; cache cap adjusted below
        #else
        let device: WallpaperVideoDevice = .tv
        #endif
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let caches = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        metadataRoot = support.appendingPathComponent("FlightDay", isDirectory: true)
        let value = try WallpaperVideoCache(device: device, caches: caches, applicationSupport: support.appendingPathComponent("FlightDay", isDirectory: true))
        cache = value; return value
    }
    private func session(_ cache: WallpaperVideoCache, wifiOnly: Bool) -> WallpaperVideoDownloads? {
        if let downloads { return downloads }
        let value = WallpaperVideoDownloads(cache: cache, wifiOnly: wifiOnly) { Task { await Self.shared.finishBackgroundEvents() } }
        downloads = value; value?.reconcile(); return value
    }
    public func reconnect(completion: @escaping @MainActor @Sendable () -> Void) async {
        guard WallpaperFeature.available, !DemoHouse.enabled, let cache = try? store() else { await completion(); return }
        backgroundCompletion = completion
        let settings = await cache.settings(); _ = session(cache, wifiOnly: settings.wifiOnly)
    }
    private func finishBackgroundEvents() async {
        let callback = backgroundCompletion; backgroundCompletion = nil; await callback?()
    }
    private func metadata(_ url: URL, limit: Int, wifiOnly: Bool = true) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil; config.urlCredentialStorage = nil; config.urlCache = nil
        config.allowsCellularAccess = !wifiOnly; config.allowsExpensiveNetworkAccess = !wifiOnly; config.httpAdditionalHeaders = ["User-Agent":"FlightDay"]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let (bytes,response) = try await session.bytes(from: url)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200, response.url == url,
              response.expectedContentLength <= Int64(limit) else { throw WallpaperVideoError.response }
        var data = Data()
        for try await byte in bytes { guard data.count < limit else { throw WallpaperVideoError.response }; data.append(byte) }
        return data
    }
    public func catalogue() async throws -> [WallpaperVideoIndex.Entry] {
        guard WallpaperFeature.available, !DemoHouse.enabled else { return [] }
        _ = try store()
        if !restoredIndex, let root = metadataRoot {
            restoredIndex = true
            if let data = try? Data(contentsOf: root.appendingPathComponent("video-index.json")) { index = try? WallpaperVideoIndex.decode(data, from: WallpaperVideoIndex.url) }
            if let data = try? Data(contentsOf: root.appendingPathComponent("video-index-attempt.json")) { lastAttempt = try? JSONDecoder().decode(Date.self, from: data) }
        }
        guard WallpaperVideoPolicy.shouldCheckIndex(lastAttempt: lastAttempt, now: .now, idle: true, wifi: network.connection.wifi, demo: false) else { return index?.packs ?? [] }
        lastAttempt = .now
        if let root = metadataRoot {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try JSONEncoder().encode(lastAttempt).write(to: root.appendingPathComponent("video-index-attempt.json"), options: .atomic)
        }
        let url = WallpaperVideoIndex.url
        let data = try await metadata(url, limit: 1_000_000)
        index = try WallpaperVideoIndex.decode(data, from: url)
        if let root = metadataRoot { try data.write(to: root.appendingPathComponent("video-index.json"), options: .atomic) }
        return index?.packs ?? []
    }
    public func snapshot(pack: String?, includeAssets: Bool, device: WallpaperVideoDevice) async throws -> WallpaperVideoLibraryState {
        let cache = try store(), options = await cache.settings()
        let selected = WallpaperVideoPolicy.playablePack(requested: pack, enabled: options.enabledPacks,
                                                         cachedVersions: await cache.activeVersions(), listed: index?.packs)
        var asset: WallpaperVideoLocalAsset?, poster: WallpaperVideoLocalAsset?
        if includeAssets, let selected {
            asset = try await cache.current(pack: selected)
            poster = try await cache.current(pack: selected, poster: true)
        }
        if let current = asset, (device == .phone && network.connection.cellular && current.file.height > 720) || (device == .tv && !options.tv4K && current.file.height > 1080) { asset = nil }
        return WallpaperVideoLibraryState(options: options, packs: index?.packs ?? [], asset: includeAssets ? asset : nil, poster: poster, revision: await cache.revision())
    }
    public func revision() async throws -> Int { await (try store()).revision() }
    public func enable(_ reference: WallpaperVideoIndex.Entry, device: WallpaperVideoDevice) async throws {
        guard WallpaperFeature.available, !DemoHouse.enabled else { throw WallpaperVideoError.unavailable }
        let cache = try store(), settings = await cache.settings()
        guard network.connection.wifi || !settings.wifiOnly && network.connection.cellular else { throw WallpaperVideoError.unavailable }
        let data = try await metadata(reference.manifest, limit: 2_000_000, wifiOnly: settings.wifiOnly)
        let pack = try WallpaperVideoPack.decode(data, reference: reference)
        let requests = try await cache.enable(pack, device: device, cellular: network.connection.cellular, hardware: WallpaperVideoHardware.codecs(), userInitiated: true)
        guard let downloads = session(cache, wifiOnly: settings.wifiOnly) else { throw WallpaperVideoError.disabled }
        downloads.reconcile()
        for request in requests { try await downloads.enqueue(request) }
    }
    public func maintain(device: WallpaperVideoDevice) async throws {
        guard WallpaperFeature.available, !DemoHouse.enabled else { return }
        let cache = try store(), options = await cache.settings()
        guard !options.enabledPacks.isEmpty else { return }
        _ = session(cache, wifiOnly: options.wifiOnly)
        let references = try await catalogue()
        for reference in references where options.enabledPacks.contains(reference.pack) {
            if await cache.needsRepair(pack: reference.pack, version: reference.version) { try await enable(reference, device: device) }
        }
    }
    public func remove(_ pack: String) async throws {
        let cache = try store(), settings = await cache.settings()
        if let downloads = session(cache, wifiOnly: settings.wifiOnly) { try await downloads.remove(pack: pack) }
        else { try await cache.remove(pack: pack) }
    }
    public func configure(wifiOnly: Bool, tv4K: Bool, device: WallpaperVideoDevice) async throws {
        let cache = try store()
        downloads?.invalidate(); downloads = nil
        try await cache.configure(wifiOnly: wifiOnly, tv4K: tv4K)
        try? await maintain(device: device)
    }
}
#endif
