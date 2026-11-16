import Foundation

public struct FlightDayInfo: Sendable, Equatable {
    public enum Principal: String, Sendable { case admin, user, screen }
    public var contract: Int
    public var principal: Principal
    public var screenID: String?
    public var legacy: Bool
    public var readOnly: Bool
    public var version: String?
    public init(contract: Int, principal: Principal = .user, screenID: String? = nil, legacy: Bool = false, readOnly: Bool = false, version: String? = nil) {
        self.contract = contract; self.principal = principal; self.screenID = screenID; self.legacy = legacy; self.readOnly = readOnly; self.version = version
    }
}

/// Three backends, one app-facing contract. Writes and socket subscriptions cannot bypass selection.
public protocol FlightDayClient: Sendable {
    var contract: Int { get }
    func info() async throws -> FlightDayInfo
    func send(_ path: String, method: String, body: JSONValue?) async throws -> Data
    func command(_ payload: JSONValue) async throws -> JSONValue
    func personControl(domain: String, service: String, entityID: String, data: JSONValue) async throws -> JSONValue
    func events() async throws -> AsyncThrowingStream<HAEvent, Error>
}

public extension FlightDayClient {
    /// Called only by a native control's user gesture. Automated paths continue through send/command.
    func personControl(domain: String, service: String, entityID: String, data: JSONValue) async throws -> JSONValue {
        var body = data.object; body["entity_id"] = .string(entityID)
        _ = try await send("services/\(domain)/\(service)", method: "POST", body: .object(body))
        return [:]
    }
}

/// The existing house protocol lives only here; Tier 1 has no event bus subscription or writes.
#if FLIGHTDAY_HOUSE
public struct LegacyV2Client: FlightDayClient {
    public let contract = 2
    let connection: HAConnection
    let readOnly: Bool
    public init(_ connection: HAConnection, readOnly: Bool = false) { self.connection = connection; self.readOnly = readOnly }
    public func info() async throws -> FlightDayInfo {
        guard !connection.pairedScreen else { throw FlightDayCommandError("unauthorized") }
        return FlightDayInfo(contract: 2, legacy: !readOnly, readOnly: readOnly)
    }
    public func send(_ path: String, method: String, body: JSONValue?) async throws -> Data {
        guard !DemoHouse.enabled, !connection.pairedScreen else { throw FlightDayCommandError("unauthorized") }
        guard !readOnly || method == "GET" else { throw FlightDayCommandError("unauthorized") }
        return try await HAClient(connection).legacySend(path, method: method, body: body)
    }
    public func command(_ payload: JSONValue) async throws -> JSONValue {
        guard !DemoHouse.enabled, !connection.pairedScreen else { throw FlightDayCommandError("unauthorized") }
        if readOnly {
            let reads = ["get_states", "get_config", "config/entity_registry/list", "config/device_registry/list", "config/area_registry/list", "camera/stream", "media_player/browse_media"]
            guard reads.contains(payload["type"].string ?? "") else { throw FlightDayCommandError("unauthorized") }
        }
        return try await haLegacyCommand(connection, payload.object)
    }
    public func events() async throws -> AsyncThrowingStream<HAEvent, Error> {
        let info = try await info()
        return AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.contract(info))
                do {
                    if readOnly {
                        let entities = (try? await command(["type": "config/entity_registry/list"]))?.array ?? []
                        let devices = (try? await command(["type": "config/device_registry/list"]))?.array ?? []
                        let areas = (try? await command(["type": "config/area_registry/list"]))?.array ?? []
                        continuation.yield(.registry(RoleRegistry(entities: entities, devices: devices, areas: areas)))
                        // Tier 1 is discovery/read-only; no custom or generic event bus subscription.
                        while !Task.isCancelled {
                            let values = try JSONValue.parse(try await send("states", method: "GET", body: nil)).array.compactMap(HAEntity.init(json:))
                            continuation.yield(.snapshot(values)); try await Task.sleep(for: .seconds(30))
                        }
                    } else { for try await event in haLegacyEventStream(connection) { continuation.yield(event) } }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#else
public struct LegacyV2Client: FlightDayClient {
    public let contract = 2
    private let pairedScreen: Bool
    public init(_ connection: HAConnection, readOnly: Bool = false) { pairedScreen = connection.pairedScreen }
    private var unavailable: FlightDayCommandError { FlightDayCommandError(pairedScreen || DemoHouse.enabled ? "unauthorized" : "legacy_unavailable") }
    public func info() async throws -> FlightDayInfo { throw unavailable }
    public func send(_ path: String, method: String, body: JSONValue?) async throws -> Data { throw unavailable }
    public func command(_ payload: JSONValue) async throws -> JSONValue { throw unavailable }
    public func events() async throws -> AsyncThrowingStream<HAEvent, Error> { throw unavailable }
}
#endif

public struct DemoFlightDayClient: FlightDayClient {
    public let contract = 3
    private let backend: FlightDayV3Client
    private let transport: DemoTransport
    public init(transport: DemoTransport = DemoHouse.transport) {
        self.transport = transport
        backend = FlightDayV3Client(DemoHouse.connection, wire: DemoFixtureWire(transport), rest: { path, method, body in try await transport.request(path, method: method, body: body ?? .null) })
    }
    public func personControl(domain: String, service: String, entityID: String, data: JSONValue) async throws -> JSONValue {
        try await backend.personControl(domain: domain, service: service, entityID: entityID, data: data)
    }
    public func info() async throws -> FlightDayInfo { try await backend.info() }
    public func send(_ path: String, method: String, body: JSONValue?) async throws -> Data {
        if path.hasPrefix("services/todo/get_items") || path.hasPrefix("services/flightday/") { return try await transport.request(path, method: method, body: body ?? .null) }
        return try await backend.send(path, method: method, body: body)
    }
    public func command(_ payload: JSONValue) async throws -> JSONValue { try await backend.command(payload) }
    public func events() async throws -> AsyncThrowingStream<HAEvent, Error> { try await backend.events() }
}

/// Discovery is single-flight per connection and never downgrades on auth/policy/network failure.
public actor FlightDayClients {
    public static let shared = FlightDayClients()
    private var selections: [(HAConnection, Task<any FlightDayClient, Error>)] = []
    private var demo: (DemoHouse.Selection, String, DemoFlightDayClient)?
    private let wireFactory: @Sendable (HAConnection) -> any FlightDayWire
    public init(wireFactory: @escaping @Sendable (HAConnection) -> any FlightDayWire = { FlightDaySocket($0) }) { self.wireFactory = wireFactory }
    public func discardLegacyConnection(_ connection: HAConnection) { selections.removeAll { $0.0 == connection } }
    public func client(_ connection: HAConnection) async throws -> any FlightDayClient {
        if DemoHouse.enabled || connection.baseURL.host == "demo.invalid" {
            let selection = DemoHouse.selection, platform = DemoHouse.platform
            if let demo, demo.0 == selection, demo.1 == platform { return demo.2 }
            let client = DemoFlightDayClient(); demo = (selection, platform, client); return client
        }
        if let task = selections.first(where: { $0.0 == connection })?.1 { return try await task.value }
        let wireFactory = self.wireFactory
        let task = Task<any FlightDayClient, Error> {
            if connection.mode == .legacyV2 {
                guard !connection.pairedScreen else { throw FlightDayCommandError("unauthorized") }
                #if FLIGHTDAY_HOUSE
                let house = HouseSwitchClient(connection, wireFactory: wireFactory)
                try await house.prepare()
                return house
                #else
                throw FlightDayCommandError("legacy_unavailable")
                #endif
            }
            let v3 = FlightDayV3Client(connection, wire: wireFactory(connection))
            do { _ = try await v3.info(); return v3 }
            catch let error as FlightDayCommandError where error.code == "unknown_command" {
                await v3.close()
                guard connection.mode == .automatic, !connection.pairedScreen else { throw error }
                #if FLIGHTDAY_HOUSE
                return LegacyV2Client(connection, readOnly: true)
                #else
                throw FlightDayCommandError("legacy_unavailable")
                #endif
            } catch { await v3.close(); throw error }
        }
        selections.append((connection, task))
        do { return try await task.value }
        catch { selections.removeAll { $0.0 == connection }; throw error }
    }
}

/// One explicit legacy-to-semantic map at the compatibility boundary. V3 wire ids always come from model.entities.
public enum FlightDayKeys {
    public static var legacy: [String: String] {
        var pairs = ["alarm_enabled": "input_boolean.launch_alarm_enabled", "wake_override": "input_datetime.launch_override",
                     "sleep_mode": "input_boolean.sleep_mode", "sleep_scope": "input_select.sleep_scope", "launch_state": "input_select.launch_state",
                     "last_morning": "input_text.launch_last", "ready_lead": "input_number.launch_ready_lead", "sleep_timer": "input_number.sleep_timer_minutes",
                     "comfort_schedule": "input_boolean.comfort_schedule_enabled", "temp_night": "input_number.night_temperature",
                     "temp_wake": "input_number.wake_temperature", "temp_day": "input_number.day_temperature", "day_starts": "input_datetime.day_temperature_time"]
        for key in ["snooze_minutes", "snooze_window", "sleep_volume", "alarm_max_volume", "day_volume"] { pairs[key] = "input_number." + (key == "day_volume" ? "launch_day_volume" : key) }
        for key in ["sleep_sound", "time_format", "briefing_hours"] { pairs[key] = "input_select." + key }
        for day in HAClient.weekdays {
            pairs["wake_" + day.prefix(3)] = "input_datetime.launch_time_" + day
            pairs["alarm_" + day.prefix(3)] = "input_boolean.launch_alarm_" + day
            pairs["bedtime_" + day.prefix(3)] = "input_datetime.bedtime_" + day
            pairs["up_by_" + day.prefix(3)] = "input_datetime.up_by_" + day
            pairs["crew_" + day.prefix(3)] = "input_select.launch_crew_" + day
        }
        return pairs
    }
    public static func key(legacyID: String) -> String? { legacy.first { $0.value == legacyID }?.key }
    public static func projected(_ values: [HAEntity], model: JSONValue) -> [HAEntity] {
        var result = Dictionary(values.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        for (key, alias) in legacy {
            guard let actual = model["entities"][key].string, var value = result[actual] else { continue }
            value.entityID = alias; result[alias] = value
        }
        if let value = model["launch"]["state"].string {
            result["input_select.launch_state"] = HAEntity(entityID: "input_select.launch_state", state: value, attributes: model["launch"].object)
            let fields = ["launch_at": "input_datetime.launch_at", "up_at": "input_datetime.launch_up_at", "count_at": "input_datetime.launch_count_at"]
            for (key, alias) in fields { if let date = model["launch"][key].string { result[alias] = HAEntity(entityID: alias, state: date) } }
            result["input_text.launch_context"] = HAEntity(entityID: "input_text.launch_context", state: String(decoding: model["launch"].data, as: UTF8.self))
            result["input_boolean.back_to_bed"] = HAEntity(entityID: "input_boolean.back_to_bed", state: model["launch"]["back_to_bed"].bool == true ? "on" : "off")
        }
        return Array(result.values)
    }
}

/// The integration supplies identity; a screen never derives or sends an id to identify itself.
public enum FlightDayIdentity {
    private static let state = NSLock()
    nonisolated(unsafe) private static var bound: (HAConnection, String?)?
    public static var screenID: String? { state.lock(); defer { state.unlock() }; return bound?.1 }
    public static func bind(_ info: FlightDayInfo, connection: HAConnection) { state.lock(); defer { state.unlock() }; bound = (connection, info.contract == 3 ? info.screenID : nil) }
    public static func clear() { state.lock(); defer { state.unlock() }; bound = nil }
}


/// House-only switch boundary. Public and paired-screen discovery retain their existing policy.
public final class HouseSwitchClient: FlightDayClient, @unchecked Sendable {
    private let connection: HAConnection
    private let wireFactory: @Sendable (HAConnection) -> any FlightDayWire
    private let readStates: @Sendable () async throws -> [HAEntity]
    private let reportSeen: (@Sendable (JSONValue) async -> Void)?
    private let lock = NSLock()
    private var selected: any FlightDayClient
    private var running = false
    private var switchStateSeen: String?
    private var finalSeen: Bool
    private let loadFinal: @Sendable () -> Bool
    private let saveFinal: @Sendable () -> Void
    private let legacyID = ScreenPrefs.deviceID
    public var contract: Int { current().contract }
    init(_ connection: HAConnection, wireFactory: @escaping @Sendable (HAConnection) -> any FlightDayWire,
         readStates: (@Sendable () async throws -> [HAEntity])? = nil, reportSeen: (@Sendable (JSONValue) async -> Void)? = nil,
         loadFinal: (@Sendable () -> Bool)? = nil, saveFinal: (@Sendable () -> Void)? = nil) {
        self.connection = connection; self.wireFactory = wireFactory; self.reportSeen = reportSeen
        self.readStates = readStates ?? { try JSONValue.parse(try await HAClient(connection).legacySend("states", method: "GET", body: nil)).array.compactMap(HAEntity.init(json:)) }
        let key = "flightday.house.switch.final|" + connection.baseURL.absoluteString + "|" + ScreenPrefs.deviceID
        let readFinal = loadFinal ?? { SharedContainer.defaults.bool(forKey: key) }
        self.loadFinal = readFinal
        self.saveFinal = saveFinal ?? { SharedContainer.defaults.set(true, forKey: key) }
        let terminal = readFinal(); self.finalSeen = terminal
        selected = terminal ? FlightDayV3Client(connection, wire: wireFactory(connection)) : LegacyV2Client(connection)
    }
    private func current() -> any FlightDayClient { lock.lock(); defer { lock.unlock() }; return selected }
    private func select(_ client: any FlightDayClient) { lock.lock(); selected = client; lock.unlock(); Task { await self.report() } }
    private func observe(_ event: HAEvent) {
        lock.lock(); defer { lock.unlock() }
        switch event {
        case .launch(let value): running = Self.active(value["state"].string)
        case .model(let value): running = Self.active(value["launch"]["state"].string)
        case .snapshot(let rows): running = Self.active(rows.first { $0.id == "input_select.launch_state" }?.state)
        case .changed(let id, let value) where id == "input_select.launch_state": running = Self.active(value?.state)
        default: break
        }
    }
    private static func active(_ state: String?) -> Bool { ["countdown", "ringing", "snoozed"].contains(state ?? "") }
    private func saw(_ value: String?) {
        lock.lock(); switchStateSeen = ["installed", "shadow", "engine_live", "live", "final"].contains(value ?? "") ? value : nil
        if value == "final" { finalSeen = true }; lock.unlock()
        if value == "final" { saveFinal() }
    }
    private func finalized() -> Bool { lock.lock(); let value = finalSeen; lock.unlock(); return value || loadFinal() }
    private func seen() -> String? { lock.lock(); defer { lock.unlock() }; return switchStateSeen }
    private func busy() -> Bool { lock.lock(); defer { lock.unlock() }; return running }
    private func desired() async throws -> Int {
        let wire = wireFactory(connection)
        do {
            let value = try await wire.command(["type": "flightday/info"])
            await wire.close()
            saw(value["switch_state"].string)
            guard value["contract"].int == 3 else { throw FlightDayCommandError("update_required") }
            return finalized() || ["live", "final"].contains(value["switch_state"].string ?? "") && value["legacy_hold"].bool != true ? 3 : 2
        } catch let error as FlightDayCommandError where ["unknown_command", "not_found"].contains(error.code) {
            await wire.close(); saw(nil); return finalized() ? 3 : 2
        } catch { await wire.close(); throw error }
    }
    private func backend(_ version: Int) -> any FlightDayClient {
        version == 3 ? FlightDayV3Client(connection, wire: wireFactory(connection)) : LegacyV2Client(connection)
    }
    public func info() async throws -> FlightDayInfo { try await current().info() }
    public func send(_ path: String, method: String, body: JSONValue?) async throws -> Data { try await current().send(path, method: method, body: body) }
    public func command(_ payload: JSONValue) async throws -> JSONValue { try await current().command(payload) }
    public func personControl(domain: String, service: String, entityID: String, data: JSONValue) async throws -> JSONValue {
        try await current().personControl(domain: domain, service: service, entityID: entityID, data: data)
    }
    private func report() async {
        if let reportSeen { await reportSeen(Self.seenPayload(contract: contract, state: seen(), version: "fixture")); return }
        let config = ConnectionConfig.load()
        guard let hub = WallhubClient(config.wallhubURL, token: config.wallhubToken), !hub.token.isEmpty else { return }
        var request = URLRequest(url: hub.base.appendingPathComponent("v1/screens").appendingPathComponent(legacyID).appendingPathComponent("seen"))
        request.httpMethod = "POST"; request.timeoutInterval = 7
        request.setValue("Bearer " + hub.token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.seenPayload(contract: contract, state: seen(), version: Self.heartbeatVersion).data
        await HubSeenTransport.shared.send(request, body: Self.seenPayload(contract: contract, state: seen(), version: Self.heartbeatVersion))
    }
    static var heartbeatVersion: String {
        versionLabel(marketingVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0",
                     build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0")
    }
    static func versionLabel(marketingVersion: String, build: String) -> String { "\(marketingVersion) (\(build))" }
    static func seenPayload(contract: Int, state: String?, version: String, credential: String = "legacy") -> JSONValue {
        ["contract": .number(Double(contract)), "backend": .string(contract == 3 ? "v3" : "legacy"),
         "client_level": .number(Double(ClientCompatibility.CLIENT_LEVEL)), "app_version": .string(version), "platform": "apple", "switch_state_seen": state.map(JSONValue.string) ?? .null, "credential": .string(contract == 3 && ["screen", "person"].contains(credential) ? credential : "legacy")]
    }
    public func prepare() async throws {
        if !finalized() || contract == 2 { observe(.snapshot(try await readStates())) }
        let version = try await desired()
        if !busy() {
            if version != contract {
                let previous = current(); select(backend(version))
                if let v3 = previous as? FlightDayV3Client { await v3.close() }
            }
        }
    }
    public func events() async throws -> AsyncThrowingStream<HAEvent, Error> {
        // Reconnects always rediscover; a running alarm retains the last selected backend.
        try await prepare()
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    while !Task.isCancelled {
                        let client = self.current()
                        if client.contract == 2 { RolesStore.activate(origin: self.connection.baseURL) }
                        let stream = try await client.events()
                        try await withThrowingTaskGroup(of: Int.self) { group in
                            group.addTask {
                                for try await event in stream { self.observe(event); continuation.yield(event) }
                                throw HAError.unreachable("House stream ended")
                            }
                            group.addTask {
                                while !Task.isCancelled {
                                    Task { await self.report() }
                                    try await Task.sleep(for: .seconds(60))
                                    if let desired = try? await self.desired(), desired != client.contract, !self.busy() { return desired }
                                }
                                throw CancellationError()
                            }
                            defer { group.cancelAll() }
                            if let version = try await group.next() { self.select(self.backend(version)) }
                        }
                        if let v3 = client as? FlightDayV3Client { await v3.close() }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Compatibility never depends on marketing/build labels. Malformed fields are compatible.
public enum ClientCompatibility {
    public static let CLIENT_LEVEL = 2
    public static func supports(_ minimum: JSONValue) -> Bool {
        guard case .number(let value) = minimum, value.isFinite, value.rounded() == value else { return true }
        return Double(CLIENT_LEVEL) >= value
    }
}

/// One process-lifetime fallback shared by Legacy and migrated screen/person reporters.
actor HubSeenTransport {
    static let shared = HubSeenTransport()
    private var omitLevel = false
    func send(_ original: URLRequest, body: JSONValue,
              transport: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(for: $0) }) async {
        var request = original
        var fields = body.object
        if omitLevel { fields["client_level"] = nil }
        request.httpBody = JSONValue.object(fields).data
        do {
            let (_, response) = try await transport(request)
            if (response as? HTTPURLResponse)?.statusCode == 422, fields["client_level"] != nil {
                omitLevel = true
                fields["client_level"] = nil
                request.httpBody = JSONValue.object(fields).data
                _ = try? await transport(request)
            }
        } catch { /* A failed beat never stops the caller's loop. */ }
    }
}
