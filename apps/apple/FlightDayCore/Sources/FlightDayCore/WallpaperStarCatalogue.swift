import Foundation
import CryptoKit

/// The separately licensed, canonical data bytes are never converted or resubsetted by Apple.
public struct WallpaperStarCatalogue: Sendable {
    public struct Star: Decodable, Sendable {
        public let id: Int
        public let ra: Double
        public let dec: Double
        public let mag: Double
        public let ci: Double?
    }
    private struct Document: Decodable {
        let version: String
        let licence: String
        let ra_unit: String
        let epoch: String
        let stars: [Star]
    }
    public enum Failure: Error { case missing, hashMismatch, invalidData }
    public static let expectedSHA256 = "7dc7c7985a91d01fb05df189174aef620f0c5f19a045655c6f314da2bfccfa8b"
    public let stars: [Star]
    public let verified: Bool
    public var credit: String { verified ? WallpaperAssets.starCredit : WallpaperAssets.fallbackStarCredit }
    public static let bundled: WallpaperStarCatalogue = {
        guard let url = WallpaperAssets.starDataURL(), let data = try? Data(contentsOf: url),
              let result = try? decode(data) else { return WallpaperStarCatalogue(stars: [], verified: false) }
        return result
    }()
    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    public static func decode(_ data: Data) throws -> WallpaperStarCatalogue {
        guard sha256(data) == expectedSHA256 else { throw Failure.hashMismatch }
        let document = try JSONDecoder().decode(Document.self, from: data)
        guard document.version.hasPrefix("4."), document.licence == "CC-BY-SA-4.0",
              document.ra_unit == "degrees", document.epoch == "J2000", !document.stars.isEmpty,
              document.stars.allSatisfy({ $0.id > 0 && $0.ra.isFinite && (0..<360).contains($0.ra)
                  && $0.dec.isFinite && (-90...90).contains($0.dec) && $0.mag.isFinite && $0.mag <= 5 }) else { throw Failure.invalidData }
        return WallpaperStarCatalogue(stars: document.stars, verified: true)
    }
}
