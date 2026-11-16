import Foundation

/// Access tokens expire; refresh on each new socket handshake. Refresh credentials never enter logs.
public enum OnboardingOAuth {
    public static func accessToken(_ connection: HAConnection) async throws -> String {
        guard let refresh = connection.oauthRefreshToken else { return connection.token }
        guard !DemoHouse.enabled else { throw FlightDayCommandError("unauthorized") }
        var body = URLComponents()
        body.queryItems = [URLQueryItem(name: "grant_type", value: "refresh_token"), URLQueryItem(name: "refresh_token", value: refresh), URLQueryItem(name: "client_id", value: "https://flightday.app/")]
        var request = URLRequest(url: connection.baseURL.appendingPathComponent("auth/token"))
        request.httpMethod = "POST"; request.httpBody = body.percentEncodedQuery?.data(using: .utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let token = try JSONValue.parse(data)["access_token"].string else { throw HAError.unauthorized }
        return token
    }
}
