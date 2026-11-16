import Foundation
import CryptoKit

/// FIFO for all wake calls; only live actions consume the ten-second quota.
public actor WakeCallGate {
    private var held = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var nextStart = -Double.infinity
    private let spacing: Double
    private let now: @Sendable () -> Double
    private let pause: @Sendable (Double) async throws -> Void
    public init(spacing: Double = 10, now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
                pause: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.spacing = max(10, spacing); self.now = now; self.pause = pause
    }
    private func acquire() async {
        if !held { held = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    private func release() {
        if waiters.isEmpty { held = false } else { waiters.removeFirst().resume() }
    }
    public func perform<T: Sendable>(consumesRateLimit: Bool = true,
        isRateLimited: @Sendable (T) -> Bool = { _ in false },
        _ operation: @Sendable () async throws -> T) async throws -> T {
        await acquire(); defer { release() }
        try Task.checkCancellation()
        if consumesRateLimit {
            while now() < nextStart { try await pause(nextStart - now()); try Task.checkCancellation() }
            nextStart = now() + spacing
        }
        do {
            let result = try await operation()
            if isRateLimited(result) { nextStart = max(nextStart, now() + spacing) }
            return result
        } catch {
            if (error as? FlightDayCommandError)?.code == "rate_limited" { nextStart = max(nextStart, now() + spacing) }
            throw error
        }
    }
}
public enum WakeCallGates {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var values: [String: WakeCallGate] = [:]
    public static func shared(_ connection: HAConnection, screenID: String? = nil) -> WakeCallGate {
        let identity = connection.baseURL.absoluteString + "|" + (screenID ?? connection.token)
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        lock.lock(); defer { lock.unlock() }
        if let existing = values[key] { return existing }
        let value = WakeCallGate(); values[key] = value; return value
    }
}

public struct WakeDelayBounds: Codable, Sendable, Equatable {
    public let earliest: Date
    public let latest: Date
    public let upBy: Date?
    public let wake: Date
    public init(launch: JSONValue) throws {
        let next = launch["next_wake"], delay = next["delay"]
        guard let wake = next["at"].date, let earliest = delay["earliest"].date, let latest = delay["latest"].date,
              earliest <= latest, delay["up_by"].isNull || delay["up_by"].date != nil else { throw HAError.protocolError("Wake time limits are unavailable") }
        self.wake = wake; self.earliest = earliest; self.latest = latest; upBy = delay["up_by"].date
    }
    public func contains(_ at: Date, calendar: Calendar = ClockPreferences.shared.calendar) -> Bool {
        at >= earliest && at <= latest && at > wake && calendar.isDate(at, inSameDayAs: wake)
    }
    public func date(hour: Int, minute: Int, calendar: Calendar = ClockPreferences.shared.calendar) -> Date? {
        guard let value = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: wake),
              calendar.component(.hour, from: value) == hour, calendar.component(.minute, from: value) == minute,
              contains(value, calendar: calendar) else { return nil }
        return value
    }
    public func hours(calendar: Calendar = ClockPreferences.shared.calendar) -> [Int] {
        (0..<24).filter { hour in (0..<60).contains { date(hour: hour, minute: $0, calendar: calendar) != nil } }
    }
    public func minutes(hour: Int, calendar: Calendar = ClockPreferences.shared.calendar) -> [Int] {
        (0..<60).filter { date(hour: hour, minute: $0, calendar: calendar) != nil }
    }
    public var seed: Date { min(latest, max(earliest, wake.addingTimeInterval(60))) }
}
public extension NextWakeStatus {
    init(launch: JSONValue) throws {
        guard launch.object.keys.contains("next_wake") else { throw HAError.protocolError("Next wake is unavailable") }
        let next = launch["next_wake"]
        if next.isNull { self.init(at: nil, armed: false, source: "weekly", state: launch["state"].string ?? "idle", upBy: nil, label: nil); return }
        guard let source = next["source"].string, ["weekly", "override", "delayed"].contains(source),
              let armed = next["armed"].bool, !armed || next["at"].date != nil else { throw HAError.protocolError("Next wake is unavailable") }
        self.init(at: next["at"].date, armed: armed, source: source, state: launch["state"].string ?? "idle", upBy: next["delay"]["up_by"].string, label: nil)
    }
}
public extension WakeDelayRequest {
    var actionData: JSONValue { var value = body.object; value["by"] = nil; return .object(value) }
}
public extension WakeCancelRequest {
    var actionData: JSONValue { var value = body.object; value["by"] = nil; return .object(value) }
}
public enum WakeV3Request {
    public static func validate(_ action: String, data: JSONValue) throws {
        guard case .object = data else { throw FlightDayCommandError("invalid_args") }
        let fields = Set(data.object.keys)
        if action == "wake_cancel" {
            guard fields.isSubset(of: ["scope", "dry_run"]), data["scope"].string == "today" else { throw FlightDayCommandError("invalid_args") }
        } else {
            guard fields.isSubset(of: ["minutes", "at", "force", "dry_run"]), data["minutes"].isNull != data["at"].isNull else { throw FlightDayCommandError("invalid_args") }
            let target: WakeDelayTarget
            if let n = data["minutes"].double, n.isFinite, (5...240).contains(n), n.rounded() == n { target = .minutes(Int(n)) }
            else if let at = data["at"].string { target = .at(at) }
            else { throw FlightDayCommandError("invalid_args") }
            do { _ = try WakeDelayRequest(target: target, by: "Flight Day", force: data["force"].bool ?? false, dryRun: data["dry_run"].bool ?? false) }
            catch { throw FlightDayCommandError("invalid_args") }
        }
        for key in ["force", "dry_run"] where fields.contains(key) {
            guard data[key].bool != nil else { throw FlightDayCommandError("invalid_args") }
        }
    }
}

/// V3 people and alarm-enabled screens. Only Flight Day commands; never sensors, registries or native services.
public struct V3WakeControlService: WakeControlService {
    public let cancelSupportsDryRun = true
    private let command: @Sendable (JSONValue) async throws -> JSONValue
    public init(info: FlightDayInfo, command: @escaping @Sendable (JSONValue) async throws -> JSONValue) throws {
        guard info.contract == 3, !info.readOnly else { throw FlightDayCommandError("update_required") }
        self.command = command
    }
    public init(connection: HAConnection, info: FlightDayInfo) throws {
        try self.init(info: info, command: { try await haCommand(connection, $0.object) })
    }
    public func nextWake() async throws -> NextWakeStatus { try NextWakeStatus(launch: await command(["type": "flightday/model"])["launch"]) }
    public func delayBounds() async throws -> WakeDelayBounds? { try WakeDelayBounds(launch: await command(["type": "flightday/model"])["launch"]) }
    private func action(_ name: String, _ data: JSONValue) async throws -> JSONValue {
        do { return try await command(["type": "flightday/action", "action": .string(name), "data": data]) }
        catch let error as FlightDayCommandError {
            guard WakeControlCopy.errorCodes.contains(error.code) else { throw error }
            return ["ok": false, "code": .string(error.code), "message": ""]
        }
    }
    public func delay(_ request: WakeDelayRequest) async throws -> WakeDelayReply { try WakeDelayReply(json: await action("wake_delay", request.actionData)) }
    public func cancel(_ request: WakeCancelRequest) async throws -> WakeCancelReply { try WakeCancelReply(v3: await action("wake_cancel", request.actionData)) }
    public func history(since: Date, until: Date) async throws -> [WakeRun] { throw HAError.protocolError("Log unavailable") }
}

public enum WakeCopy {
    public static let values: [String: String] = {
        guard let url = Bundle.module.url(forResource: "wake-control-copy", withExtension: "json"),
              let data = try? Data(contentsOf: url), let values = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return values
    }()
    public static func nextLine(_ wake: EffectiveWake, calendar: Calendar = ClockPreferences.shared.calendar) -> String {
        if wake.state == .off { return text("wake.off") }
        guard let date = wake.date else { return text("wake.unavailable") }
        let day = DateFormatter(); day.calendar = calendar; day.timeZone = calendar.timeZone; day.dateFormat = "EEE"
        return text("wake.next", time: ClockPreferences.time(date)).replacingOccurrences(of: "{day}", with: day.string(from: date)) + (wake.overridden ? text("wake.changed") : "")
    }
    public static func text(_ key: String, time: String? = nil) -> String { (values[key] ?? key).replacingOccurrences(of: "{time}", with: time ?? "") }
}

public enum WakeModelUpdate {
    public static func applying(_ event: WallEvent, to value: JSONValue) -> JSONValue {
        var model = value.object, launch = value["launch"].object
        switch event.action {
        case .wakeDelayed(let at, _):
            // Full model refresh is authoritative. An event closes the latency gap, but never invents picker bounds.
            if launch["next_wake"]?["at"].date != at {
                var next = launch["next_wake"]?.object ?? [:]
                next["at"] = .string(ISO8601DateFormatter().string(from: at)); next["source"] = "delayed"; next["armed"] = true
                next["delay"] = nil; launch["next_wake"] = .object(next)
            }
        case .wakeCancelled:
            if event.hasNextWake || !event.nextWake.isNull { launch["next_wake"] = event.nextWake }
        default: return value
        }
        if event.returnsToNight {
            if case .wakeDelayed = event.action { launch["state"] = "idle" } else { launch["state"] = "scrubbed" }
        }
        model["launch"] = .object(launch); return .object(model)
    }
}

/// The Demo derives the new launch read model from its canonical schedule; no second fixture copy.
public enum WakeDemoProjection {
    public static func next(at: Date?, source: String, now: Date, calendar: Calendar, upBy: Date? = nil) -> JSONValue {
        guard let at else { return ["at": .null, "date": .null, "source": .string(source), "armed": false, "skipped_today": false, "delay": .null] }
        let end = (calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: at)) ?? at).addingTimeInterval(-1)
        let iso = ISO8601DateFormatter()
        let day = DateFormatter(); day.calendar = calendar; day.timeZone = calendar.timeZone; day.dateFormat = "yyyy-MM-dd"
        return ["at": .string(iso.string(from: at)), "date": .string(day.string(from: at)), "source": .string(source), "armed": true, "skipped_today": false,
                "delay": ["earliest": .string(iso.string(from: now.addingTimeInterval(660))), "latest": .string(iso.string(from: min(end, now.addingTimeInterval(43200)))), "up_by": upBy.map { .string(iso.string(from: $0)) } ?? .null]]
    }
}
