import Foundation
import CryptoKit

public enum WallpaperVideoError: Error, Equatable {
    case manifest, origin, metadata, variant, integrity, disabled, unavailable, response, capacity
}
public enum WallpaperVideoCodec: String, Codable, CaseIterable, Sendable, Hashable {
    case av1, hevc, h264
}
public enum WallpaperVideoDevice: Sendable, Equatable {
    case phone, pad, mac, tv, staticPoster
    public var cacheBytes: Int64 { self == .phone ? 200_000_000 : 400_000_000 }
}
public struct WallpaperVideoOptions: Codable, Sendable, Equatable {
    public var enabledPacks: Set<String> = []
    public var wifiOnly = true
    public var tv4K = false
    public init() {}
}
public struct WallpaperVideoFile: Codable, Sendable, Hashable {
    public let url: URL
    public let bytes: Int64
    public let sha256: String
    public let height: Int
    public let width: Int
    public let codec: WallpaperVideoCodec?
    public let fps: Double?
    public var cacheName: String { sha256 + (codec == nil ? ".webp" : ".mp4") }
}
public struct WallpaperVideoClip: Sendable {
    public let id: String
    public let title: String
    public let credit: String
    public let licence: String
    public let sourceURL: URL
    public let duration: Double
    public let posters: [WallpaperVideoFile]
    public let variants: [WallpaperVideoFile]
}
public struct WallpaperVideoPack: Sendable {
    public let id: String
    public let version: String
    public let title: String
    public let manifestURL: URL
    public let clips: [WallpaperVideoClip]
    public static let maxFileBytes: Int64 = 25 * 1_024 * 1_024

    private struct Raw: Decodable {
        let pack: String, version: String, title: String, licence_summary: String
        let clips: [Clip]
        struct File: Decodable {
            let url: String, sha256: String
            let bytes: Int64
            let height: Int, width: Int
            let codec: WallpaperVideoCodec?
            let fps: Double?, kbps: Double?, vmaf: Double?
        }
        struct Clip: Decodable {
            let id: String, title: String, credit: String, licence: String, source_url: String
            let duration_s: Double
            let poster: [String: File]
            let variants: [File]
            let provenance: Provenance
        }
        struct Provenance: Decodable {
            let source_url: String, creator: String, licence: String, notice: String, no_endorsement: String
            let original_sha256: String
            let original_bytes: Int64
            let processing: [String]
        }
    }
    public static func validToken(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 64 && text.first != "-" && text.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45
        }
    }
    public static func validHash(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    /// The contract uses absolute media URLs. For robustness, relative paths resolve beside the manifest, never the index.
    /// Only immutable same-origin files are accepted.
    public static func mediaURL(_ text: String, relativeTo manifest: URL, pack: String, version: String) throws -> URL {
        var decoded = text
        for _ in 0..<4 {
            if decoded.contains("\\") || decoded.split(separator: "/").contains("..") { throw WallpaperVideoError.origin }
            let next = decoded.removingPercentEncoding ?? decoded
            if next == decoded { break }; decoded = next
        }
        guard !decoded.contains("%"), !decoded.contains("\\"), !decoded.split(separator: "/").contains(".."),
              validToken(pack), validToken(version), !text.hasPrefix("//"),
              let url = URL(string: text, relativeTo: manifest)?.absoluteURL,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.scheme == "https", parts.host == "media.flightday.app", parts.port == nil,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              url.path.hasPrefix("/packs/v1/\(pack)/\(version)/") else { throw WallpaperVideoError.origin }
        return url
    }
    public static func decode(_ data: Data, from manifest: URL) throws -> Self {
        guard data.count <= 2_000_000 else { throw WallpaperVideoError.manifest }
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        guard validToken(raw.pack), validToken(raw.version), !raw.title.isEmpty, !raw.licence_summary.isEmpty,
              !raw.clips.isEmpty, raw.clips.count <= 16,
              Set(raw.clips.map(\.id)).count == raw.clips.count else { throw WallpaperVideoError.manifest }
        let checked = try mediaURL(manifest.absoluteString, relativeTo: manifest, pack: raw.pack, version: raw.version)
        guard checked.lastPathComponent == "manifest.json" else { throw WallpaperVideoError.origin }
        var clips: [WallpaperVideoClip] = []
        for clip in raw.clips {
            let p = clip.provenance
            guard validToken(clip.id), !clip.title.isEmpty, clip.credit.hasPrefix("Real footage · "),
                  p.notice == clip.credit, p.source_url == clip.source_url, p.licence == clip.licence,
                  !p.creator.isEmpty, !p.no_endorsement.isEmpty, !p.processing.isEmpty,
                  validHash(p.original_sha256), p.original_bytes > 0,
                  clip.duration_s.isFinite, (24...30).contains(clip.duration_s),
                  let source = URL(string: clip.source_url), source.scheme == "https",
                  clip.licence.contains("Public domain: NASA-created footage") || clip.licence.contains("CC BY-SA 3.0 IGO")
            else { throw WallpaperVideoError.metadata }
            func file(_ f: Raw.File, poster: Bool) throws -> WallpaperVideoFile {
                let url = try mediaURL(f.url, relativeTo: manifest, pack: raw.pack, version: raw.version)
                guard f.bytes > 0, f.bytes <= maxFileBytes, validHash(f.sha256),
                      [720,1080,2160].contains(f.height), f.width == f.height * 16 / 9 else { throw WallpaperVideoError.variant }
                if poster {
                    guard f.codec == nil, [720,1080].contains(f.height), url.pathExtension == "webp" else { throw WallpaperVideoError.variant }
                } else {
                    guard let codec = f.codec, let fps = f.fps, fps.isFinite, fps > 0, fps <= 30,
                          let kbps = f.kbps, kbps.isFinite, kbps > 0, url.pathExtension == "mp4" else { throw WallpaperVideoError.variant }
                    if f.height == 2160 {
                        guard codec == .hevc, kbps <= 8_000, (f.vmaf ?? 0) >= 93 else { throw WallpaperVideoError.variant }
                    } else {
                        let cap: Double = f.height == 720 ? (codec == .av1 ? 1_500 : codec == .hevc ? 2_000 : 3_000)
                            : (codec == .av1 ? 3_000 : codec == .hevc ? 4_000 : 6_000)
                        guard kbps <= cap else { throw WallpaperVideoError.variant }
                    }
                }
                return WallpaperVideoFile(url: url, bytes: f.bytes, sha256: f.sha256, height: f.height, width: f.width, codec: f.codec, fps: f.fps)
            }
            let posters = try clip.poster.values.map { try file($0, poster: true) }
            let variants = try clip.variants.map { try file($0, poster: false) }
            guard !variants.isEmpty, posters.contains(where: { $0.height == 1080 }),
                  Set(variants.map { "\($0.height)-\($0.codec!.rawValue)" }).count == variants.count else { throw WallpaperVideoError.variant }
            clips.append(WallpaperVideoClip(id: clip.id, title: clip.title, credit: clip.credit, licence: clip.licence,
                sourceURL: source, duration: clip.duration_s, posters: posters, variants: variants))
        }
        for codec in WallpaperVideoCodec.allCases {
            for height in [720,1080] {
                let bytes = clips.flatMap(\.variants).filter { $0.codec == codec && $0.height == height }.reduce(Int64(0)) { $0 + $1.bytes }
                // The 1080p pack budget is specified for HEVC; 720p applies to each codec.
                if height == 720 && bytes > 50_000_000 || height == 1080 && codec == .hevc && bytes > 100_000_000 { throw WallpaperVideoError.capacity }
            }
        }
        return Self(id: raw.pack, version: raw.version, title: raw.title, manifestURL: checked, clips: clips)
    }
}

public enum WallpaperVideoChoice {
    /// Resolution is chosen first; opt-in TV 4K may use HEVC even if 1080p AV1 is available.
    /// Missing Earth 2160p naturally selects 1080p. No software-decoding fallback.
    public static func select(_ clip: WallpaperVideoClip, device: WallpaperVideoDevice, cellular: Bool,
                              options: WallpaperVideoOptions, hardware: Set<WallpaperVideoCodec>) -> WallpaperVideoFile? {
        guard device != .staticPoster else { return nil }
        let maximum = device == .tv && options.tv4K ? 2160 : device == .phone && cellular ? 720 : 1080
        for height in [2160,1080,720] where height <= maximum {
            for codec in WallpaperVideoCodec.allCases where hardware.contains(codec) {
                if let file = clip.variants.first(where: { $0.height == height && $0.codec == codec }) { return file }
            }
        }
        return nil
    }
}
public enum WallpaperVideoHash {
    public static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    public static func verify(_ file: URL, expected: WallpaperVideoFile) throws {
        guard WallpaperVideoPack.validHash(expected.sha256), expected.bytes > 0 else { throw WallpaperVideoError.integrity }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize.map(Int64.init) == expected.bytes,
              expected.bytes <= WallpaperVideoPack.maxFileBytes else { throw WallpaperVideoError.integrity }
        let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty { hash.update(data: bytes) }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == expected.sha256 else { throw WallpaperVideoError.integrity }
    }
}
