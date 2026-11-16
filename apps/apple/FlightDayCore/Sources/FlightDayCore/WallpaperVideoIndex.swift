import Foundation

public struct WallpaperVideoIndex: Sendable {
    public struct Entry: Sendable {
        public let pack: String
        public let version: String
        public let manifest: URL
        public let sha256: String
    }
    public let packs: [Entry]
    public static let url = URL(string: "https://media.flightday.app/packs/v1/index.json")!
    private struct Raw: Decodable {
        let schema: Int
        let packs: [Pack]
        struct Pack: Decodable { let pack: String, version: String, manifest: String, sha256: String }
    }
    public static func decode(_ data: Data, from url: URL) throws -> Self {
        guard data.count <= 1_000_000, url == Self.url else { throw WallpaperVideoError.origin }
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        guard raw.schema == 1, raw.packs.count <= 100,
              Set(raw.packs.map(\.pack)).count == raw.packs.count else { throw WallpaperVideoError.manifest }
        let entries = try raw.packs.map { ref -> Entry in
            guard WallpaperVideoPack.validHash(ref.sha256) else { throw WallpaperVideoError.integrity }
            let manifest = try WallpaperVideoPack.mediaURL(ref.manifest, relativeTo: url, pack: ref.pack, version: ref.version)
            guard manifest.lastPathComponent == "manifest.json" else { throw WallpaperVideoError.origin }
            return Entry(pack: ref.pack, version: ref.version, manifest: manifest, sha256: ref.sha256)
        }
        return Self(packs: entries)
    }
}
extension WallpaperVideoPack {
    public static func decode(_ data: Data, reference: WallpaperVideoIndex.Entry) throws -> Self {
        guard WallpaperVideoHash.digest(data) == reference.sha256 else { throw WallpaperVideoError.integrity }
        let result = try decode(data, from: reference.manifest)
        guard result.id == reference.pack, result.version == reference.version else { throw WallpaperVideoError.manifest }
        return result
    }
}
