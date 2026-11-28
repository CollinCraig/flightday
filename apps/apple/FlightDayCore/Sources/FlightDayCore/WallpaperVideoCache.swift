import Foundation

/// Tickets are persisted before URLSession starts. A late completion cannot revive a removed pack.
public struct WallpaperVideoRequest: Codable, Sendable, Equatable {
    public let pack: String
    public let version: String
    public let generation: UUID
    public let manifestURL: URL
    public let file: WallpaperVideoFile
}
public struct WallpaperVideoLocalAsset: Sendable {
    public let url: URL
    public let file: WallpaperVideoFile
    public let credit: String
    // Only the verifying cache can construct a player asset.
    init(url: URL, file: WallpaperVideoFile, credit: String) { self.url = url; self.file = file; self.credit = credit }
}
public actor WallpaperVideoCache {
    public nonisolated let incomingURL: URL
    private let directory: URL
    private let preferencesURL: URL
    private let metadataURL: URL
    private var cap: Int64
    private var changeRevision = 0
    public func revision() -> Int { changeRevision }
    private var options: WallpaperVideoOptions
    private var state: State
    private struct Entry: Codable { var file: WallpaperVideoFile; var used: Date }
    private struct Clip: Codable { var id: String; var credit: String; var movie: String; var poster: String }
    private struct Pending: Codable { var generation: UUID; var version: String; var files: [WallpaperVideoFile]; var clips: [Clip]; var tv4K: Bool }
    private struct Active: Codable { var version: String; var hashes: Set<String>; var clips: [Clip]; var tv4K: Bool }
    private struct State: Codable {
        var entries: [String: Entry] = [:]
        var pending: [String: Pending] = [:]
        var active: [String: Active] = [:]
        var resumeHashes: [String: String] = [:]
        var capBytes: Int64 = 400_000_000
    }
    public init(device: WallpaperVideoDevice, caches: URL, applicationSupport: URL) throws {
        let directory = caches.appendingPathComponent("FlightDay/WallpaperVideo/v1", isDirectory: true)
        let preferences = applicationSupport.appendingPathComponent("wallpaper-video-options.v1.json")
        let metadata = directory.appendingPathComponent("cache.json")
        self.directory = directory; incomingURL = directory.appendingPathComponent("Incoming", isDirectory: true)
        preferencesURL = preferences; metadataURL = metadata; cap = device.cacheBytes
        // Corrupt preferences/metadata fail closed; never replace them with default-save data.
        options = FileManager.default.fileExists(atPath: preferences.path) ? try JSONDecoder().decode(WallpaperVideoOptions.self, from: Data(contentsOf: preferences)) : WallpaperVideoOptions()
        state = FileManager.default.fileExists(atPath: metadata.path) ? try JSONDecoder().decode(State.self, from: Data(contentsOf: metadata)) : State()
        cap = min(device.cacheBytes, max(0, state.capBytes))
    }
    public func settings() -> WallpaperVideoOptions { options }
    /// The verified version each pack plays now (pack id to version).
    public func activeVersions() -> [String: String] { state.active.mapValues(\.version) }
    public func needsRepair(pack: String, version: String) -> Bool {
        if state.pending[pack]?.version == version { return false }
        guard let active = state.active[pack], active.version == version, active.tv4K == options.tv4K else { return true }
        return active.hashes.contains { hash in
            guard let file = state.entries[hash]?.file, WallpaperVideoPack.validHash(file.sha256) else { return true }
            return !FileManager.default.fileExists(atPath: directory.appendingPathComponent(file.cacheName).path)
        }
    }

    public func configure(wifiOnly: Bool, tv4K: Bool) throws {
        options.wifiOnly = wifiOnly; options.tv4K = tv4K; try save()
    }
    /// Call only from explicit Settings → Storage enable, or next-use repair of an already enabled pack.
    public func enable(_ pack: WallpaperVideoPack, device: WallpaperVideoDevice, cellular: Bool,
                       hardware: Set<WallpaperVideoCodec>, userInitiated: Bool) throws -> [WallpaperVideoRequest] {
        guard WallpaperFeature.available, !DemoHouse.enabled, device != .staticPoster,
              userInitiated || options.enabledPacks.contains(pack.id) else { throw WallpaperVideoError.disabled }
        if options.wifiOnly && cellular { throw WallpaperVideoError.unavailable }
        cap = device.cacheBytes
        let selected = try pack.clips.map { clip -> WallpaperVideoFile in
            guard let file = WallpaperVideoChoice.select(clip, device: device, cellular: cellular, options: options, hardware: hardware) else { throw WallpaperVideoError.unavailable }
            return file
        }
        let posters = pack.clips.compactMap { $0.posters.first(where: { $0.height == 1080 }) }
        let files = Array(Set(selected + posters))
        guard files.reduce(Int64(0), { $0 + $1.bytes }) <= cap else { throw WallpaperVideoError.capacity }
        try clearResumeData(pack: pack.id)
        let generation = UUID()
        let clips = zip(pack.clips,selected).map { clip,file in
            Clip(id: clip.id, credit: clip.credit, movie: file.sha256,
                 poster: clip.posters.first(where: { $0.height == 1080 })!.sha256)
        }
        state.pending[pack.id] = Pending(generation: generation, version: pack.version, files: files, clips: clips, tv4K: options.tv4K)
        options.enabledPacks.insert(pack.id)
        try save()
        var requests: [WallpaperVideoRequest] = []
        for file in files {
            let url = directory.appendingPathComponent(file.cacheName)
            if (try? WallpaperVideoHash.verify(url, expected: file)) != nil {
                state.entries[file.sha256] = Entry(file: file, used: .now)
            } else {
                requests.append(WallpaperVideoRequest(pack: pack.id, version: pack.version, generation: generation, manifestURL: pack.manifestURL, file: file))
            }
        }
        try activateIfComplete(pack.id); try save()
        return requests
    }
    private func resumeName(_ request: WallpaperVideoRequest) -> String {
        request.generation.uuidString + "-" + request.file.sha256 + ".resume"
    }
    public func keepResumeData(_ data: Data, for request: WallpaperVideoRequest) throws {
        guard permits(request), data.count <= 2_000_000 else { return }
        let name = resumeName(request)
        try data.write(to: incomingURL.appendingPathComponent(name), options: .atomic)
        state.resumeHashes[name] = WallpaperVideoHash.digest(data); try evict(); try save()
    }
    public func resumeData(for request: WallpaperVideoRequest) -> Data? {
        guard permits(request) else { return nil }
        let name = resumeName(request)
        guard let expected = state.resumeHashes[name], let data = try? Data(contentsOf: incomingURL.appendingPathComponent(name)),
              data.count <= 2_000_000, WallpaperVideoHash.digest(data) == expected else { return nil }
        return data
    }
    public func permits(_ request: WallpaperVideoRequest) -> Bool {
        guard WallpaperFeature.available, !DemoHouse.enabled, options.enabledPacks.contains(request.pack),
              WallpaperVideoPack.validHash(request.file.sha256), request.file.bytes > 0,
              request.file.bytes <= WallpaperVideoPack.maxFileBytes,
              let pending = state.pending[request.pack], pending.generation == request.generation,
              pending.version == request.version, pending.files.contains(request.file),
              (try? WallpaperVideoPack.mediaURL(request.file.url.absoluteString, relativeTo: request.manifestURL, pack: request.pack, version: request.version)) == request.file.url else { return false }
        return true
    }
    /// Serial admission and task.resume happen in one actor turn, before disable can revoke the ticket.
    public func authorize(_ request: WallpaperVideoRequest, start: @Sendable () -> Void) -> Bool {
        guard permits(request) else { return false }; start(); return true
    }
    public func ingest(_ temporary: URL, request: WallpaperVideoRequest, responseURL: URL?, status: Int) throws {
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard permits(request), status == 200, responseURL == request.file.url else { throw WallpaperVideoError.response }
        try WallpaperVideoHash.verify(temporary, expected: request.file)
        let destination = directory.appendingPathComponent(request.file.cacheName)
        if (try? WallpaperVideoHash.verify(destination, expected: request.file)) != nil {
            state.entries[request.file.sha256] = Entry(file: request.file, used: .now)
        } else {
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.moveItem(at: temporary, to: destination)
            state.entries[request.file.sha256] = Entry(file: request.file, used: .now)
        }
        let name = resumeName(request)
        state.resumeHashes.removeValue(forKey: name); try? FileManager.default.removeItem(at: incomingURL.appendingPathComponent(name))
        try evict(); try activateIfComplete(request.pack); try save()
    }
    /// During an update this still returns the previous verified version, including its own credit.
    public func current(pack: String, clipID: String? = nil, poster: Bool = false) throws -> WallpaperVideoLocalAsset? {
        guard WallpaperFeature.available, !DemoHouse.enabled, options.enabledPacks.contains(pack),
              let active = state.active[pack],
              let clip = active.clips.first(where: { clipID == nil || $0.id == clipID }),
              let entry = state.entries[poster ? clip.poster : clip.movie] else { return nil }
        let file = entry.file
        guard WallpaperVideoPack.validHash(file.sha256), file.bytes > 0, file.bytes <= WallpaperVideoPack.maxFileBytes else { throw WallpaperVideoError.integrity }
        let url = directory.appendingPathComponent(file.cacheName)
        do { try WallpaperVideoHash.verify(url, expected: file) }
        catch { state.entries.removeValue(forKey: file.sha256); try save(); return nil }
        state.entries[file.sha256] = Entry(file: file, used: .now)
        return WallpaperVideoLocalAsset(url: url, file: file, credit: clip.credit)
    }
    /// The downloader cancels matching tasks after revocation; late callbacks are rejected by permits().
    public func remove(pack: String) throws {
        try clearResumeData(pack: pack)
        options.enabledPacks.remove(pack); state.pending.removeValue(forKey: pack); state.active.removeValue(forKey: pack)
        try removeUnreferenced(); try save()
    }
    private func activateIfComplete(_ pack: String) throws {
        guard let pending = state.pending[pack], pending.files.allSatisfy({ file in
            state.entries[file.sha256] != nil && FileManager.default.fileExists(atPath: directory.appendingPathComponent(file.cacheName).path)
        }) else { return }
        state.active[pack] = Active(version: pending.version, hashes: Set(pending.files.map(\.sha256)), clips: pending.clips, tv4K: pending.tv4K)
        state.pending.removeValue(forKey: pack)
        try removeUnreferenced()
    }
    private func clearResumeData(pack: String) throws {
        guard let pending = state.pending[pack] else { return }
        let prefix = pending.generation.uuidString + "-"
        for name in Array(state.resumeHashes.keys) where name.hasPrefix(prefix) && !name.contains("/") && !name.contains("\\") {
            try? FileManager.default.removeItem(at: incomingURL.appendingPathComponent(name))
            state.resumeHashes.removeValue(forKey: name)
        }
    }
    private func removeUnreferenced() throws {
        let retained = Set(state.active.values.flatMap { $0.hashes }).union(state.pending.values.flatMap { $0.files.map(\.sha256) })
        for key in Array(state.entries.keys) where !retained.contains(key) { try deleteEntry(key) }
    }
    private func evict() throws {
        var total = state.entries.values.reduce(Int64(0)) { $0 + $1.file.bytes }
        // Resume files share the cap; discard resumptions before evicting verified movies.
        for name in Array(state.resumeHashes.keys) where !name.contains("/") && !name.contains("\\") {
            let url = incomingURL.appendingPathComponent(name)
            let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            if total + bytes > cap { try? FileManager.default.removeItem(at: url); state.resumeHashes.removeValue(forKey: name) }
            else { total += bytes }
        }
        for (key,entry) in state.entries.sorted(by: { $0.value.used < $1.value.used }) where total > cap {
            try deleteEntry(key); total -= entry.file.bytes
        }
    }
    private func deleteEntry(_ key: String) throws {
        guard let entry = state.entries[key], WallpaperVideoPack.validHash(entry.file.sha256) else { throw WallpaperVideoError.integrity }
        let url = directory.appendingPathComponent(entry.file.cacheName)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        state.entries.removeValue(forKey: key)
    }
    private func save() throws {
        changeRevision += 1
        state.capBytes = cap
        try FileManager.default.createDirectory(at: incomingURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: preferencesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(options).write(to: preferencesURL, options: .atomic)
        try JSONEncoder().encode(state).write(to: metadataURL, options: .atomic)
    }
}
