import Foundation

#if DEBUG
/// Synthetic contract recordings, never connects to HA and never reads or writes a Keychain item.
public actor OnboardingRecordedClient: FlightDayClient {
    public nonisolated let contract = 3
    private let scenario: String
    private let screenID: String
    public nonisolated let userID: String
    private var recovery: ScreenRecovery?
    private var rotationFails: Bool
    public private(set) var rotationAttempts = 0
    public private(set) var rotationIDs: [UUID] = []
    public private(set) var rotationAuthentications: [String] = []
    private var rotationNow = Date.now
    private var rotationActiveToken = "sample-1"
    private var rotationPending: (token: String, at: Date)?
    private var loseRotationResponse = false
    public private(set) var requests: [JSONValue] = []
    private var revision: Int
    public private(set) var setupComplete: Bool
    public private(set) var provenance: [String: String] = [:]
    private var savedConfig: JSONValue?
    public init(scenario: String = "first", screenID: String = "scr_test01", rotationFails: Bool = false) {
        self.rotationFails = rotationFails
        self.scenario = scenario; self.screenID = screenID; userID = "synthetic_user_" + screenID
        revision = scenario == "second" ? 9 : 1
        setupComplete = ["second", "tv-second", "handoff"].contains(scenario)
        recovery = scenario == "removed" ? .removed : scenario == "repair" ? .repairNeeded : nil
    }
    public func setRotationFailure(_ fails: Bool) { rotationFails = fails }
    public func setRotationClock(_ now: Date) { rotationNow = now }
    public func loseNextRotationResponse() { loseRotationResponse = true }
    public func authenticateRotation(_ token: String) throws {
        try checkAccess()
        rotationAuthentications.append(token)
        if token == rotationActiveToken { return }
        guard let pending = rotationPending, pending.token == token,
              rotationNow.timeIntervalSince(pending.at) < 24 * 60 * 60 else { throw HAError.unauthorized }
        // There is no old-token retirement timer. Only authenticating the candidate retires the old token.
        rotationActiveToken = token; rotationPending = nil
    }
    public func removeScreen() { recovery = .removed }
    public func requireRepair() { recovery = .repairNeeded }
    public func completeRepair() { recovery = nil }
    private func checkAccess() throws {
        if let recovery { throw FlightDayCommandError(recovery == .removed ? "unauthorized" : "repair_needed") }
    }
    private var principal: FlightDayInfo.Principal { scenario == "non-admin" ? .user : ["screen", "tv-wait", "tv-second", "removed", "repair", "model-repair"].contains(scenario) ? .screen : .admin }
    public func finishHouseSetup() { setupComplete = true; revision += 1 }
    public func info() async throws -> FlightDayInfo { try checkAccess(); return FlightDayInfo(contract: scenario == "missing" ? 1 : 3, principal: principal, screenID: screenID, readOnly: false) }
    public func send(_ path: String, method: String, body: JSONValue?) async throws -> Data { throw FlightDayCommandError("offline_recording") }
    public func events() async throws -> AsyncThrowingStream<HAEvent, Error> { try checkAccess(); return AsyncThrowingStream { $0.finish() } }
    public func command(_ payload: JSONValue) async throws -> JSONValue {
        requests.append(payload)
        try checkAccess()
        switch payload["type"].string {
        case "auth/current_user": return ["id": .string(userID), "is_admin": .bool(principal == .admin), "local_only": .bool(principal == .screen)]
        case "get_states": return (try? bareMinimumSeed())?["ha"]["states"] ?? []
        case "config/entity_registry/list": return (try? bareMinimumSeed())?["ha"]["entities"] ?? []
        case "config/device_registry/list": return (try? bareMinimumSeed())?["ha"]["devices"] ?? []
        case "config/area_registry/list": return (try? bareMinimumSeed())?["ha"]["areas"] ?? []
        case "flightday/info":
            var record = try JSONValue.parse(Data(Self.infoRecord.utf8)).object
            record["principal"] = .string(principal.rawValue); record["screen_id"] = .string(screenID)
            return .object(record)
        case "flightday/model": return model
        case "flightday/screen/rotate":
            guard principal == .screen else { throw FlightDayCommandError("unauthorized") }
            guard let id = payload["rotate_id"].string.flatMap(UUID.init(uuidString:)) else { throw FlightDayCommandError("invalid") }
            rotationAttempts += 1; rotationIDs.append(id)
            if rotationFails { throw FlightDayCommandError("rotation_failed") }
            let token = "sample-2" + screenID + "-" + String(rotationAttempts)
            rotationPending = (token, rotationNow)
            if loseRotationResponse { loseRotationResponse = false; throw URLError(.networkConnectionLost) }
            return ["access_token": .string(token), "rotate_id": .string(id.uuidString.lowercased())]
        case "flightday/screen/register":
            guard principal != .screen else { throw FlightDayCommandError("unauthorized") }
            var config = model["config"].object
            var row = config["screens"]?[0].object ?? [:]
            row["name"] = payload["name"]; row["kind"] = payload["kind"]; row["platform"] = payload["platform"]
            config["screens"] = [.object(row)]; savedConfig = .object(config)
            return ["screen": .object(row)]
        case "flightday/roles/suggest":
            guard principal == .admin else { throw FlightDayCommandError("not_admin") }
            return try recording()
        case "flightday/config/update":
            guard principal == .admin else { throw FlightDayCommandError("not_admin") }
            guard payload["base_revision"].int == revision else { throw FlightDayCommandError("revision_conflict") }
            guard case .object = payload["patch"], payload["patch"]["wake_mon"].isNull else { throw FlightDayCommandError("invalid") }
            let suggestion = try recording()
            let accepted = Set(payload["accepted"].array.compactMap(\.string))
            guard accepted.isSubset(of: Set(suggestion["roles"].object.keys)) else { throw FlightDayCommandError("unknown_role") }
            for (role, value) in payload["patch"]["roles"].object {
                guard suggestion["roles"].object[role] != nil else { throw FlightDayCommandError("unknown_role") }
                provenance[role] = accepted.contains(role) && value == suggestion["roles"][role]["pick"] ? "auto" : "user"
            }
            let forbidden = payload["patch"].object.keys.contains { $0.hasPrefix("wake_") || $0.hasPrefix("alarm_") || $0.hasPrefix("crew_") }
            guard !forbidden else { throw FlightDayCommandError("invalid") }
            savedConfig = merge(model["config"], payload["patch"])
            if payload["mark_setup_complete"].bool == true { setupComplete = true }
            revision += 1; return ["revision": .number(Double(revision)), "model": model]
        case "flightday/action":
            let ownSetting = payload["action"] == "set" && ["screen_" + screenID + "_night", "screen_" + screenID + "_alarm"].contains(payload["data"]["key"].string ?? "")
            let ownPreview = payload["action"] == "test_alarm" && payload["data"]["screens"] == .array([.string(screenID)]) && payload["data"]["seconds"].int == 60
            guard principal == .admin || ownSetting || ownPreview else { throw FlightDayCommandError("not_admin") }
            return [:]
        default: throw FlightDayCommandError("unknown_command")
        }
    }
    private func bareMinimumSeed() throws -> JSONValue {
        guard scenario == "bare-minimum", let url = Bundle.module.url(forResource: "onboarding-bare-minimum", withExtension: "json") else { throw FlightDayCommandError("recording_missing") }
        return try JSONValue.parse(Data(contentsOf: url))
    }
    private func recording() throws -> JSONValue {
        if scenario == "bare-minimum" {
            let seed = try bareMinimumSeed()
            return ["home": seed["accepted_config"]["home"], "rooms": seed["accepted_config"]["rooms"], "people": seed["accepted_config"]["people"], "modules": seed["expected"]["modules"], "roles": seed["expected"]["roles"]]
        }
        guard let url = Bundle.module.url(forResource: "onboarding-suggest", withExtension: "json") else { throw FlightDayCommandError("recording_missing") }
        return try JSONValue.parse(Data(contentsOf: url))
    }
    private func merge(_ original: JSONValue, _ patch: JSONValue) -> JSONValue {
        guard case .object(let changes) = patch else { return patch }
        var result = original.object
        for (key, value) in changes { result[key] = value.isNull ? .null : merge(result[key] ?? .null, value) }
        return .object(result)
    }
    private var model: JSONValue {
        var config = ((try? bareMinimumSeed())?["accepted_config"] ?? (try? JSONValue.parse(JSONEncoder().encode(Roles.empty))) ?? .null).object
        if scenario != "bare-minimum" { config["rooms"] = [["area": "living_room", "kind": "living"], ["area": "bedroom", "kind": "bedroom"]] }
        config["screens"] = [["id": .string(screenID), "name": "Test iPad", "area": "living_room", "night": "dim", "alarm": false, "kind": .string(scenario.hasPrefix("tv-") || scenario == "handoff" ? "tv" : "tablet"), "platform": .string(scenario.hasPrefix("tv-") || scenario == "handoff" ? "tvos" : "ios"), "control": "house", "wakes_person": .null, "legacy_id": .null, "tv": .null]]
        return ["contract": 3, "revision": .number(Double(revision)), "setup_complete": .bool(setupComplete), "config": savedConfig ?? .object(config), "screens": .object([screenID: ["state": .string(scenario == "model-repair" ? "repair_needed" : "day")]]), "entities": [:], "lists": ["lights": [], "scenes": [], "speakers": [], "tvs": []], "integrations": []]
    }
    static let infoRecord = #"{"contract":3,"contract_minor":0,"version":"1.0.0","min_client":{"apple":"2.0"},"principal":"admin","screen_id":"scr_test01","legacy_v2":false,"pairing":true}"#
}
#endif
