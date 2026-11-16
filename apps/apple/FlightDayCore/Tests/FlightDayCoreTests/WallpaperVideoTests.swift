import Foundation
import Testing
@testable import FlightDayCore

@Suite struct WallpaperVideoTests {
    private let manifest = URL(string: "https://media.flightday.app/packs/v1/launches/1/manifest.json")!
    private func fixture() throws -> Data {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/wallpaper-launches-v1.json")
        return try Data(contentsOf: path)
    }
    private func pack() throws -> WallpaperVideoPack { try .decode(fixture(), from: manifest) }
    private func mutate(_ body: (inout [String: Any]) -> Void) throws -> Data {
        var value = try #require(JSONSerialization.jsonObject(with: fixture()) as? [String: Any])
        body(&value); return try JSONSerialization.data(withJSONObject: value)
    }
    @Test func deliveredLaunchesManifest() throws {
        let pack = try pack()
        #expect(pack.id == "launches" && pack.version == "1")
        #expect(pack.clips.count == 4)
        #expect(pack.clips.flatMap(\.variants).count == 28)
        #expect(pack.clips.allSatisfy { $0.credit.hasPrefix("Real footage · ") })
    }
    @Test func relativeURLsStayBesideManifest() throws {
        let data = try mutate { value in
            var clips = value["clips"] as! [[String: Any]]
            for i in clips.indices {
                var variants = clips[i]["variants"] as! [[String: Any]]
                for j in variants.indices { variants[j]["url"] = URL(string: variants[j]["url"] as! String)!.lastPathComponent }
                clips[i]["variants"] = variants
            }
            value["clips"] = clips
        }
        let decoded = try WallpaperVideoPack.decode(data, from: manifest)
        let original = try pack()
        #expect(decoded.clips.first?.variants.first?.url == original.clips.first?.variants.first?.url)
    }
    @Test(arguments: ["https://evil.example/movie.mp4", "//evil.example/movie.mp4", "../movie.mp4", "%2e%2e/movie.mp4",
                      "%252e%252e/movie.mp4", "..%2fmovie.mp4", "https://user:pass@media.flightday.app/packs/v1/launches/1/x.mp4",
                      "https://media.flightday.app:443/packs/v1/launches/1/x.mp4", "x.mp4?token=secret", "x.mp4#fragment",
                      "https://media.flightday.app/packs/v1/earth/1/x.mp4", "https://media.flightday.app/packs/v1/launches/2/x.mp4"])
    func rejectMediaEscapes(_ input: String) {
        #expect(throws: WallpaperVideoError.self) { try WallpaperVideoPack.mediaURL(input, relativeTo: manifest, pack: "launches", version: "1") }
    }
    @Test func rejectsOversizedVariants() throws {
        let data = try mutate { value in
            var clips = value["clips"] as! [[String: Any]], variants = clips[0]["variants"] as! [[String: Any]]
            variants[0]["bytes"] = 26_214_401; clips[0]["variants"] = variants; value["clips"] = clips
        }
        #expect(throws: WallpaperVideoError.self) { try WallpaperVideoPack.decode(data, from: manifest) }
    }
    @Test func rejectsCreditMismatch() throws {
        let data = try mutate { value in
            var clips = value["clips"] as! [[String: Any]]; clips[0]["credit"] = "Real footage · Wrong attribution"; value["clips"] = clips
        }
        #expect(throws: WallpaperVideoError.self) { try WallpaperVideoPack.decode(data, from: manifest) }
    }
    @Test func codecPriorityAndResolution() throws {
        let clip = try #require(pack().clips.first); var options = WallpaperVideoOptions()
        #expect(options.tv4K == false && options.wifiOnly && options.enabledPacks.isEmpty)
        #expect(WallpaperVideoChoice.select(clip, device: .pad, cellular: false, options: options, hardware: [.av1,.hevc,.h264])?.codec == .av1)
        #expect(WallpaperVideoChoice.select(clip, device: .pad, cellular: false, options: options, hardware: [.hevc,.h264])?.codec == .hevc)
        #expect(WallpaperVideoChoice.select(clip, device: .pad, cellular: false, options: options, hardware: [.h264])?.codec == .h264)
        #expect(WallpaperVideoChoice.select(clip, device: .pad, cellular: false, options: options, hardware: []) == nil)
        #expect(WallpaperVideoChoice.select(clip, device: .phone, cellular: true, options: options, hardware: [.hevc])?.height == 720)
        #expect(WallpaperVideoChoice.select(clip, device: .tv, cellular: false, options: options, hardware: [.av1,.hevc])?.height == 1080)
        options.tv4K = true
        let tv = WallpaperVideoChoice.select(clip, device: .tv, cellular: false, options: options, hardware: [.av1,.hevc])
        #expect(tv?.height == 2160 && tv?.codec == .hevc)
        #expect(WallpaperVideoChoice.select(clip, device: .phone, cellular: false, options: options, hardware: [.hevc])?.height == 1080)
        #expect(WallpaperVideoChoice.select(clip, device: .staticPoster, cellular: false, options: options, hardware: [.hevc]) == nil)
    }
    @Test func earthWithout2160Uses1080() throws {
        let original = try #require(pack().clips.first)
        let earth = WallpaperVideoClip(id: "earth", title: original.title, credit: original.credit, licence: original.licence,
            sourceURL: original.sourceURL, duration: original.duration, posters: original.posters, variants: original.variants.filter { $0.height != 2160 })
        var options = WallpaperVideoOptions(); options.tv4K = true
        let selected = WallpaperVideoChoice.select(earth, device: .tv, cellular: false, options: options, hardware: [.av1,.hevc])
        #expect(selected?.height == 1080 && selected?.codec == .av1)
    }
    @Test func indexPinsBothDeliveredPacks() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let index = try WallpaperVideoIndex.decode(Data(contentsOf: folder.appendingPathComponent("wallpaper-video-index-v1.json")), from: WallpaperVideoIndex.url)
        #expect(Set(index.packs.map(\.pack)) == ["earth","launches"])
        #expect(WallpaperVideoIndex.url.absoluteString == "https://media.flightday.app/packs/v1/index.json")
        let indexData = try Data(contentsOf: folder.appendingPathComponent("wallpaper-video-index-v1.json"))
        #expect(throws: WallpaperVideoError.self) {
            try WallpaperVideoIndex.decode(indexData, from: URL(string: "https://media.flightday.app/index.json")!)
        }
        for entry in index.packs {
            let data = try Data(contentsOf: folder.appendingPathComponent("wallpaper-" + entry.pack + "-v1.json"))
            let pack = try WallpaperVideoPack.decode(data, reference: entry)
            if entry.pack == "earth" {
                #expect(pack.clips.count == 6)
                #expect(pack.clips.flatMap(\.variants).allSatisfy { $0.height <= 1080 })
                var options = WallpaperVideoOptions(); options.tv4K = true
                for clip in pack.clips {
                    #expect(WallpaperVideoChoice.select(clip, device: .tv, cellular: false, options: options, hardware: [.av1,.hevc,.h264])?.height == 1080)
                }
            }
            var changed = data; changed.append(0x20)
            #expect(throws: WallpaperVideoError.self) { try WallpaperVideoPack.decode(changed, reference: entry) }
        }
    }
    @Test func hashAndSizeMustBothMatch() throws {
        let bytes = Data("abc".utf8), temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try bytes.write(to: temporary)
        let expected = WallpaperVideoFile(url: manifest, bytes: 3, sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", height: 720, width: 1280, codec: .h264, fps: 30)
        try WallpaperVideoHash.verify(temporary, expected: expected)
        try Data("abd".utf8).write(to: temporary)
        #expect(throws: WallpaperVideoError.self) { try WallpaperVideoHash.verify(temporary, expected: expected) }
        try Data("abcd".utf8).write(to: temporary)
        #expect(throws: WallpaperVideoError.self) { try WallpaperVideoHash.verify(temporary, expected: expected) }
    }
    @Test func nightDemoPauseAndUpdatePolicy() {
        #expect(WallpaperVideoPolicy.presentation(feature: true, demo: true, verified: true, frameBudget: 30, night: false, bedroom: false, foreground: true, reduceMotion: false) == .scenes)
        #expect(WallpaperVideoPolicy.presentation(feature: false, demo: false, verified: true, frameBudget: 30, night: false, bedroom: false, foreground: true, reduceMotion: false) == .scenes)
        #expect(WallpaperVideoPolicy.presentation(feature: true, demo: false, verified: true, frameBudget: 30, night: true, bedroom: true, foreground: true, reduceMotion: false) == .black)
        #expect(WallpaperVideoPolicy.presentation(feature: true, demo: false, verified: true, frameBudget: 30, night: true, bedroom: false, foreground: true, reduceMotion: false) == .poster(dim: 0.1))
        #expect(WallpaperVideoPolicy.presentation(feature: true, demo: false, verified: true, frameBudget: 0, night: false, bedroom: false, foreground: true, reduceMotion: false) == .scenes)
        #expect(WallpaperVideoPolicy.presentation(feature: true, demo: false, verified: true, frameBudget: 30, night: false, bedroom: false, foreground: false, reduceMotion: false) == .scenes)
        #expect(WallpaperVideoPolicy.presentation(feature: true, demo: false, verified: true, frameBudget: 30, night: false, bedroom: false, foreground: true, reduceMotion: true) == .scenes)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(!WallpaperVideoPolicy.shouldCheckIndex(lastAttempt: now.addingTimeInterval(-86399), now: now, idle: true, wifi: true, demo: false))
        #expect(WallpaperVideoPolicy.shouldCheckIndex(lastAttempt: now.addingTimeInterval(-86400), now: now, idle: true, wifi: true, demo: false))
        #expect(!WallpaperVideoPolicy.shouldCheckIndex(lastAttempt: nil, now: now, idle: true, wifi: false, demo: false))
    }
}
