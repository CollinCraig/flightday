import Foundation

/// A receipt belongs to one authenticated client/screen and one player. It never grants HA permissions.
struct FlightDayPlayCache: Sendable {
    private var receipts: [String: [String: Date]] = [:]
    mutating func record(_ result: JSONValue, player: String, favorites: Bool, now: Date) {
        let items = favorites ? result["items"].array : [result] + result["children"].array
        for item in items where favorites || item["can_play"].bool == true {
            guard let id = item["media_content_id"].string, !id.isEmpty else { continue }
            receipts[player, default: [:]][id] = now.addingTimeInterval(600)
        }
        receipts = receipts.mapValues { $0.filter { $0.value > now } }.filter { !$0.value.isEmpty }
    }
    func permits(player: String, content: String, now: Date) -> Bool {
        (receipts[player]?[content] ?? .distantPast) > now
    }
}

public extension HAClient {
    func mediaBrowse(_ entityID: String, contentType: String? = nil, contentID: String? = nil) async throws -> JSONValue {
        var request: [String: JSONValue] = ["type": "flightday/media/browse", "entity_id": .string(entityID)]
        if let contentType { request["media_content_type"] = .string(contentType) }
        if let contentID { request["media_content_id"] = .string(contentID) }
        return try await haCommand(connection, request)
    }
    func mediaFavorites(_ entityID: String) async throws -> JSONValue {
        try await haCommand(connection, ["type": "flightday/media/favorites", "entity_id": .string(entityID)])
    }
    func vacuumRooms(_ entityID: String) async throws -> JSONValue {
        try await haCommand(connection, ["type": "flightday/vacuum/rooms", "entity_id": .string(entityID)])
    }
    /// Thumbnails are authenticated HA proxy paths, never arbitrary external URLs or bearer-token redirects.
    func mediaThumbnail(_ path: String) async throws -> Data {
        guard path.hasPrefix("/api/"), !path.contains(".."), !path.contains("\\"),
              let url = URL(string: path), url.scheme == nil, url.host == nil else { throw FlightDayCommandError("invalid") }
        guard !DemoHouse.enabled, connection.baseURL.host != "demo.invalid" else { throw HAError.http(404) }
        var request = self.request(String(path.dropFirst(5)))
        let token = try await OnboardingOAuth.accessToken(connection)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral, delegate: MediaNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw HAError.http(status) }
        return data
    }
}

private final class MediaNoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
