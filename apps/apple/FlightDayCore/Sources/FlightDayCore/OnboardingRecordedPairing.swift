#if DEBUG
import Foundation

/// Stateful, synthetic HTTP recordings. Limits belong to each code, never a screen's IP.
public actor OnboardingRecordedPairing {
    public private(set) var starts = 0
    private var pending: [String: (secret: String, lastPoll: Date?)] = [:]
    public private(set) var polls = 0
    public private(set) var delivered = 0
    private var decision = "pending"
    private var clock: Date?
    private let crowded: Bool
    private let screenCount: Int
    private let screenID: String
    public init(crowded: Bool = false, now: Date? = nil, screenCount: Int = 0, screenID: String = "scr_test01") {
        self.crowded = crowded; clock = now; self.screenCount = screenCount; self.screenID = screenID
    }
    public func advance(to date: Date) { clock = date }
    public func approve() { decision = "approved" }
    public func deny() { decision = "denied" }
    public func response(_ request: URLRequest, now supplied: Date? = nil) throws -> (Data, Int, [String: String]) {
        let now = supplied ?? clock ?? .now
        if request.url?.lastPathComponent == "start" {
            starts += 1
            if screenCount >= 32 { return (JSONValue.object(["code": "too_many_screens"]).data, 409, [:]) }
            if crowded && starts == 1 || pending.count >= 3 {
                let body: JSONValue = ["code": "too_many_pending"]
                return (body.data, 429, ["Retry-After": "17"])
            }
            let body = try JSONValue.parse(request.httpBody ?? Data())
            guard let secret = body["secret"].string else { throw FlightDayCommandError("invalid") }
            let codes = ["7K3Q-M2", "8K3Q-M2", "9K3Q-M2"]
            let code = codes[pending.count], normalized = code.replacingOccurrences(of: "-", with: "")
            pending[normalized] = (secret, nil)
            let value: JSONValue = ["code": .string(code), "expires_at": .string(ISO.string(now.addingTimeInterval(600))), "poll_interval_s": 3, "approve_path": .string("/flightday/pair?code=" + normalized)]
            return (value.data, 200, [:])
        }
        let code = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "code" }?.value ?? ""
        guard var session = pending[code], session.secret == request.value(forHTTPHeaderField: "X-Flightday-Pair-Secret") else { return (JSONValue.object(["code": "code_unknown"]).data, 404, [:]) }
        if let last = session.lastPoll, now.timeIntervalSince(last) < 1 { return (JSONValue.object(["code": "rate_limited"]).data, 429, ["Retry-After": "1"]) }
        session.lastPoll = now; pending[code] = session; polls += 1
        if decision == "approved" {
            pending.removeValue(forKey: code); delivered += 1
            let response: JSONValue = ["status": "approved", "access_token": .string("synthetic-token-" + screenID), "token_type": "long_lived", "screen": ["id": .string(screenID), "name": "Apple TV", "kind": "tv", "platform": "tvos", "area": "living_room", "night": "dim", "alarm": false, "control": "house", "tv": .null, "wakes_person": .null, "legacy_id": .null]]
            return (response.data, 200, [:])
        }
        return (JSONValue.object(["status": .string(decision)]).data, 200, [:])
    }
}
#endif
