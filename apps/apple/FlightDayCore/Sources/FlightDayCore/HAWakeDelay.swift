import Foundation
import Observation

public enum WakeDelayTarget: Sendable, Equatable {
    case minutes(Int)
    case at(String)
    public static func at(_ date: Date) -> Self { .at(ISO8601DateFormatter().string(from: date)) }
}
public struct WakeDelayRequest: Sendable, Equatable {
    public let target: WakeDelayTarget
    public let by: String
    public let force: Bool
    public let dryRun: Bool
    public init(target: WakeDelayTarget, by: String, force: Bool = false, dryRun: Bool) throws {
        guard !by.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, by.count <= 40, by.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { throw HAError.protocolError("Invalid device label") }
        switch target {
        case .minutes(let n): guard (5...240).contains(n) else { throw HAError.protocolError("Choose a delay from 5 to 240 minutes") }
        case .at(let text):
            let clock = text.count == 5 && ScheduleTime(text) != nil
            let offset = text.hasSuffix("Z") || text.range(of: "[+-][0-9]{2}:[0-9]{2}$", options: .regularExpression) != nil
            guard clock || (text.contains("T") && offset && JSONValue.string(text).date != nil) else { throw HAError.protocolError("Choose a valid time") }
        }
        self.target = target; self.by = by; self.force = force; self.dryRun = dryRun
    }
    public var body: JSONValue {
        var data: [String: JSONValue] = ["by": .string(by), "force": .bool(force), "dry_run": .bool(dryRun)]
        switch target { case .minutes(let n): data["minutes"] = .number(Double(n)); case .at(let time): data["at"] = .string(time) }
        return .object(data)
    }
}
public struct WakeDelayReply: Sendable, Equatable, Codable {
    public let ok: Bool
    public let wakeAt: Date?
    public let previous: Date?
    public let stateBefore: String?
    public let ran: [String]
    public let warnings: [String]
    public let code: String?
    public let serverMessage: String?
    public init(json raw: JSONValue) throws {
        let json = raw["service_response"].isNull ? raw : raw["service_response"]
        guard case .bool(let success) = json["ok"] else { throw HAError.protocolError("The house returned an invalid wake response") }
        ok = success
        if success {
            let date = json["wake_at"].date
            guard date != nil, let state = json["state_before"].string,
                  case .array(let actions) = json["ran"], case .array(let notes) = json["warnings"],
                  actions.allSatisfy({ if case .string = $0 { return true }; return false }),
                  notes.allSatisfy({ if case .string = $0 { return true }; return false }) else { throw HAError.protocolError("The house returned an invalid wake response") }
            wakeAt = date; previous = json["previous"].date; stateBefore = state
            ran = actions.compactMap(\.string); warnings = notes.compactMap(\.string); code = nil; serverMessage = nil
        } else {
            guard let code = json["code"].string, !code.isEmpty, let message = json["message"].string else { throw HAError.protocolError("The house returned an invalid wake response") }
            self.code = code; serverMessage = message; wakeAt = nil; previous = nil; stateBefore = nil; ran = []; warnings = []
        }
    }
    public var backToSleep: Bool { ["started", "running", "ramping", "ramp", "countdown", "launching", "launch", "alarm", "ringing", "snoozed"].contains(stateBefore ?? "") }
    public var message: String { WakeControlCopy.error(code: code, serverMessage: serverMessage, fallback: "Could not move the wake") }
    public var warningText: [String] { WakeControlCopy.warnings(warnings) }
}
public protocol WakeControlService: Sendable {
    var cancelSupportsDryRun: Bool { get }
    func nextWake() async throws -> NextWakeStatus
    func delayBounds() async throws -> WakeDelayBounds?
    func cancel(_ request: WakeCancelRequest) async throws -> WakeCancelReply
    func delay(_ request: WakeDelayRequest) async throws -> WakeDelayReply
    func history(since: Date, until: Date) async throws -> [WakeRun]
}

/// V2 house adapter. V3 people and screens use V3WakeControlService instead.
public struct HAWakeControlService: WakeControlService {
    public static let nextWakePath = "states/sensor.flightday_next_wake"
    public static let nextWakeEntityID = String(nextWakePath.dropFirst("states/".count))
    static let servicePath = "services/script/flightday_wake_delay?return_response"
    let send: @Sendable (String, String, JSONValue?) async throws -> Data
    let gate: WakeCallGate
    public let cancelSupportsDryRun: Bool
    public init(client: HAClient, info: FlightDayInfo, cancelSupportsDryRun: Bool = true, gate: WakeCallGate? = nil) throws {
        try self.init(info: info, pairedScreen: client.connection.pairedScreen, cancelSupportsDryRun: cancelSupportsDryRun,
                      gate: gate ?? WakeCallGates.shared(client.connection), send: { try await client.legacySend($0, method: $1, body: $2) })
    }
    init(info: FlightDayInfo, pairedScreen: Bool = false, cancelSupportsDryRun: Bool = true, gate: WakeCallGate,
         send: @escaping @Sendable (String, String, JSONValue?) async throws -> Data) throws {
        guard info.contract == 2, info.principal != .screen, !info.readOnly, !pairedScreen, !DemoHouse.enabled else { throw HAError.protocolError("Wake control requires a v2 person connection") }
        self.send = send; self.gate = gate; self.cancelSupportsDryRun = cancelSupportsDryRun
    }
    public func delay(_ request: WakeDelayRequest) async throws -> WakeDelayReply {
        let data = try await gate.perform(consumesRateLimit: !request.dryRun) { try await send(Self.servicePath, "POST", request.body) }
        return try WakeDelayReply(json: JSONValue.parse(data))
    }
    public func history(since: Date, until: Date) async throws -> [WakeRun] {
        let data = try await send(WakeLogbook.path(since: since, until: until), "GET", nil)
        return try WakeLogbook.parse(JSONValue.parse(data), since: since, until: until)
    }
}
public enum WakeLogbook {
    public static func path(since: Date, until: Date) -> String {
        let start = ISO8601DateFormatter().string(from: since)
        var query = URLComponents(); query.queryItems = [URLQueryItem(name: "entity", value: "input_select.launch_state"), URLQueryItem(name: "end_time", value: ISO8601DateFormatter().string(from: until))]
        return "logbook/\(start)?" + (query.percentEncodedQuery ?? "")
    }
    public static func parse(_ json: JSONValue, since: Date, until: Date) throws -> [WakeRun] {
        guard since <= until, case .array(let rows) = json else { throw HAError.protocolError("Log unavailable") }
        let labels = ["started": "Wake started", "ringing": "Ringing", "snoozed": "Snoozed", "delayed": "Delayed", "scrubbed": "Cancelled", "up": "Up", "cancelled": "Cancelled", "final": "Final alarm"]
        var result: [WakeRun] = []
        for (index, row) in rows.enumerated() {
            guard case .object = row, let at = row["when"].date,
                  row["entity_id"].string == "input_select.launch_state" else { throw HAError.protocolError("Log unavailable") }
            guard at >= since, at <= until else { continue }
            if !row["state"].isNull { guard case .string = row["state"] else { throw HAError.protocolError("Log unavailable") } }
            if !row["message"].isNull { guard case .string = row["message"] else { throw HAError.protocolError("Log unavailable") } }
            guard row["state"].string != nil || row["message"].string != nil else { throw HAError.protocolError("Log unavailable") }
            let message = row["message"].string ?? ""
            var normalized = message.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if normalized.hasPrefix("flight day:") { normalized = String(normalized.dropFirst("flight day:".count)).trimmingCharacters(in: .whitespacesAndNewlines) }
            let humanState: String? = normalized.hasPrefix("today's wake cancelled") ? "cancelled" : normalized.hasPrefix("wake delayed to ") ? "delayed" : nil
            let state = row["state"].string?.lowercased() ?? humanState ?? labels.keys.sorted().first { normalized.hasPrefix($0 + " ") || normalized == $0 || normalized.hasPrefix("changed to " + $0 + " ") }
            guard let state, let action = labels[state] else { continue }
            var by = "Not recorded"
            if message.hasSuffix(")"), let open = message.lastIndex(of: "(") {
                let text = String(message[message.index(after: open)..<message.index(before: message.endIndex)]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { by = text }
            }
            result.append(WakeRun(id: "\(at.timeIntervalSince1970)-\(index)", at: at, action: action, by: by))
        }
        return result.sorted { $0.at > $1.at }
    }
}

public enum WakeDelayCalls {
    public static func perform(_ request: WakeDelayRequest, service: any WakeControlService,
        pause: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }) async throws -> WakeDelayReply {
        let first = try await service.delay(request)
        guard first.code == "busy" else { return first }
        try await pause(); try Task.checkCancellation()
        return try await service.delay(request)
    }
}

@Observable @MainActor public final class WakeDelayFlow {
    public private(set) var preview: WakeDelayReply?
    public private(set) var result: WakeDelayReply?
    public private(set) var message: String?
    public private(set) var needsForce = false
    public private(set) var working = false
    public private(set) var unauthorized = false
    public private(set) var lastFailureCode: String?
    private var selected: WakeDelayRequest?
    private let service: any WakeControlService
    private let by: String
    private let pause: @Sendable () async throws -> Void
    private let cooldown: @Sendable () async throws -> Void
    public init(service: any WakeControlService, by: String, pause: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }, cooldown: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(10)) }) {
        self.service = service; self.by = by; self.pause = pause; self.cooldown = cooldown
    }
    private func refused(_ code: String?, text: String) async {
        lastFailureCode = code
        if code == "unauthorized" { unauthorized = true; message = nil; selected = nil }
        else if code == "rate_limited" { message = nil; try? await cooldown(); message = nil }
        else { message = text }
    }
    public func clear() {
        guard !working else { return }
        selected = nil; preview = nil; result = nil; message = nil; needsForce = false; lastFailureCode = nil; unauthorized = false
    }
    public func select(_ target: WakeDelayTarget) async { await validate(target, force: false) }
    private func validate(_ target: WakeDelayTarget, force: Bool) async {
        guard !working else { return }; working = true; defer { working = false }
        preview = nil; result = nil; message = nil; needsForce = false; selected = nil; lastFailureCode = nil
        do {
            let request = try WakeDelayRequest(target: target, by: by, force: force, dryRun: true)
            selected = request
            let reply = try await WakeDelayCalls.perform(request, service: service, pause: pause)
            if reply.ok { preview = reply } else { needsForce = reply.code == "after_up_by"; await refused(reply.code, text: reply.message) }
        } catch { await refused((error as? FlightDayCommandError)?.code, text: WakeControlCopy.caught(error, fallback: "Could not validate the wake. Check the house before retrying.")) }
    }
    public func moveAnyway() async {
        guard needsForce, let selected else { return }
        await validate(selected.target, force: true)
    }
    public func confirm() async {
        guard !working, preview?.ok == true, let at = preview?.wakeAt, let selected else { return }
        working = true; defer { working = false }; preview = nil; message = nil
        do {
            let request = try WakeDelayRequest(target: .at(at), by: by, force: selected.force, dryRun: false)
            let reply = try await WakeDelayCalls.perform(request, service: service, pause: pause)
            if reply.ok { result = reply; self.selected = nil; needsForce = false }
            else { needsForce = reply.code == "after_up_by"; await refused(reply.code, text: reply.message) }
        } catch { self.selected = nil; await refused((error as? FlightDayCommandError)?.code, text: WakeControlCopy.caught(error, fallback: "Could not confirm the change. Check the house before retrying.")) }
    }
}

public actor FakeWakeControlService: WakeControlService {
    public nonisolated let cancelSupportsDryRun = true
    public private(set) var cancelRequests: [WakeCancelRequest] = []
    public private(set) var requests: [WakeDelayRequest] = []
    private var replies: [WakeDelayReply]
    private var rows: [WakeRun]
    private var wake: Date
    private var state: String
    private var armed = true
    private var overridden = false
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    public init(replies: [WakeDelayReply] = [], rows: [WakeRun] = [], wake: Date = .now.addingTimeInterval(3600), state: String = "armed",
                now: @escaping @Sendable () -> Date = { .now }, calendar: Calendar = ClockPreferences.shared.calendar) {
        self.replies = replies; self.rows = rows; self.wake = wake; self.state = state
        self.now = now; self.calendar = calendar
    }
    public func delay(_ request: WakeDelayRequest) async throws -> WakeDelayReply {
        requests.append(request)
        if !replies.isEmpty {
            let reply = replies.removeFirst()
            record(reply, request: request)
            return reply
        }
        guard armed else { return try WakeDelayReply(json: ["ok": false, "code": "no_wake", "message": "No wake set"]) }
        func refusal(_ code: String) throws -> WakeDelayReply {
            try WakeDelayReply(json: ["ok": false, "code": .string(code), "message": "Sample wake validation failed"])
        }
        let clock = now(), at: Date
        switch request.target {
        case .minutes(let n):
            // Final HA-W1 adds to effective launch_at even while a wake is running.
            at = wake.addingTimeInterval(Double(n) * 60)
        case .at(let text):
            if let date = JSONValue.string(text).date { at = date }
            else if let time = ScheduleTime(text),
                    let date = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: wake),
                    calendar.component(.hour, from: date) == time.hour, calendar.component(.minute, from: date) == time.minute { at = date }
            else { return try refusal("invalid_args") }
        }
        guard calendar.isDate(at, inSameDayAs: wake), at > wake else { return try refusal("invalid_args") }
        guard at >= clock.addingTimeInterval(660) else { return try refusal("too_soon") }
        guard at <= clock.addingTimeInterval(12 * 3600) else { return try refusal("too_far") }
        let running = ["countdown", "ringing", "snoozed"].contains(state)
        let ran: [JSONValue] = running && !request.dryRun ? ["scrub", "bedroom_sleep", "tv_off"] : []
        let reply = try WakeDelayReply(json: ["ok": true, "wake_at": .string(ISO8601DateFormatter().string(from: at)), "previous": .string(ISO8601DateFormatter().string(from: wake)), "state_before": .string(state), "ran": .array(ran), "warnings": []])
        record(reply, request: request)
        return reply
    }
    private func record(_ reply: WakeDelayReply, request: WakeDelayRequest) {
        guard !request.dryRun, reply.ok, let at = reply.wakeAt else { return }
        wake = at; if reply.backToSleep { state = "scrubbed" }; overridden = true
        rows.append(WakeRun(id: UUID().uuidString, at: now(), action: "Delayed", by: request.by))
    }
    public func nextWake() async throws -> NextWakeStatus {
        try NextWakeStatus(json: ["state": .string(armed ? ISO8601DateFormatter().string(from: wake) : "unknown"), "attributes": ["armed": .bool(armed), "source": .string(overridden ? "override" : "schedule"), "launch_state": .string(state), "up_by": .null, "label": .string(armed ? ClockPreferences.time(wake) : ""), "cancelled_today": .bool(!armed)]])
    }
    public func cancel(_ request: WakeCancelRequest) async throws -> WakeCancelReply {
        cancelRequests.append(request)
        guard armed, calendar.isDate(wake, inSameDayAs: now()) else { return try WakeCancelReply(json: ["ok": false, "code": "no_wake"]) }
        let running = ["started", "running", "ramping", "ramp", "countdown", "launching", "launch", "alarm", "ringing", "snoozed"].contains(state)
        let ran: [JSONValue] = running ? ["scrub", "bedroom_sleep", "tv_off"] : []
        let reply = try WakeCancelReply(json: ["ok": true, "cancelled_wake": .string(ISO8601DateFormatter().string(from: wake)), "ran": .array(request.dryRun == true ? [] : ran), "warnings": [], "comfort_hold_until": .null])
        if request.dryRun != true {
            armed = false; if running { state = "scrubbed" }
            rows.append(WakeRun(id: UUID().uuidString, at: now(), action: "Cancelled", by: request.by))
        }
        return reply
    }
    public func history(since: Date, until: Date) async throws -> [WakeRun] { rows.filter { $0.at >= since && $0.at <= until }.sorted { $0.at > $1.at } }
}
