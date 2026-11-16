import Foundation
import Observation

/// Launch routing is separate from UI and never changes a configured installation.
public enum PlatformSetupPolicy {
    public static var recorded: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-FDOnboardingFake") || ProcessInfo.processInfo.environment["FD_ONBOARDING_FAKE"] == "1"
        #else
        false
        #endif
    }
    public static let tvStartedKey = "flightday.tv.setup.started"
    public static let tvCompletedKey = "flightday.tv.setup.completed"
    public enum TVRoute: Sendable, Equatable { case dashboard, welcome, handoff }
    public static func television(localConnection: Bool, syncedConnection: Bool, readableSyncedConnection: Bool,
                                  localIdentity: Bool, started: Bool, completed: Bool, standalone: Bool, recovery: ScreenRecovery? = nil) -> TVRoute {
        if recovery != nil { return .welcome }
        if localConnection || completed || standalone { return .dashboard }
        // Older configured TVs already have a device-only identity. A locked/corrupt item is recovery, not first run.
        if syncedConnection && (!readableSyncedConnection || localIdentity && !started) { return .dashboard }
        return readableSyncedConnection ? .handoff : .welcome
    }
    public static func needsSetup(hasConnection: Bool, keychainAllowsFirstRun: Bool, standalone: Bool, demo: Bool) -> Bool {
        !hasConnection && keychainAllowsFirstRun && !standalone && !demo
    }
    public static func watchNeedsPhone(hasConnection: Bool, demo: Bool) -> Bool { !hasConnection && !demo }
}

/// Paired credentials belong to this TV, never to the iPhone's synchronizable connection.v1 item.
public enum TelevisionConnectionStore {
    static let key = "flightday.tv.connection.v1"
    private static let pendingKey = "flightday.tv.pending.v1"
    private static let recoveryKey = "flightday.tv.recovery.v1"
    private static let recoveryURLKey = "flightday.tv.recovery.url"
    public static var recovery: ScreenRecovery? { UserDefaults.standard.string(forKey: recoveryKey).flatMap(ScreenRecovery.init(rawValue:)) }
    public static var recoveryURL: String? { UserDefaults.standard.string(forKey: recoveryURLKey) }
    /// Retires this device's old credential without deleting screen preferences or the phone's connection.v1.
    public static func beginRecovery(_ reason: ScreenRecovery, baseURL: String) {
        guard !DemoHouse.enabled, !PlatformSetupPolicy.recorded, ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1" else { return }
        UserDefaults.standard.set(reason.rawValue, forKey: recoveryKey)
        UserDefaults.standard.set(baseURL, forKey: recoveryURLKey)
        clearPending()
    }
    public static func finishRecovery() {
        KeychainTelevisionRotationVault.clearAfterPairedSetup()
        UserDefaults.standard.removeObject(forKey: recoveryKey)
        UserDefaults.standard.removeObject(forKey: recoveryURLKey)
    }
    public static func pending() -> ConnectionConfig? {
        Keychain.deviceString(pendingKey).flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(ConnectionConfig.self, from: $0) }
    }
    public static func stage(_ config: ConnectionConfig) -> Bool {
        guard (!hasConnection || recovery != nil && config.pairedScreen), config.ha != nil, !DemoHouse.enabled,
              ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1",
              let data = try? JSONEncoder().encode(config), let value = String(data: data, encoding: .utf8) else { return false }
        if let existing = pending() { return existing == config }
        return Keychain.createDeviceString(value, for: pendingKey)
    }
    public static func clearPending() { Keychain.removeDeviceItem(pendingKey) }
    public static var hasConnection: Bool { Keychain.hasDeviceItem(key) }
    public static func load() -> ConnectionConfig? {
        Keychain.deviceString(key).flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(ConnectionConfig.self, from: $0) }
    }
    public static func create(_ config: ConnectionConfig) -> Bool {
        guard config.ha != nil, !DemoHouse.enabled,
              ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1",
              let data = try? JSONEncoder().encode(config), let value = String(data: data, encoding: .utf8) else { return false }
        if hasConnection {
            guard recovery != nil, config.pairedScreen else { return false }
            return Keychain.updateDeviceString(value, for: key)
        }
        return Keychain.createDeviceString(value, for: key)
    }
    /// Rotation is always device-local, including migration from a synchronizable pre-release screen connection.
    public static func saveRotated(_ config: ConnectionConfig) -> Bool {
        guard config.pairedScreen, recovery == nil else { return false }
        return hasConnection ? replace(config) : create(config)
    }
    public static func replace(_ config: ConnectionConfig) -> Bool {
        guard hasConnection, !DemoHouse.enabled, ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1",
              let data = try? JSONEncoder().encode(config), let value = String(data: data, encoding: .utf8) else { return false }
        return Keychain.updateDeviceString(value, for: key)
    }
}

/// UI ticks drive this state machine; tests advance its clock without sleeping or making network requests.
@MainActor @Observable public final class TelevisionPairingSession {
    public enum State: Sendable, Equatable { case idle, waiting, backoff, approved, denied, notLocal, unavailable, tooManyScreens, failed }
    public private(set) var state: State = .idle
    public private(set) var code: FlightDayPairing.Code?
    public private(set) var retryAt: Date?
    /// Retained after approval so the admin can finish first-house setup on that same page.
    public private(set) var approvalURL: URL?
    public private(set) var renewed = false
    public private(set) var connection: HAConnection?
    public private(set) var screen: JSONValue = .null
    private var pairing: FlightDayPairing?
    private var base: URL?
    private var name = "Apple TV"
    private var lastPoll: Date?
    private var busyGeneration: UUID?
    private var busy: Bool { busyGeneration != nil }
    private var generation = UUID()
    private let makePairing: @Sendable (URL) -> FlightDayPairing
    public init(makePairing: @escaping @Sendable (URL) -> FlightDayPairing = { FlightDayPairing(base: $0) }) { self.makePairing = makePairing }
    public func retrySeconds(now: Date) -> Int { max(0, Int(ceil(retryAt?.timeIntervalSince(now) ?? 0))) }
    public func begin(base: URL, name: String = "Apple TV", now: Date = .now) async {
        let attempt = UUID()
        await reset(to: attempt)
        guard generation == attempt else { return }
        self.base = base; self.name = name; pairing = makePairing(base)
        await start(now: now)
    }
    private func start(now: Date) async {
        guard let pairing, !busy else { return }
        let attempt = generation; busyGeneration = attempt
        defer { if busyGeneration == attempt { busyGeneration = nil } }
        do {
            let value = try await pairing.start(name: name, kind: "tv", platform: "tvos", version: "2.0", now: now)
            guard generation == attempt else { return }
            code = value; approvalURL = value.approvalURL; retryAt = nil; lastPoll = nil; state = .waiting
        } catch let failure as FlightDayPairing.Backoff {
            guard generation == attempt else { return }
            retryAt = now.addingTimeInterval(Double(failure.retryAfter)); code = nil; state = .backoff
        } catch { if generation == attempt { fail(error, now: now) } }
    }
    public func tick(now: Date = .now) async {
        guard !busy else { return }
        if state == .backoff {
            if retrySeconds(now: now) == 0 { await start(now: now) }
            return
        }
        guard state == .waiting, let pairing, let code else { return }
        if code.expires <= now { renewed = true; await start(now: now); return }
        guard lastPoll.map({ now.timeIntervalSince($0) >= code.pollInterval }) ?? true else { return }
        lastPoll = now; let attempt = generation; busyGeneration = attempt
        defer { if busyGeneration == attempt { busyGeneration = nil } }
        do {
            let response = try await pairing.poll(now: now)
            guard generation == attempt else { return }
            switch response {
            case .pending: break
            case .denied: state = .denied; self.code = nil
            case .approved(let connection, let screen):
                self.connection = connection; self.screen = screen; state = .approved; self.code = nil
                // FlightDayPairing consumed and cleared the secret. Approved sessions are never polled again.
            }
        } catch let error as FlightDayCommandError where ["code_unknown", "code_used"].contains(error.code) {
            guard generation == attempt else { return }
            renewed = true; self.code = nil; state = .backoff; retryAt = now
        } catch let error as FlightDayCommandError where error.code == "rate_limited" { }
        catch { if generation == attempt { fail(error, now: now) } }
    }
    private func fail(_ error: Error, now: Date) {
        code = nil; retryAt = nil; lastPoll = nil
        switch (error as? FlightDayCommandError)?.code {
        case "not_local": state = .notLocal
        case "pairing_disabled": state = .unavailable
        case "too_many_screens": state = .tooManyScreens
        case "rate_limited": state = .backoff; retryAt = now.addingTimeInterval(3)
        default: state = .failed
        }
    }
    public func cancel() async { await reset(to: UUID()) }
    private func reset(to next: UUID) async {
        generation = next; busyGeneration = nil
        let old = pairing; pairing = nil
        state = .idle; code = nil; retryAt = nil; approvalURL = nil; lastPoll = nil; connection = nil; screen = .null; renewed = false
        await old?.cancel()
    }
}
