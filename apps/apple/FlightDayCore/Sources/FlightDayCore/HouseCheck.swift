import Foundation

/// House check: findings reported by Home Assistant (not the robot vacuum feature).
/// The final docs/house-check.md HA attribute adapter and all wire payloads live here. HA owns findings and validity.
public struct HouseCheck: Sendable {
    public static let sensorID = "sensor.house_check"
    public static let thresholdID = "input_number.house_check_battery_low"
    public static let ignoreID = "input_text.house_check_ignore"
    public static let dismissedID = "input_text.house_check_dismissed"
    public static let dismissScript = "script.house_check_dismiss"

    public enum State: String, Sendable { case ok, allClear = "all_clear", raw, stale, none, failed }
    public enum Link: String, Sendable, Hashable {
        case vacuum = "house.vacuum", climate = "house.climate", rooms = "house.climate.rooms"
        case roomSensors = "settings.room_sensors", settings = "settings.house_check"
        case automations = "status.automations", devices = "house.devices", none
    }
    public struct Item: Identifiable, Sendable, Equatable {
        public let findingIDs: [String]
        public let entityIDs: [String]
        public let category: String
        public let text: String
        public let link: Link
        public var id: String { findingIDs.joined(separator: "|") }
    }
    public struct Dismissal: Identifiable, Sendable, Equatable {
        public let id: String
        public let label: String
        public let until: Date?
    }
    public enum Edit: Sendable {
        case dismiss(String), undo(String), ignore(String, Bool), threshold(Double)
        public var helper: String {
            switch self {
            case .dismiss: HouseCheck.dismissScript
            case .undo: HouseCheck.dismissedID
            case .ignore: HouseCheck.ignoreID
            case .threshold: HouseCheck.thresholdID
            }
        }
    }

    public let available: Bool
    public let state: State
    public let items: [Item]
    public let summary: String?
    public let checkedAt: Date?
    public let reason: String?
    public let errorsChecked: Bool
    public let dismissed: [Dismissal]
    public let findingCount: Int

    public init(entities: [String: HAEntity], connected: Bool, now: Date = .now) {
        // Debug captures use an offline demo transport plus this explicit receiver fixture.
        // Never substitute a fixture for a live connection or in a release build.
        #if DEBUG
        let sensor = Self.captureSensor() ?? entities[Self.sensorID]
        #else
        let sensor = entities[Self.sensorID]
        #endif
        available = connected && sensor.flatMap { State(rawValue: $0.state) } != nil
        let data: JSONValue = available ? .object(sensor!.attributes) : .null
        let wireState = available ? State(rawValue: sensor!.state)! : .none
        summary = Self.text(data["summary"])
        checkedAt = data["checked_at"].date
        reason = Self.text(data["reason"])
        errorsChecked = data["errors_checked"] == .bool(true)

        // Receiver dismissed[] contains fid:until_epoch strings; the helper is authoritative for Undo.
        let stored = Self.dismissalPairs(entities[Self.dismissedID])
        func dismissalLabel(_ fid: String) -> String {
            guard let colon = fid.firstIndex(of: ":") else { return "Dismissed check" }
            return entities[String(fid[fid.index(after: colon)...])]?.name ?? "Dismissed check"
        }
        var dismissals = data["dismissed"].array.compactMap { value -> Dismissal? in
            guard let raw = value.string, let (fid, until) = Self.dismissalPair(raw), until > now else { return nil }
            return Dismissal(id: fid, label: dismissalLabel(fid), until: until)
        }
        for (fid, until) in stored where until > now && !dismissals.contains(where: { $0.id == fid }) {
            dismissals.append(Dismissal(id: fid, label: dismissalLabel(fid), until: until))
        }
        var seenDismissals = Set<String>()
        dismissed = dismissals.filter { seenDismissals.insert($0.id).inserted }.sorted { $0.id < $1.id }
        let hidden = Set(dismissed.map(\.id))
        let findings = data["findings"].array
        let resolved = Set(findings.filter { $0["still_true"] == .bool(false) }.compactMap { Self.text($0["fid"]) })
        func visible(_ value: JSONValue, _ item: Item) -> Bool {
            value["still_true"] != .bool(false) && Set(item.findingIDs).isDisjoint(with: hidden.union(resolved))
        }
        let raw = findings.compactMap { value -> Item? in
            guard let item = Self.finding(value), visible(value, item) else { return nil }; return item
        }
        let bullets = data["bullets"].array.compactMap { value -> Item? in
            guard value["still_true"] == .bool(true), let item = Self.bullet(value), visible(value, item) else { return nil }; return item
        }
        findingCount = Set(raw.flatMap(\.findingIDs)).union(bullets.flatMap(\.findingIDs)).count
        // HA alone establishes all_clear. Missing/malformed/hidden bullets do not invent it.
        if wireState == .ok && bullets.isEmpty { state = raw.isEmpty ? .failed : .raw }
        else { state = wireState }
        var seen = Set<String>()
        items = (state == .ok ? Array(bullets.prefix(3)) : state == .raw ? Array(raw.prefix(8)) : [])
            .filter { seen.insert($0.id).inserted }
    }

    #if DEBUG
    private static func captureSensor() -> HAEntity? {
        let env = ProcessInfo.processInfo.environment
        guard DemoHouse.enabled, env["OMARCHY_CAPTURE_READ_ONLY"] == "1",
              env["OW_HOUSE_CHECK_FIXTURE"] == "ok",
              let url = Bundle.module.url(forResource: "house-check-capture", withExtension: "json"),
              let data = try? Data(contentsOf: url), let json = try? JSONValue.parse(data) else { return nil }
        return HAEntity(json: json)
    }
    #endif

    public static func quiet(bedroom: Bool, sleeping: Bool) -> Bool { bedroom && sleeping }
    public static func summaryCredit(checks: Int) -> String { "AI summary of \(checks) \(checks == 1 ? "check" : "checks")" }
    public var summaryCredit: String { Self.summaryCredit(checks: findingCount) }
    public var countLine: String? {
        state == .ok && !items.isEmpty ? "\(items.count) \(items.count == 1 ? "thing needs" : "things need") you" : nil
    }
    public var statusLine: String {
        guard available else { return "House check · waiting for the house" }
        switch state {
        case .ok: return "\(items.count) \(items.count == 1 ? "thing needs" : "things need") you"
        case .allClear: return "House check · all clear"
        case .raw: return "House check · \(items.count) found (not summarised)"
        case .stale, .none: return "House check · not run yet today"
        case .failed: return "House check unavailable"
        }
    }
    public var briefingLine: String? {
        if state == .ok, let first = items.first {
            return "House: " + first.text + (items.count > 1 ? " +\(items.count - 1) more ›" : " ›")
        }
        return state == .raw && !items.isEmpty ? "House: \(items.count) things to check ›" : nil
    }

    private static let categories: Set<String> = ["offline", "battery", "maintenance", "problem", "stale", "automation_error", "backup", "backup_offsite_missed"]
    private static func text(_ value: JSONValue) -> String? {
        guard case .string(let s) = value, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }
    private static func strings(_ value: JSONValue) -> [String] { value.array.compactMap(text) }
    private static func bullet(_ value: JSONValue) -> Item? {
        let fids = strings(value["finding_ids"]), entities = strings(value["entity_ids"])
        guard let category = text(value["category"]), categories.contains(category),
              let text = text(value["text"]), !fids.isEmpty, !entities.isEmpty,
              fids.allSatisfy({ $0.hasPrefix(category + ":") }), Set(fids).count == fids.count else { return nil }
        return Item(findingIDs: fids, entityIDs: entities, category: category, text: text,
                    link: Link(rawValue: value["link"].string ?? "") ?? .none)
    }
    private static func finding(_ value: JSONValue) -> Item? {
        guard let fid = text(value["fid"]), let category = text(value["category"]), categories.contains(category),
              fid.hasPrefix(category + ":"), let label = text(value["label"]) else { return nil }
        let facts = value["facts"].isNull ? value : value["facts"]
        let line: String
        func number(_ key: String) -> String? { facts[key].double.flatMap { $0.isFinite ? String(format: "%g", $0) : nil } }
        if let supplied = text(value["text"]) { line = supplied }
        else {
            switch category {
            case "maintenance": line = label + " — " + (text(facts["part"]) ?? "maintenance") + (number("overdue_h").map { " overdue \($0) h" } ?? " overdue")
            case "battery": line = label + (number("value").map { " — battery \($0)%" } ?? " — low battery")
            case "offline": line = label + " — offline" + (number("since_min").map { " for \($0) min" } ?? "")
            case "stale": line = label + " — " + (text(facts["notice"]) ?? "not reporting")
            case "problem": line = label + " — " + (text(facts["state"]) ?? "problem reported")
            case "automation_error": line = label + " — automation errors reported"
            default: line = label + " — backup needs checking"
            }
        }
        let link = value["link"].isNull ? Link.devices : Link(rawValue: value["link"].string ?? "") ?? .none
        return Item(findingIDs: [fid], entityIDs: strings(value["entity_ids"]), category: category, text: line,
                    link: link)
    }
    public struct BatteryControl: Sendable {
        public let value: Double
        public let minimum: Double
        public let maximum: Double
        public let step: Double
    }
    public func batteryControl(entities: [String: HAEntity], connected: Bool) -> BatteryControl? {
        guard connected, let helper = entities[Self.thresholdID], !helper.isUnavailable,
              let value = Double(helper.state), value.isFinite,
              let low = helper["min"].double, let high = helper["max"].double,
              let step = helper["step"].double, low.isFinite, high.isFinite, step.isFinite,
              low <= high, step > 0, (low...high).contains(value) else { return nil }
        return BatteryControl(value: value, minimum: low, maximum: high, step: step)
    }
    public func canEditIgnore(entities: [String: HAEntity], connected: Bool) -> Bool {
        connected && entities[Self.ignoreID].map { !$0.isUnavailable } == true
    }
    public static func ignored(_ helper: HAEntity?) -> [String] {
        guard let helper, !helper.isUnavailable else { return [] }
        return helper.state.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    private static func dismissalPair(_ raw: String) -> (String, Date)? {
        guard let colon = raw.lastIndex(of: ":"), !raw[..<colon].isEmpty,
              let stamp = Double(raw[raw.index(after: colon)...]), stamp.isFinite else { return nil }
        return (String(raw[..<colon]), Date(timeIntervalSince1970: stamp))
    }
    private static func dismissalPairs(_ helper: HAEntity?) -> [String: Date] {
        guard let helper, !helper.isUnavailable else { return [:] }
        var result: [String: Date] = [:]
        for raw in helper.state.split(separator: ",") {
            if let (fid, until) = dismissalPair(String(raw)) { result[fid] = until }
        }
        return result
    }

    public func commands(_ edit: Edit, entities: [String: HAEntity], devices: [HADevice], connected: Bool, by: String) -> [HAServiceCall]? {
        guard connected, let helper = entities[edit.helper], !helper.isUnavailable else { return nil }
        switch edit {
        case .dismiss(let id):
            guard available, let item = items.first(where: { $0.id == id }), !by.isEmpty else { return nil }
            return item.findingIDs.map { fid in
                HAServiceCall(domain: "script", service: "turn_on", entity: Self.dismissScript,
                              data: ["variables": ["fid": .string(fid), "days": .number(item.category.hasPrefix("backup") ? 30 : 7), "by": .string(by)]])
            }
        case .undo(let fid):
            guard dismissed.contains(where: { $0.id == fid }), Self.dismissalPairs(helper)[fid] != nil else { return nil }
            let value = helper.state.split(separator: ",", omittingEmptySubsequences: false).filter { raw in
                guard let colon = raw.lastIndex(of: ":") else { return true }
                return String(raw[..<colon]) != fid
            }.joined(separator: ",")
            return [HAServiceCall(domain: "input_text", service: "set_value", entity: Self.dismissedID, data: ["value": .string(value)])]
        case .ignore(let id, let ignored):
            var values = Self.ignored(helper)
            guard values.contains(id) || entities[id] != nil || devices.contains(where: { $0.id == id }),
                  !id.contains(","), !id.contains(where: \.isWhitespace) else { return nil }
            values.removeAll { $0 == id }
            if ignored { values.append(id) }
            let value = values.joined(separator: ",")
            guard value.count <= (helper["max"].int ?? 255) else { return nil }
            return [HAServiceCall(domain: "input_text", service: "set_value", entity: Self.ignoreID, data: ["value": .string(value)])]
        case .threshold(let value):
            guard value.isFinite, let low = helper["min"].double, let high = helper["max"].double,
                  let step = helper["step"].double, low.isFinite, high.isFinite, step.isFinite, low <= high, step > 0,
                  (low...high).contains(value), abs((value - low) / step - ((value - low) / step).rounded()) < 0.00001 else { return nil }
            return [HAServiceCall(domain: "input_number", service: "set_value", entity: Self.thresholdID, data: ["value": .number(value)])]
        }
    }

    public enum RequestResult: Sendable, Equatable {
        case queued, pending, limited(Date?), unavailable, unauthorized, uncertain
        public var message: String {
            switch self {
            case .queued: "Check queued · results come from the house"
            case .pending: "A house check is already queued"
            case .limited(let next): next.map { "Next check available at \(ClockPreferences.time($0))" } ?? "House check daily limit reached"
            case .unavailable: "House check is not available yet"
            case .unauthorized: "House check needs the wallhub preferences token"
            case .uncertain: "Could not confirm the request · check the last run before trying again"
            }
        }
    }
    public static func checkRequest(base: URL, token: String) -> URLRequest? {
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              ["http", "https"].contains(base.scheme), base.host != nil, base.user == nil, base.password == nil,
              base.query == nil, base.fragment == nil else { return nil }
        var request = URLRequest(url: base.appendingPathComponent("v1/house/check"))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("Bearer " + token.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Authorization")
        return request
    }
    public static func requestResult(code: Int, body: JSONValue = .null) -> RequestResult {
        switch code {
        case 202: .queued
        case 409: .pending
        case 429: .limited(body["next_allowed"].date ?? body["next_allowed"].double.map(Date.init(timeIntervalSince1970:)))
        case 401, 403: .unauthorized
        case 404, 503: .unavailable
        default: .uncertain
        }
    }
}

/// Only the public device identity/label needed for the ignore picker; no config-entry titles or person data.
public struct HADevice: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
    public static func parse(_ value: JSONValue) -> HADevice? {
        guard let id = value["id"].string, !id.isEmpty, value["entry_type"].string != "service" else { return nil }
        return HADevice(id: id, name: value["name_by_user"].string ?? value["name"].string ?? "Device")
    }
}

extension WallhubClient {
    public func requestHouseCheck() async -> HouseCheck.RequestResult {
        guard !DemoHouse.enabled, base.host != "demo.invalid",
              ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1",
              let request = HouseCheck.checkRequest(base: base, token: token) else { return .unavailable }
        let configuration = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: configuration, delegate: HouseCheckNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (data, response) = try await session.data(for: request)
            return HouseCheck.requestResult(code: (response as? HTTPURLResponse)?.statusCode ?? 0, body: (try? JSONValue.parse(data)) ?? .null)
        } catch { return .uncertain } // Never automatically resend an ambiguous trigger request.
    }
}

private final class HouseCheckNoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
