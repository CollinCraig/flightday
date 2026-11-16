import Foundation

public struct HAEntity: Codable, Identifiable, Hashable, Sendable {
    public var entityID: String
    public var state: String
    public var attributes: [String: JSONValue]
    public var lastChanged: Date?
    public var lastUpdated: Date?

    public var id: String { entityID }
    public var domain: String { String(entityID.prefix { $0 != "." }) }
    public var name: String { attributes["friendly_name"]?.string ?? entityID }
    public var isOn: Bool { ["on", "playing", "home", "open"].contains(state) }
    public var isUnavailable: Bool { state == "unavailable" || state == "unknown" }
    public subscript(_ key: String) -> JSONValue { attributes[key] ?? .null }

    public init(entityID: String, state: String, attributes: [String: JSONValue] = [:], lastChanged: Date? = nil, lastUpdated: Date? = nil) {
        self.entityID = entityID; self.state = state; self.attributes = attributes; self.lastChanged = lastChanged
        self.lastUpdated = lastUpdated
    }

    init?(json j: JSONValue) {
        guard let id = j["entity_id"].string, let st = j["state"].string else { return nil }
        self.init(entityID: id, state: st, attributes: j["attributes"].object, lastChanged: j["last_changed"].date, lastUpdated: j["last_updated"].date)
    }
}

public enum HAError: Error, LocalizedError, Equatable {
    case notConfigured
    case unauthorized
    case http(Int)
    case unreachable(String)
    case protocolError(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "Home Assistant is not connected — add the URL and token in Settings."
        case .unauthorized: "Home Assistant rejected the token."
        case .http(let c): "Home Assistant answered HTTP \(c)."
        case .unreachable(let m): "Home Assistant is unreachable (\(m))."
        case .protocolError(let m): "Home Assistant: \(m)"
        }
    }
}

/// Stateless REST client — usable from the app, App Intents, widgets and the watch.
public struct HAClient: Sendable {
    public let connection: HAConnection

    public init(_ connection: HAConnection) { self.connection = DemoHouse.enabled ? DemoHouse.connection : connection }

    /// A client from the Keychain, or `notConfigured`.
    public static func fromKeychain() throws -> HAClient {
        guard let c = ConnectionConfig.load().ha else { throw HAError.notConfigured }
        return HAClient(c)
    }

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 10
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    public func request(_ path: String, method: String = "GET", body: JSONValue? = nil) -> URLRequest {
        var r = URLRequest(url: URL(string: connection.baseURL.absoluteString + "/api/" + path)!)
        r.httpMethod = method
        r.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        if let body { r.httpBody = body.data; r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }

    @discardableResult
    public func send(_ path: String, method: String = "GET", body: JSONValue? = nil) async throws -> Data {
        let backend = try await FlightDayClients.shared.client(connection)
        return try await backend.send(path, method: method, body: body)
    }
    public var contract: Int { get async throws { try await clientInfo().contract } }
    public func clientInfo() async throws -> FlightDayInfo { try await FlightDayClients.shared.client(connection).info() }
    public func action(_ action: String, data: JSONValue = [:]) async throws -> JSONValue {
        try await haCommand(connection, ["type": "flightday/action", "action": .string(action), "data": data])
    }
    public func screenPrefs(_ prefs: JSONValue? = nil, for screenID: String? = nil) async throws -> JSONValue {
        var command: [String: JSONValue] = ["type": .string(prefs == nil ? "flightday/screen/prefs/get" : "flightday/screen/prefs/set")]
        command["prefs"] = prefs
        if let screenID { command["screen_id"] = .string(screenID) }
        return try await haCommand(connection, command)["prefs"]
    }
    func restSend(_ path: String, method: String, body: JSONValue?) async throws -> Data {
        guard !DemoHouse.enabled, connection.baseURL.host != "demo.invalid" else { throw HAError.protocolError("Demo has no network transport") }
        #if DEBUG
        if ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] == "1", method != "GET" { throw HAError.protocolError("Read-only capture") }
        #endif
        do {
            let (data, resp) = try await Self.session.data(for: request(path, method: method, body: body))
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 { throw HAError.unauthorized }
            guard (200..<300).contains(code) else { throw HAError.http(code) }
            return data
        } catch let e as HAError { throw e } catch { throw HAError.unreachable(error.localizedDescription) }
    }

    func legacySend(_ path: String, method: String, body: JSONValue?) async throws -> Data {
        #if FLIGHTDAY_HOUSE
        return try await restSend(path, method: method, body: body)
        #else
        throw HAError.protocolError("Legacy adapter unavailable in Public")
        #endif
    }

    /// Checks reachability + token; returns the instance name.
    public func ping() async throws -> String {
        let j = try JSONValue.parse(try await send("config"))
        return j["location_name"].string ?? "Home Assistant"
    }

    /// Home position as configured in Home Assistant (`/api/config`) — the only place the home location comes from besides Settings.
    public func homeLocation() async throws -> GeoPoint? {
        let j = try JSONValue.parse(try await send("config"))
        ClockPreferences.shared.observeTimeZone(j["time_zone"].string)
        guard let la = j["latitude"].double, let lo = j["longitude"].double, !(la == 0 && lo == 0) else { return nil }
        return GeoPoint(latitude: la, longitude: lo)
    }

    /// Reachability without a token: is something that looks like Home Assistant answering at this URL?
    public static func probe(baseURL: URL) async -> Bool {
        if DemoHouse.enabled { return true }
        var r = URLRequest(url: baseURL.appendingPathComponent("manifest.json"))
        r.timeoutInterval = 5
        guard let (_, resp) = try? await session.data(for: r) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    public func states() async throws -> [HAEntity] {
        do {
            let values = try JSONValue.parse(try await send("states")).array.compactMap(HAEntity.init(json:))
            ClockPreferences.shared.observeHouse(values.first { $0.entityID == "input_select.time_format" }?.state, reachable: true)
            return values
        } catch {
            ClockPreferences.shared.observeHouse(nil, reachable: false)
            throw error
        }
    }

    public func state(_ entityID: String) async throws -> HAEntity? {
        do { return HAEntity(json: try JSONValue.parse(try await send("states/\(entityID)"))) }
        catch HAError.http(404) { return nil }
    }

    public func call(_ domain: String, _ service: String, entity: String? = nil, entities: [String]? = nil, data: [String: JSONValue] = [:]) async throws {
        var body = data
        if let entity { body["entity_id"] = .string(entity) }
        if let entities { body["entity_id"] = .array(entities.map(JSONValue.string)) }
        try await send("services/\(domain)/\(service)", method: "POST", body: .object(body))
    }

    public func personControl(_ command: HAServiceCall) async throws {
        let backend = try await FlightDayClients.shared.client(connection)
        _ = try await backend.personControl(domain: command.domain, service: command.service, entityID: command.entity, data: .object(command.data))
    }

    public func cameraSnapshot(_ entityID: String) async throws -> Data { try await send("camera_proxy/\(entityID)") }

    public func calendarEvents(from: Date, to: Date) async throws -> [AgendaEvent] {
        let cals = try JSONValue.parse(try await send("calendars")).array
        var out: [AgendaEvent] = []
        let fmt = Date.ISO8601FormatStyle()
        let calendars: [String]
        if try await contract == 3 { calendars = try V3RolesSource(model: await haCommand(connection, ["type": "flightday/model"])).config.roles.agenda_calendars }
        else { calendars = RolesStore.current.roles.agenda_calendars }
        for cal in cals {
            guard let id = cal["entity_id"].string else { continue }
            if !calendars.contains(id) { continue }
            let q = "calendars/\(id)?start=\(fmt.format(from))&end=\(fmt.format(to))".replacingOccurrences(of: "+", with: "%2B")
            guard let data = try? await send(q), let events = try? JSONValue.parse(data).array else { continue }
            out += Self.agendaEvents(events, calendar: cal["name"].string ?? id, entityID: id)
        }
        return out.sorted { $0.start < $1.start }
    }

    /// Shared by REST calendars and synchronous extension snapshots.
    public static func agendaEvents(_ rows: [JSONValue], calendar: String, entityID: String) -> [AgendaEvent] {
        rows.enumerated().compactMap { i, e in
            let allDay = e["start"]["date"].string != nil
            guard let start = e["start"]["dateTime"].date ?? e["start"]["date"].string.flatMap(Self.day) else { return nil }
            let end = e["end"]["dateTime"].date ?? e["end"]["date"].string.flatMap(Self.day) ?? start.addingTimeInterval(3600)
            return AgendaEvent(id: e["uid"].string ?? "\(entityID)-\(i)-\(start.timeIntervalSince1970)", title: e["summary"].string ?? "Event",
                               start: start, end: end, allDay: allDay, location: e["location"].string ?? "", calendar: entityID, source: "Home Assistant")
        }
    }

    /// Events of one Home Assistant calendar (from the agenda/due role lists), with any link found in the description.
    public func events(calendar entityID: String, from: Date, to: Date) async throws -> [AgendaEvent] {
        let fmt = Date.ISO8601FormatStyle()
        let q = "calendars/\(entityID)?start=\(fmt.format(from))&end=\(fmt.format(to))".replacingOccurrences(of: "+", with: "%2B")
        return try JSONValue.parse(try await send(q)).array.enumerated().compactMap { i, e in
            guard let start = e["start"]["dateTime"].date ?? e["start"]["date"].string.flatMap(Self.day) else { return nil }
            let end = e["end"]["dateTime"].date ?? e["end"]["date"].string.flatMap(Self.day) ?? start
            let text = [e["description"].string, e["location"].string].compactMap { $0 }.joined(separator: " ")
            // Prefer the Canvas page itself over links that merely appear in the assignment text.
            let links = text.split(whereSeparator: { " \n\t<>\"()".contains($0) }).filter { $0.hasPrefix("http") }.map(String.init)
            let link = (links.first { $0.contains("instructure.com") || $0.contains("/courses/") } ?? links.first).flatMap { URL(string: $0) }
            return AgendaEvent(id: e["uid"].string ?? "\(entityID)-\(i)-\(start.timeIntervalSince1970)", title: e["summary"].string ?? "Item",
                               start: start, end: end, allDay: e["start"]["date"].string != nil, location: e["location"].string ?? "",
                               calendar: entityID, source: "Home Assistant", url: link)
        }.sorted { $0.start < $1.start }
    }

    public func dueItems(_ entityID: String) async throws -> [AgendaEvent] {
        let response = try JSONValue.parse(try await send("services/todo/get_items?return_response", method: "POST", body: ["entity_id": .string(entityID)]))
        return response["service_response"][entityID]["items"].array.compactMap { item in
            guard item["status"].string != "completed", let due = item["due"].date ?? item["due"].string.flatMap(Self.day) else { return nil }
            return AgendaEvent(id: item["uid"].string ?? entityID + ISO.string(due), title: item["summary"].string ?? "Item", start: due, end: due, allDay: item["due"].string?.count == 10, location: "", calendar: entityID, source: "Home Assistant")
        }
    }

    static func day(_ s: String) -> Date? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        return f.date(from: s)
    }

    // MARK: Omarchy routines (script.goodnight, launch alarm helpers — see ../omarchy-wall/ha)

    public func goodnight(wakeTime: DateComponents?, alarm: Bool, sound: String?, sleepTimer: Int?, volume: Double? = nil) async throws {
        if try await contract == 3 {
            if let sound { _ = try await action("set", data: ["key": "sleep_sound", "value": .string(sound)]) }
            if let volume { _ = try await action("set", data: ["key": "sleep_volume", "value": .number(volume)]) }
            if wakeTime != nil || !alarm { try await setLaunchAlarm(time: wakeTime, enabled: alarm) }
            var data: [String: JSONValue] = [:]
            if let sound { data["sound"] = .string(sound) }
            if let sleepTimer { data["timer_min"] = .number(Double(sleepTimer)) }
            _ = try await action("goodnight", data: .object(data)); return
        }
        try? await setSleepSound(sound, volume: volume)
        if wakeTime != nil || !alarm { try await setLaunchAlarm(time: wakeTime, enabled: alarm) }
        var data: [String: JSONValue] = ["alarm": .bool(alarm)]
        if let volume { data["volume"] = .number(volume) }
        if let h = wakeTime?.hour, let m = wakeTime?.minute { data["wake_time"] = .string(String(format: "%02d:%02d", h, m)) }
        if let sound { data["sound"] = .string(sound) }
        if let sleepTimer { data["sleep_timer"] = .number(Double(sleepTimer)) }
        try await send("services/script/goodnight", method: "POST", body: .object(data))
    }

    public static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// Sets a dated, one-shot override and the master switch. Weekly helpers are edited separately.
    public func setLaunchAlarm(time: DateComponents?, enabled: Bool, day: Date? = nil) async throws {
        for command in WakeSchedule.calls(time: time, enabled: enabled, day: day) {
            try await call(command.domain, command.service, entity: command.entity, data: command.data)
        }
    }

    /// The day a wake time refers to: today if that time is still ahead and it is before 04:00 now, otherwise tomorrow.
    public static func wakeDay(for time: DateComponents?, now: Date = .now) -> Date {
        let cal = ClockPreferences.shared.calendar
        if cal.component(.hour, from: now) < 4, let t = time, let today = cal.date(bySettingHour: t.hour ?? 7, minute: t.minute ?? 0, second: 0, of: now), today > now { return now }
        return cal.date(byAdding: .day, value: 1, to: now) ?? now
    }

    /// The loudest the launch alarm may get (`input_number.alarm_max_volume`).
    public func setAlarmMaxVolume(_ value: Double) async throws {
        try await call("input_number", "set_value", entity: "input_number.alarm_max_volume", data: ["value": .number(value)])
    }

    /// Sets one weekday's wake time in the weekly schedule.
    public func setWeekdayTime(_ weekday: String, hour: Int, minute: Int) async throws {
        try await call("input_datetime", "set_datetime", entity: "input_datetime.launch_time_\(weekday)", data: ["time": .string(String(format: "%02d:%02d:00", hour, minute))])
    }

    public func setSleepSound(_ sound: String?, volume: Double?) async throws {
        if let sound { try await call("input_select", "select_option", entity: "input_select.sleep_sound", data: ["option": .string(sound)]) }
        if let volume { try await call("input_number", "set_value", entity: "input_number.sleep_volume", data: ["value": .number(volume)]) }
    }

    /// Fires the house-wide `omarchy_wall` event (needs an admin token; other screens follow it).
    public func fireWall(_ action: String, data: [String: JSONValue] = [:]) async throws {
        var body = data
        body["action"] = .string(action)
        try await send("events/omarchy_wall", method: "POST", body: .object(body))
    }

    /// Ends sleep mode everywhere.
    public func wake() async throws {
        if try await contract == 3 { _ = try await action("wake_now"); return }
        try? await call("input_boolean", "turn_off", entity: "input_boolean.sleep_mode")
        try await fireWall("wake")
    }

    /// Scrub: stops the launch alarm now (`script.launch_alarm_scrub`, which fires `omarchy_wall {action: scrub}`).
    public func scrubAlarm(by: String = "apple") async throws { try await runAlarmScript("scrub", until: nil, by: by) }

    /// I'm up: `script.launch_alarm_up` while the house is in an alarm; otherwise the plain wake.
    public func alarmUp(by: String = "apple") async throws {
        try await call("script", "turn_on", entity: "script.launch_alarm_up", data: ["variables": ["by": .string(by)]])
    }

    /// Snooze: `script.launch_alarm_snooze` holds for ten minutes, then runs a one-minute countdown (it fires
    /// `{action: snooze, until}`, later `launch_sequence` and `wake`). `until` is only used when the script is missing.
    public func snoozeAlarm(until: Date, by: String = "apple") async throws { try await runAlarmScript("snooze", until: until, by: by) }

    /// Runs `script.launch_alarm_<action>` when the house has it. Without it, the event alone is fired so the other
    /// screens still follow (each one then runs the countdown itself).
    private func runAlarmScript(_ action: String, until: Date?, by: String) async throws {
        let id = "script.launch_alarm_\(action)"
        try await call("script", "turn_on", entity: id, data: ["variables": ["by": .string(by)]])
    }
}

// MARK: - WebSocket

public enum HAEvent: Sendable {
    case contract(FlightDayInfo)
    case model(JSONValue)
    case launch(JSONValue)
    case devices([HADevice])
    case registry(RoleRegistry)
    case comfort
    case snapshot([HAEntity])
    case changed(entityID: String, HAEntity?)
    /// A house-wide `omarchy_wall` event (goodnight, launch_sequence, wake, blackout, scrub, snooze).
    case wall(WallEvent)
    /// Entities the registry marks hidden or disabled — never shown.
    case hidden(Set<String>)
    case forecast(entity: String, kind: String, rows: JSONValue)
}

/// The `omarchy_wall` Home Assistant event that keeps every screen in step for Sleep & Wake.
public struct WallEvent: Sendable, Equatable, Identifiable {
    public enum Action: Sendable, Equatable {
        case goodnight(sound: String, soundURL: URL?, volume: Double?)
        case launchSequence(at: Date)
        case wake
        case blackout
        /// Scrub (wake v2): the alarm is called off and the house goes back to night; sleep mode stays on.
        case scrub
        /// "I'm up" (`script.launch_alarm_up`): the alarm ends, sleep mode goes off, the briefing stays.
        case up
        /// "Back to bed" after I'm up: only the screens it names (the bedroom) return to night.
        case backToBed(sound: String)
        /// The launch alarm is held until `until`, when a one-minute countdown starts (liftoff at `until` + 60 s).
        case snooze(until: Date)
        /// Snooze was refused: the deadline is under three minutes away. The alarm carries on.
        case snoozeDenied
        case wakeDelayed(at: Date, stateBefore: String)
        case wakeCancelled(stateBefore: String)
    }
    /// Wake v2 (`v: 2`) fields, when the house sends them.
    /// Screen ids the alarm is meant for (nil = every screen, as before v2).
    public var screens: [String]?
    public var audioScreens: [String]?
    /// V3 audio is always opt-in per event, independent of visual targets.
    public func playsAudio(on screenID: String) -> Bool { audioScreens?.contains(screenID) ?? (contract != 3) }
    public var contract = 2
    /// Liftoff as the house has it (for a snooze: the new liftoff).
    public var launchAt: Date?
    /// Whether one more Snooze is allowed.
    public var canSnooze: Bool?
    /// This snooze runs into the deadline; there will be no further one.
    public var final = false
    /// A test alarm (`script.launch_alarm_test`).
    public var test = false
    public var alarmID: String?
    public var sequence: Int?
    public var quiet = false
    public var bedroom: String?
    public var advanced = false
    public var deadline: Date?
    public var deadlineReason: String?
    public var deadlineReasonData: JSONValue?
    public var deadlineReasonText: String? {
        guard let reason = deadlineReasonData, let kind = reason["kind"].string else { return deadlineReason }
        let clock = (reason["at"].date ?? deadline).map { ClockPreferences.time($0) } ?? ""
        return kind == "event" ? (reason["title"].string ?? "Event") + " " + clock : kind == "window" ? "Snooze window" : "Up by " + clock
    }
    public var snoozes: Int?
    public var crew: String?
    public var duration: Double?
    public var sceneFrom: Double?

    /// Should a screen with this id run this alarm? Events without a target list are for every screen.
    public func targets(_ screenID: String) -> Bool { screens.map { contract == 3 ? $0.contains(screenID) : $0.isEmpty || $0.contains(screenID) } ?? (contract != 3) }
    /// Snooze length and the countdown that follows it (`script.launch_alarm_snooze`).
    public static let snoozeLength: TimeInterval = 10 * 60
    public static let snoozeCountdown: TimeInterval = 60
    public let id = UUID()
    public var action: Action
    public var nextWake: JSONValue = .null
    public var hasNextWake = false
    public var returnsToNight: Bool {
        switch action {
        case .wakeDelayed(_, let state), .wakeCancelled(let state): ["countdown", "ringing", "snoozed", "running", "ramp", "alarm"].contains(state)
        default: false
        }
    }

    public init(_ action: Action) { self.action = action }

    public init?(data d: JSONValue, base: URL) {
        switch d["action"].string {
        case "goodnight":
            var url: URL?
            if let s = d["sound_url"].string, !s.isEmpty { url = s.hasPrefix("http") || s.hasPrefix("demo-sound:") && base.host == "demo.invalid" ? URL(string: s) : URL(string: base.absoluteString + (s.hasPrefix("/") ? s : "/" + s)) }
            action = .goodnight(sound: d["sound"].string ?? "Off", soundURL: url, volume: d["volume"].double)
        case "launch_sequence":
            guard let at = Self.date(d["launch_at"]) else { return nil }
            action = .launchSequence(at: at)
        case "wake_delayed":
            guard let at = d["wake_at"].date, let state = d["state_before"].string else { return nil }
            action = .wakeDelayed(at: at, stateBefore: state)
        case "wake_cancelled":
            guard let state = d["state_before"].string else { return nil }
            action = .wakeCancelled(stateBefore: state)
        case "wake": action = .wake
        case "blackout": action = .blackout
        case "scrub": action = .scrub
        case "up": action = .up
        case "snooze_denied": action = .snoozeDenied
        case "back_to_bed": action = .backToBed(sound: d["sound"].string ?? "Off")
        case "snooze":
            // The countdown starts a minute before the new liftoff; `launch_at` (v2) is the liftoff itself.
            let launchAt = Self.date(d["launch_at"])
            let until = launchAt.map { $0.addingTimeInterval(-Self.snoozeCountdown) } ?? Self.date(d["until"]) ?? Date.now.addingTimeInterval(Self.snoozeLength)
            action = .snooze(until: until)
        default: return nil
        }
        if case .array(let list) = d["screens"] { screens = list.compactMap(\.string) }
        hasNextWake = d.object.keys.contains("next_wake"); nextWake = d["next_wake"]
        launchAt = Self.date(d["launch_at"])
        audioScreens = d["audio_screens"].isNull ? nil : d["audio_screens"].array.compactMap(\.string)
        canSnooze = Self.bool(d["can_snooze"])
        final = Self.bool(d["final"]) ?? (d["kind"].string == "final")
        test = Self.bool(d["test"]) ?? false
        alarmID = d["alarm_id"].string
        advanced = Self.bool(d["advanced"]) ?? false
        deadline = Self.date(d["deadline"])
        deadlineReason = d["deadline_reason"].string
        snoozes = d["snoozes"].int
        crew = d["crew"].string
        duration = d["duration_s"].double ?? d["countdown_seconds"].double
        sceneFrom = d["scene_from"].double
    }

    static func date(_ v: JSONValue) -> Date? { v.date ?? v.double.map(Date.init(timeIntervalSince1970:)) }
    /// Template output arrives as a JSON bool, or as "True" / "false" text.
    static func bool(_ v: JSONValue) -> Bool? {
        if let b = v.bool { return b }
        if let s = v.string?.lowercased() { return s == "true" ? true : s == "false" ? false : nil }
        return nil
    }
}

/// Live state feed: authenticates, sends one full snapshot, then `state_changed` events. Finishes by throwing when the socket drops.
public func haEventStream(_ conn: HAConnection) -> AsyncThrowingStream<HAEvent, Error> {
    AsyncThrowingStream { continuation in
        let task = Task {
            do {
                let backend = try await FlightDayClients.shared.client(conn)
                for try await event in try await backend.events() { continuation.yield(event) }
                continuation.finish()
            } catch { continuation.finish(throwing: error) }
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}

#if FLIGHTDAY_HOUSE
func haLegacyEventStream(_ conn: HAConnection) -> AsyncThrowingStream<HAEvent, Error> {
    if DemoHouse.enabled || conn.baseURL.host == "demo.invalid" {
        return AsyncThrowingStream { continuation in
            let task = Task { do { for try await event in try await DemoHouse.transport.events() { continuation.yield(event) }; continuation.finish() } catch { continuation.finish(throwing: error) } }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    return AsyncThrowingStream { continuation in
        let task = Task {
            var comps = URLComponents(url: conn.baseURL.appendingPathComponent("api/websocket"), resolvingAgainstBaseURL: false)!
            comps.scheme = conn.baseURL.scheme == "https" ? "wss" : "ws"
            let ws = URLSession.shared.webSocketTask(with: comps.url!)
            ws.maximumMessageSize = 32 * 1024 * 1024
            ws.resume()
            defer { ws.cancel(with: .goingAway, reason: nil) }

            func receive() async throws -> JSONValue {
                switch try await ws.receive() {
                case .string(let s): return try JSONValue.parse(Data(s.utf8))
                case .data(let d): return try JSONValue.parse(d)
                @unknown default: return .null
                }
            }
            func send(_ v: JSONValue) async throws { try await ws.send(.string(String(decoding: v.data, as: UTF8.self))) }

            do {
                var msg = try await receive()
                if msg["type"].string == "auth_required" {
                    try await send(["type": "auth", "access_token": .string(conn.token)])
                    msg = try await receive()
                }
                guard msg["type"].string == "auth_ok" else {
                    throw msg["type"].string == "auth_invalid" ? HAError.unauthorized : HAError.protocolError("unexpected handshake")
                }
                try await send(["id": 1, "type": "get_states"])
                try await send(["id": 2, "type": "subscribe_events", "event_type": "state_changed"])
                try await send(["id": 3, "type": "subscribe_events", "event_type": "omarchy_wall"])
                try await send(["id": 4, "type": "config/entity_registry/list"])
                try await send(["id": 9, "type": "config/device_registry/list"])
                try await send(["id": 10, "type": "config/area_registry/list"])
                var registry = RoleRegistry()
                var weatherSubscriptions = Set<Int>()
                func subscribeWeather(_ entity: HAEntity?) async throws {
                    guard let entity else { return }
                    for (id, kind) in HouseWeather.subscriptions(for: entity) {
                        if weatherSubscriptions.insert(id).inserted {
                            try await send(["id": .number(Double(id)), "type": "weather/subscribe_forecast", "entity_id": .string(entity.entityID), "forecast_type": .string(kind)])
                        }
                    }
                }
                let pinger = Task {
                    var id = 20000
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(30))
                        id += 1
                        try await send(["id": .number(Double(id)), "type": "ping"])
                    }
                }
                defer { pinger.cancel() }
                while !Task.isCancelled {
                    let m = try await receive()
                    if let id = m["id"].int, let subscription = HouseWeather.subscription(id), m["type"].string == "event" || (m["type"].string == "result" && m["success"].bool == false) {
                        let kind = subscription.kind
                        var rows = JSONValue.null
                        if m["event"]["type"].string == kind, case .array = m["event"]["forecast"] { rows = m["event"]["forecast"] }
                        continuation.yield(.forecast(entity: subscription.entity, kind: kind, rows: rows))
                    } else if m["id"].int == 9, m["type"].string == "result" {
                        continuation.yield(.devices(m["result"].array.compactMap(HADevice.parse)))
                        registry.devices = Dictionary(m["result"].array.compactMap { v in v["id"].string.map { ($0, v) } }, uniquingKeysWith: { _, b in b })
                        continuation.yield(.registry(registry))
                    } else if m["id"].int == 10, m["type"].string == "result" {
                        registry.areas = Dictionary(m["result"].array.compactMap { v in v["area_id"].string.map { ($0, v) } }, uniquingKeysWith: { _, b in b })
                        continuation.yield(.registry(registry))
                    } else if m["id"].int == 4, m["type"].string == "result" {
                        registry.entities = Dictionary(m["result"].array.compactMap { v in v["entity_id"].string.map { ($0, v) } }, uniquingKeysWith: { _, b in b })
                        continuation.yield(.registry(registry))
                        let hidden = m["result"].array.compactMap { e in (!e["hidden_by"].isNull || !e["disabled_by"].isNull) ? e["entity_id"].string : nil }
                        continuation.yield(.hidden(Set(hidden)))
                    } else if m["id"].int == 1, m["type"].string == "result" {
                        let states = m["result"].array.compactMap(HAEntity.init(json:))
                        continuation.yield(.snapshot(states))
                        for id in HouseWeather.entities { try await subscribeWeather(states.first { $0.entityID == id }) }
                    } else if m["type"].string == "event", m["event"]["event_type"].string == "state_changed" {
                        let d = m["event"]["data"]
                        if let id = d["entity_id"].string {
                            let entity = HAEntity(json: d["new_state"])
                            continuation.yield(.changed(entityID: id, entity))
                            if HouseWeather.entities.contains(id) { try await subscribeWeather(entity) }
                        }
                    } else if m["type"].string == "event", m["event"]["event_type"].string == "omarchy_wall" {
                        let data = m["event"]["data"]
                        if SmartComfort.isNudge(data) { continuation.yield(.comfort) }
                        else if let e = WallEvent(data: data, base: conn.baseURL) { continuation.yield(.wall(e)) }
                    }
                }
                continuation.finish()
            } catch let e as HAError {
                continuation.finish(throwing: e)
            } catch {
                continuation.finish(throwing: HAError.unreachable(error.localizedDescription))
            }
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}
#else
func haLegacyEventStream(_ conn: HAConnection) -> AsyncThrowingStream<HAEvent, Error> {
    AsyncThrowingStream { $0.finish(throwing: HAError.protocolError("Legacy adapter unavailable in Public")) }
}
#endif

/// One command over a short-lived socket (for things REST cannot do, e.g. `camera/stream`).
public func haCommand(_ conn: HAConnection, _ payload: [String: JSONValue]) async throws -> JSONValue {
    try await FlightDayClients.shared.client(conn).command(.object(payload))
}

#if FLIGHTDAY_HOUSE
func haLegacyCommand(_ conn: HAConnection, _ payload: [String: JSONValue]) async throws -> JSONValue {
    if DemoHouse.enabled || conn.baseURL.host == "demo.invalid" { return try await DemoHouse.transport.command(.object(payload)) }
    #if DEBUG
    if ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] == "1" { throw HAError.protocolError("Read-only capture") }
    #endif
    var comps = URLComponents(url: conn.baseURL.appendingPathComponent("api/websocket"), resolvingAgainstBaseURL: false)!
    comps.scheme = conn.baseURL.scheme == "https" ? "wss" : "ws"
    let ws = URLSession.shared.webSocketTask(with: comps.url!)
    ws.resume()
    defer { ws.cancel(with: .goingAway, reason: nil) }
    func receive() async throws -> JSONValue {
        switch try await ws.receive() {
        case .string(let s): return try JSONValue.parse(Data(s.utf8))
        case .data(let d): return try JSONValue.parse(d)
        @unknown default: return .null
        }
    }
    func send(_ v: JSONValue) async throws { try await ws.send(.string(String(decoding: v.data, as: UTF8.self))) }
    do {
        var msg = try await receive()
        if msg["type"].string == "auth_required" {
            try await send(["type": "auth", "access_token": .string(conn.token)])
            msg = try await receive()
        }
        guard msg["type"].string == "auth_ok" else { throw HAError.unauthorized }
        var p = payload
        p["id"] = 1
        try await send(.object(p))
        for _ in 0..<20 {
            let m = try await receive()
            guard m["id"].int == 1, m["type"].string == "result" else { continue }
            if m["success"].bool == false { throw HAError.protocolError(m["error"]["message"].string ?? "command failed") }
            return m["result"]
        }
        throw HAError.protocolError("no result")
    } catch let e as HAError { throw e } catch { throw HAError.unreachable(error.localizedDescription) }
}
#else
func haLegacyCommand(_ conn: HAConnection, _ payload: [String: JSONValue]) async throws -> JSONValue {
    throw HAError.protocolError("Legacy adapter unavailable in Public")
}
#endif

/// HLS playlist URL for a camera (`camera/stream`), absolute and ready for AVPlayer.
public func haCameraStreamURL(_ conn: HAConnection, entityID: String) async throws -> URL {
    let r = try await haCommand(conn, ["type": "camera/stream", "entity_id": .string(entityID), "format": "hls"])
    guard let path = r["url"].string, let u = URL(string: conn.baseURL.absoluteString + path) else { throw HAError.protocolError("no stream url") }
    return u
}
