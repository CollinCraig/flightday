import Foundation
import Observation

public struct NextWakeStatus: Codable, Sendable, Equatable {
    public let at: Date?
    public let armed: Bool
    public let source: String
    public let state: String
    public let upBy: String?
    public let label: String?
    public init(at: Date?, armed: Bool, source: String, state: String, upBy: String?, label: String?) {
        self.at = at; self.armed = armed; self.source = source; self.state = state; self.upBy = upBy; self.label = label
    }
    public init(json: JSONValue) throws {
        let attrs = json["attributes"]
        guard case .bool(let armed) = attrs["armed"], let source = attrs["source"].string,
              ["schedule", "override"].contains(source), let state = attrs["launch_state"].string ?? attrs["state"].string else { throw HAError.protocolError("Next wake is unavailable") }
        let at = json["state"].date
        guard !armed || at != nil else { throw HAError.protocolError("Next wake is unavailable") }
        self.at = at; self.armed = armed; self.source = source; self.state = state
        upBy = attrs["up_by"].string; label = attrs["label"].string
    }
    public var spoken: String {
        guard armed, let at else { return "Your wake is off." }
        return "Your next wake is \(ClockPreferences.time(at))" + (["override", "delayed"].contains(source) ? ", changed for this day only." : ".")
    }
    public func cancellationPrompt(now: Date = .now, calendar: Calendar = ClockPreferences.shared.calendar) throws -> String {
        guard armed, let at, calendar.isDate(at, inSameDayAs: now) else { throw HAError.protocolError("No wake set for today") }
        return WakeCopy.text("wake.cancel_preview", time: ClockPreferences.time(at))
    }
}

public struct WakeCancelRequest: Sendable, Equatable {
    public let by: String
    public let dryRun: Bool?
    public init(by: String, dryRun: Bool? = nil) throws {
        guard !by.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, by.count <= 40, by.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { throw HAError.protocolError("Invalid device label") }
        self.by = by; self.dryRun = dryRun
    }
    public var body: JSONValue {
        var data: [String: JSONValue] = ["by": .string(by), "scope": "today"]
        if let dryRun { data["dry_run"] = .bool(dryRun) }
        return .object(data)
    }
}
/// Cancellation has its own wire shape; it never borrows wake_at/state_before from a delay response.
public struct WakeCancelReply: Codable, Sendable, Equatable {
    public let ok: Bool
    // Preserve the server value without guessing a shape beyond the published field name.
    public let cancelledWake: JSONValue
    public let ran: [String]
    public let warnings: [String]
    public let code: String?
    public let serverMessage: String?
    public private(set) var stateBefore: String? = nil
    public private(set) var nextWake: JSONValue = .null
    public private(set) var hasNextWake = false
    public init(json raw: JSONValue) throws {
        let value = raw["service_response"].isNull ? raw : raw["service_response"]
        guard case .bool(let ok) = value["ok"] else { throw HAError.protocolError("The house returned an invalid cancel response") }
        self.ok = ok
        if ok {
            guard value.object.keys.contains("cancelled_wake"),
                  case .array(let ran) = value["ran"], case .array(let warnings) = value["warnings"],
                  ran.allSatisfy({ if case .string = $0 { return true }; return false }), warnings.allSatisfy({ if case .string = $0 { return true }; return false }) else { throw HAError.protocolError("The house returned an invalid cancel response") }
            cancelledWake = value["cancelled_wake"]; self.ran = ran.compactMap(\.string); self.warnings = warnings.compactMap(\.string)
            code = nil; serverMessage = nil
        } else {
            guard let code = value["code"].string, !code.isEmpty else { throw HAError.protocolError("The house returned an invalid cancel response") }
            self.code = code; serverMessage = value["message"].string
            cancelledWake = .null; ran = []; warnings = []
        }
    }
    public init(v3 raw: JSONValue) throws {
        let value = raw["service_response"].isNull ? raw : raw["service_response"]
        if value["ok"].bool == false || value.object.keys.contains("cancelled_wake") { try self.init(json: value); return }
        guard value.object.keys.contains("cancelled"), value.object.keys.contains("next_wake"),
              let state = value["state_before"].string else { throw HAError.protocolError("The house returned an invalid cancel response") }
        var normalized = value.object; normalized["cancelled_wake"] = value["cancelled"]
        try self.init(json: .object(normalized)); stateBefore = state; nextWake = value["next_wake"]; hasNextWake = true
    }
    public var cancelledAt: Date? { cancelledWake.date }
    public var backToSleep: Bool { ["countdown", "ringing", "snoozed"].contains(stateBefore ?? "") || !Set(ran).isDisjoint(with: ["scrub", "bedroom_sleep", "back_to_bed"]) }
    public var message: String { WakeControlCopy.error(code: code, serverMessage: serverMessage, fallback: "Could not cancel the wake") }
    public var warningText: [String] { WakeControlCopy.warnings(warnings) }
}
public enum WakeControlCopy {
    public static let errorCodes: Set<String> = ["invalid_args", "no_wake", "too_soon", "too_far", "after_up_by", "busy", "rate_limited", "unauthorized", "update_required"]
    public static func error(code: String?, serverMessage: String?, fallback: String) -> String {
        guard let code, errorCodes.contains(code) else { return fallback }
        return WakeCopy.text("wake.error." + code)
    }
    public static func caught(_ error: Error, fallback: String) -> String {
        guard let error = error as? FlightDayCommandError else { return fallback }
        return self.error(code: error.code, serverMessage: nil, fallback: fallback)
    }
    public static func warnings(_ values: [String]) -> [String] {
        values.map {
            switch $0 {
            case "comfort_not_restored": "Heating hold couldn't be restored; left as is"
            case "comfort_not_applied": "Heating was left as is."
            case "tv_off_failed", "tv_picture_off_failed": "The TV couldn't be turned off."
            default: "The house reported a warning."
            }
        }
    }
}
public enum WakeCancelCalls {
    public static func perform(_ request: WakeCancelRequest, service: any WakeControlService,
        pause: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }) async throws -> WakeCancelReply {
        let first = try await service.cancel(request)
        guard first.code == "busy" else { return first }
        try await pause(); try Task.checkCancellation()
        return try await service.cancel(request)
    }
}
public extension WakeControlService {
    var cancelSupportsDryRun: Bool { false }
    func delayBounds() async throws -> WakeDelayBounds? { nil }
    func nextWake() async throws -> NextWakeStatus { throw HAError.protocolError("Next wake is unavailable") }
    func cancel(_ request: WakeCancelRequest) async throws -> WakeCancelReply { throw HAError.protocolError("Wake cancellation is unavailable") }
}
public extension HAWakeControlService {
    func nextWake() async throws -> NextWakeStatus {
        let data = try await send(Self.nextWakePath, "GET", nil)
        return try NextWakeStatus(json: JSONValue.parse(data))
    }
    func cancel(_ request: WakeCancelRequest) async throws -> WakeCancelReply {
        guard request.dryRun == nil || cancelSupportsDryRun else { throw HAError.protocolError("Cancel preview is not supported") }
        let data = try await gate.perform(consumesRateLimit: request.dryRun != true) { try await send("services/script/flightday_wake_cancel?return_response", "POST", request.body) }
        return try WakeCancelReply(json: JSONValue.parse(data))
    }
}

public enum WakeControlAccess {
    public static func screenAlarm(info: FlightDayInfo?, model: JSONValue) -> Bool? {
        guard let id = info?.screenID else { return nil }
        return model["config"]["screens"].array.first { $0["id"].string == id }?["alarm"].bool
    }
    public static func controlsVisible(info: FlightDayInfo?, model: JSONValue = .null, refused: Bool = false) -> Bool {
        guard !refused, let info, !info.readOnly else { return false }
        if info.contract == 2 { return info.principal != .screen }
        guard info.contract == 3 else { return false }
        guard info.principal == .screen else { return true }
        guard let id = info.screenID else { return false }
        return model["config"]["screens"].array.first { $0["id"].string == id }?["alarm"].bool == true
    }
}
@MainActor public extension HomeStore {
    var wakeControlsAvailable: Bool { !wakeControlsRefused && (wakeControlCapture || WakeControlAccess.controlsVisible(info: clientInfo, model: flightDayModel)) }
}

public enum WakeIntentParsing {
    public static func target(_ raw: String) throws -> WakeDelayTarget {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["half an hour", "half hour", "half-hour"].contains(text) { return .minutes(30) }
        let words = text.split(separator: " ")
        if let first = words.first, let value = Int(first), words.count == 1 || (words.count == 2 && ["minute", "minutes", "min"].contains(String(words[1]))) {
            guard (5...240).contains(value) else { throw HAError.protocolError("Choose a delay from 5 to 240 minutes") }
            return .minutes(value)
        }
        let parts = text.split(separator: ":")
        if parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]), let clock = ScheduleTime(hour: hour, minute: minute) { return .at(String(clock.wire.prefix(5))) }
        for format in ["h:mm a", "h a"] {
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = format; formatter.isLenient = false
            if let date = formatter.date(from: text.uppercased()), let clock = ScheduleTime(clock: date, calendar: .current) { return .at(String(clock.wire.prefix(5))) }
        }
        throw HAError.protocolError("Say a delay such as 30 minutes, or a time such as 11:30")
    }
}
public enum WakeSpeech {
    public static func failure(code: String?, message: String?, fallback: String) -> String {
        if code == "unauthorized" { return "" }
        if code == "rate_limited" { return WakeCopy.text("wake.error.rate_limited") }
        return message ?? fallback
    }
    public static func preview(_ reply: WakeDelayReply) -> String {
        guard reply.ok, let at = reply.wakeAt else { return reply.message }
        return WakeCopy.text("wake.delay_preview", time: ClockPreferences.time(at))
    }
    public static func result(_ reply: WakeDelayReply) -> String {
        guard reply.ok else { return reply.message }
        let text = reply.wakeAt.map { WakeCopy.text("wake.delayed", time: ClockPreferences.time($0)) + "." } ?? "Wake updated."
        return text + (reply.backToSleep ? " Back to sleep." : "") + (reply.warningText.isEmpty ? "" : " " + reply.warningText.joined(separator: ". "))
    }
    public static func cancelResult(_ reply: WakeCancelReply) -> String {
        guard reply.ok else { return reply.message }
        return WakeCopy.text("wake.cancelled") + "." + (reply.backToSleep ? " Back to sleep." : "") + (reply.warningText.isEmpty ? "" : " " + reply.warningText.joined(separator: ". "))
    }

}
@Observable @MainActor public final class WakeCancelFlow {
    public private(set) var prompt: String?
    public private(set) var result: WakeCancelReply?
    public private(set) var message: String?
    public private(set) var working = false
    public private(set) var unauthorized = false
    public private(set) var lastFailureCode: String?
    private let service: any WakeControlService
    private let by: String
    private var ready = false
    private let pause: @Sendable () async throws -> Void
    private let cooldown: @Sendable () async throws -> Void
    public init(service: any WakeControlService, by: String, pause: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }, cooldown: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(10)) }) { self.service = service; self.by = by; self.pause = pause; self.cooldown = cooldown }
    private func refused(_ code: String?, text: String) async {
        lastFailureCode = code
        if code == "unauthorized" { unauthorized = true; message = nil; ready = false; prompt = nil }
        else if code == "rate_limited" { message = nil; try? await cooldown(); message = nil }
        else { message = text }
    }
    public func preview(now: Date = .now) async {
        guard !working else { return }; working = true; defer { working = false }
        ready = false; result = nil; prompt = nil; message = nil; lastFailureCode = nil
        do {
            var at: Date?
            if service.cancelSupportsDryRun {
                let validation = try await WakeCancelCalls.perform(WakeCancelRequest(by: by, dryRun: true), service: service, pause: pause)
                guard validation.ok else { await refused(validation.code, text: validation.message); return }
                at = validation.cancelledAt
            }
            let text: String
            if let at {
                guard ClockPreferences.shared.calendar.isDate(at, inSameDayAs: now) else { message = "No wake set for today"; return }
                text = WakeCopy.text("wake.cancel_preview", time: ClockPreferences.time(at))
            } else {
                // Older adapters and an opaque cancelled_wake value can still supply the read-only sensor preview.
                let wake = try await service.nextWake()
                text = try wake.cancellationPrompt(now: now)
            }
            prompt = text; ready = true
        } catch { await refused((error as? FlightDayCommandError)?.code, text: "No wake set for today, or next wake is unavailable.") }
    }
    public func confirm() async {
        guard ready, !working else { return }; ready = false; prompt = nil; working = true; defer { working = false }
        do {
            let request = try WakeCancelRequest(by: by, dryRun: service.cancelSupportsDryRun ? false : nil)
            let reply = try await WakeCancelCalls.perform(request, service: service, pause: pause)
            if reply.ok { result = reply } else { await refused(reply.code, text: reply.message) }
        } catch { await refused((error as? FlightDayCommandError)?.code, text: WakeControlCopy.caught(error, fallback: "Could not cancel the wake. Check the house before retrying.")) }
    }
}

@MainActor public enum WakeVoiceFlow {
    public static func delay(target: WakeDelayTarget, service: any WakeControlService, by: String,
        confirm: @MainActor (String) async throws -> Void) async throws -> String {
        let flow = WakeDelayFlow(service: service, by: by)
        await flow.select(target)
        if flow.needsForce {
            try await confirm(WakeCopy.text("wake.error.after_up_by") + " Move anyway?")
            await flow.moveAnyway()
        }
        guard let preview = flow.preview else { return WakeSpeech.failure(code: flow.lastFailureCode, message: flow.message, fallback: "Could not validate the wake") }
        try await confirm(WakeSpeech.preview(preview))
        await flow.confirm()
        return flow.result.map { WakeSpeech.result($0) } ?? WakeSpeech.failure(code: flow.lastFailureCode, message: flow.message, fallback: "Could not move the wake")
    }
    public static func cancel(service: any WakeControlService, by: String,
        confirm: @MainActor (String) async throws -> Void) async throws -> String {
        let flow = WakeCancelFlow(service: service, by: by)
        await flow.preview()
        guard let prompt = flow.prompt else { return WakeSpeech.failure(code: flow.lastFailureCode, message: flow.message, fallback: "No wake set") }
        try await confirm(prompt)
        await flow.confirm()
        return flow.result.map { WakeSpeech.cancelResult($0) } ?? WakeSpeech.failure(code: flow.lastFailureCode, message: flow.message, fallback: "Could not cancel the wake")
    }
}
public enum WakeTVFocus: String, CaseIterable, Sendable {
    case delay15, delay30, delay60, pick, hour, minute, preview, cancel, force, confirm, done
    public static func order(picking: Bool, forcing: Bool, confirming: Bool) -> [Self] {
        [.delay15, .delay30, .delay60, .pick] + (picking ? [.hour, .minute, .preview] : []) + [.cancel] + (forcing ? [.force] : []) + (confirming ? [.confirm] : []) + [.done]
    }
}
