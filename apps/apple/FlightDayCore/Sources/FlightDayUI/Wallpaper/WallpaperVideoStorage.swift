#if os(iOS) || os(macOS) || os(tvOS)
import SwiftUI
import FlightDayCore
import ImageIO

@MainActor final class WallpaperVideoLibrary: ObservableObject {
    @Published var packs: [WallpaperVideoIndex.Entry] = []
    @Published var options = WallpaperVideoOptions()
    @Published var asset: WallpaperVideoLocalAsset?
    @Published var poster: WallpaperVideoLocalAsset?
    @Published var busy: String?
    @Published var message: String?
    private var revision = -1
    private var selectedPack: String?
    private var rejected: String?
    func reject(_ hash: String) { rejected = hash; asset = nil; poster = nil }
    func refresh(pack: String? = nil, assets: Bool = false) async {
        guard WallpaperFeature.available, !DemoHouse.enabled else { return }
        do {
            let changed = try await WallpaperVideoService.shared.revision()
            if changed == revision && assets && selectedPack == pack && (asset != nil || rejected != nil) { return }
            selectedPack = pack
            if assets && asset == nil { try? await WallpaperVideoService.shared.maintain(device: device) }
            let value = try await WallpaperVideoService.shared.snapshot(pack: pack, includeAssets: assets, device: device)
            options = value.options; packs = value.packs; revision = value.revision
            if assets {
                asset = value.asset?.file.sha256 == rejected || value.poster == nil ? nil : value.asset
                poster = asset == nil ? nil : value.poster
            }
        } catch { asset = nil; poster = nil }
    }
    func catalogue() async {
        do { packs = try await WallpaperVideoService.shared.catalogue(); await refresh() }
        catch { message = "Packs are unavailable. Scenes remain available." }
    }
    var device: WallpaperVideoDevice {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone ? .phone : .pad
        #elseif os(tvOS)
        .tv
        #else
        .mac
        #endif
    }
    func download(_ pack: WallpaperVideoIndex.Entry) async {
        busy = pack.pack; message = nil; defer { busy = nil }
        do { try await WallpaperVideoService.shared.enable(pack, device: device) }
        catch { message = "Download couldn't start. Scenes remain available." }
        await refresh()
    }
    func remove(_ id: String) async {
        do { try await WallpaperVideoService.shared.remove(id); await refresh() }
        catch { message = "Couldn't remove this pack. Try again." }
    }
    func configure(wifi: Bool, fourK: Bool) async {
        do { try await WallpaperVideoService.shared.configure(wifiOnly: wifi, tv4K: fourK, device: device); await refresh() }
        catch { message = "Couldn't save download settings." }
    }
}
struct WallpaperVideoStorage: View {
    @Environment(AppModel.self) private var model
    @StateObject private var library = WallpaperVideoLibrary()
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Video loops").font(.headline)
            if DemoHouse.enabled { Text("The demo uses scenes. Video packs aren't downloaded.") }
            else {
                Toggle("Download on Wi-Fi only", isOn: Binding(get: { library.options.wifiOnly }, set: { value in
                    Task { await library.configure(wifi: value, fourK: library.options.tv4K) }
                }))
                #if os(tvOS)
                Toggle("4K video loops", isOn: Binding(get: { library.options.tv4K }, set: { value in
                    Task { await library.configure(wifi: library.options.wifiOnly, fourK: value) }
                }))
                Text("Earth from orbit plays at 1080p.").font(.caption)
                #endif
                ForEach(library.packs, id: \.pack) { pack in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(pack.pack == "earth" ? "Earth from orbit" : pack.pack.capitalized).font(.headline)
                        HStack {
                            Button(library.busy == pack.pack ? "Starting…" : library.options.enabledPacks.contains(pack.pack) ? "Retry download" : "Download") {
                                Task { await library.download(pack) }
                            }.disabled(library.busy != nil)
                            if library.options.enabledPacks.contains(pack.pack) {
                                Button("Use as wallpaper") {
                                    var prefs = model.screen
                                    prefs.ambient = "wallpaper"; prefs.wallpaper.source = "video"; prefs.wallpaper.pack = pack.pack
                                    model.update(screenID: model.currentScreenID, prefs)
                                }
                                Button("Remove") { Task { await library.remove(pack.pack) } }
                            }
                        }.buttonStyle(OButtonStyle())
                    }.padding(.vertical, 8)
                }
                Text("Scenes show until a verified pack is ready. Downloads use this device's cache.").font(.caption)
                if let message = library.message { Text(message).font(.caption) }
            }
        }.accessibilityIdentifier("wallpaper-video-storage")
        .task {
            await library.catalogue()
            while !Task.isCancelled {
                if library.packs.isEmpty { await library.catalogue() } else { await library.refresh() }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}
struct WallpaperVideoCachedPoster: View {
    let url: URL?
    @State private var image: CGImage?
    var body: some View {
        GeometryReader { geometry in
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill().frame(width: geometry.size.width, height: geometry.size.height).clipped() }
            else { WallpaperPosterView(scene: "earth") }
        }.task(id: url) {
            image = url.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        }
    }
}
struct WallpaperVideoBackground: View {
    let asset: WallpaperVideoLocalAsset
    let poster: WallpaperVideoLocalAsset?
    let budget: Int
    let night: Bool
    let foreground: Bool
    let motion: Bool
    var onFailure: () -> Void
    @StateObject private var player = WallpaperVideoPlayer()
    var body: some View {
        Group {
            if night { ZStack { Color.black; WallpaperVideoCachedPoster(url: poster?.url).opacity(0.1) } }
            else { WallpaperVideoSurface(player: player) { WallpaperVideoCachedPoster(url: poster?.url) } }
        }
        .task(id: "\(asset.file.sha256)-\(budget)-\(night)-\(foreground)-\(motion)") {
            _ = await player.update(asset, frameBudget: budget, night: night, bedroom: false, foreground: foreground, reduceMotion: motion)
        }
        .onChange(of: player.failed) { _, failed in if failed { onFailure() } }
        .onDisappear { player.stop() }
    }
}
#endif
