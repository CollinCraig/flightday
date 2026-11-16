import Foundation
import Security

/// HTTP pairing only. OAuth/onboarding presentation belongs to FE-A5/A6; this never saves a token.
public actor FlightDayPairing {
    public struct Code: Sendable, Equatable {
        public let display: String
        public let expires: Date
        public let pollInterval: TimeInterval
        public let approvalURL: URL
    }
    public enum Poll: Sendable { case pending, denied, approved(connection: HAConnection, screen: JSONValue) }
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, Int)
    private let base: URL
    public struct Backoff: Error, Sendable, Equatable {
        public let code: String
        public let retryAfter: Int
        public var message: String { "Other screens are pairing · trying again in \(retryAfter) s" }
    }
    public typealias ResponseFetch = @Sendable (URLRequest) async throws -> (Data, Int, [String: String])
    private let fetch: ResponseFetch
    private var secret: String?
    private var code: Code?
    private var lastPoll: Date?
    private var generation = UUID()
    public init(base: URL, fetch: Fetch? = nil, responseFetch: ResponseFetch? = nil) {
        self.base = base
        if let responseFetch { self.fetch = responseFetch }
        else if let fetch { self.fetch = { request in let (data, status) = try await fetch(request); return (data, status, [:]) } }
        else { self.fetch = Self.download }
    }
    private static func download(_ request: URLRequest) async throws -> (Data, Int, [String: String]) {
        guard !DemoHouse.enabled else { throw HAError.protocolError("Demo pairing does not use the network") }
        let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: config, delegate: PairingNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        return (data, http?.statusCode ?? 0, ["Retry-After": http?.value(forHTTPHeaderField: "Retry-After") ?? ""])
    }
    private func request(_ path: String) -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent("api/flightday/pair/" + path))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }
    public func start(name: String, kind: String, platform: String, version: String, legacyID: String? = nil, adminToken: String? = nil, now: Date = .now) async throws -> Code {
        guard base.scheme == "http" || base.scheme == "https", base.host != nil, base.user == nil, base.password == nil else { throw FlightDayCommandError("invalid") }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw HAError.protocolError("Unable to prepare pairing") }
        let value = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        var request = request("start"); request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: JSONValue = ["secret": .string(value), "name_hint": .string(name), "kind": .string(kind), "platform": .string(platform), "app_version": .string(version)]
        if let legacyID {
            guard legacyID.range(of: "^[a-z0-9-]{1,40}$", options: .regularExpression) != nil else { throw FlightDayCommandError("invalid_legacy_id") }
            var value = payload.object; value["legacy_id"] = .string(legacyID); payload = .object(value)
        }
        if let adminToken { request.setValue("Bearer " + adminToken, forHTTPHeaderField: "Authorization") }
        request.httpBody = payload.data
        cancel(); let generation = self.generation
        let (data, status, headers) = try await fetch(request)
        guard generation == self.generation else { throw CancellationError() }
        let response = try JSONValue.parse(data)
        if status == 429, (response["error"].string ?? response["code"].string) == "too_many_pending" {
            let header = headers.first { $0.key.lowercased() == "retry-after" }?.value ?? ""
            throw Backoff(code: "too_many_pending", retryAfter: max(1, Int(header) ?? 3))
        }
        guard status == 200 else { throw FlightDayCommandError(response["error"].string ?? response["code"].string ?? (status == 403 ? "not_local" : status == 429 ? "rate_limited" : "pairing_disabled")) }
        guard let display = response["code"].string, let expires = response["expires_at"].date, expires > now,
              let path = response["approve_path"].string, path.hasPrefix("/flightday/pair?"),
              let url = URL(string: path, relativeTo: base)?.absoluteURL, url.host == base.host, url.scheme == base.scheme else { throw FlightDayCommandError("invalid") }
        let code = Code(display: display, expires: expires, pollInterval: max(1, response["poll_interval_s"].double ?? 3), approvalURL: url)
        self.secret = value; self.code = code
        return code
    }
    public struct Snapshot: Codable, Sendable {
        public let secret: String
        public let display: String
        public let expires: Date
        public let interval: TimeInterval
        public let approvalURL: URL
    }
    public func snapshot() -> Snapshot? {
        guard let secret, let code else { return nil }
        return Snapshot(secret: secret, display: code.display, expires: code.expires, interval: code.pollInterval, approvalURL: code.approvalURL)
    }
    public func restore(_ value: Snapshot) {
        secret = value.secret; code = Code(display: value.display, expires: value.expires, pollInterval: value.interval, approvalURL: value.approvalURL); lastPoll = nil
    }
    public func poll(now: Date = .now) async throws -> Poll {
        guard let secret, let code, code.expires > now else { cancel(); throw FlightDayCommandError("code_unknown") }
        if let lastPoll, now.timeIntervalSince(lastPoll) < code.pollInterval { throw FlightDayCommandError("rate_limited") }
        lastPoll = now
        let normalized = code.display.replacingOccurrences(of: "-", with: "")
        var request = request("poll")
        var components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "code", value: normalized)]; request.url = components.url
        request.setValue(secret, forHTTPHeaderField: "X-Flightday-Pair-Secret")
        let generation = self.generation
        let (data, status, _) = try await fetch(request)
        guard generation == self.generation else { throw CancellationError() }
        let response = try JSONValue.parse(data)
        guard status == 200 else {
            if status == 404 || status == 410 { cancel() }
            throw FlightDayCommandError(response["error"].string ?? response["code"].string ?? (status == 404 ? "code_unknown" : status == 410 ? "code_used" : "rate_limited"))
        }
        switch response["status"].string {
        case "pending": return .pending
        case "denied": cancel(); return .denied
        case "approved":
            guard let token = response["access_token"].string, !token.isEmpty, response["token_type"].string == "long_lived", response["screen"]["id"].string != nil else { cancel(); throw FlightDayCommandError("invalid") }
            cancel()
            return .approved(connection: HAConnection(baseURL: base, token: token, mode: .v3, pairedScreen: true), screen: response["screen"])
        default: throw FlightDayCommandError("invalid")
        }
    }
    public func cancel() { generation = UUID(); secret = nil; code = nil; lastPoll = nil }
}

private final class PairingNoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}
