import Foundation

public struct LaunchTrajectory: Sendable, Equatable {
    public struct Point: Sendable, Equatable {
        public let location: GeoPoint
        public let altitudeKm: Double
    }
    public let points: [Point]
    public let estimated: Bool
    public init?(_ json: JSONValue) {
        guard json["available"].bool != false else { return nil }
        let points = json["points"].array.compactMap { point -> Point? in
            guard let latitude = point["latitude"].double, let longitude = point["longitude"].double, let altitude = point["altitude_km"].double,
                  latitude.isFinite, longitude.isFinite, altitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude), (0...5000).contains(altitude) else { return nil }
            return Point(location: GeoPoint(latitude: latitude, longitude: longitude), altitudeKm: altitude)
        }
        guard points.count > 1 else { return nil }
        self.points = points
        estimated = json["estimated"].bool ?? true
    }
}

extension Hub {
    public static func trajectory(_ launchID: String) async throws -> LaunchTrajectory? {
        let document = try await json("launches/\(launchID)/trajectory")
        return LaunchTrajectory(document)
    }
}
