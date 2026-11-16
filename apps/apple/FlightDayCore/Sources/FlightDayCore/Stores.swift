import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif
import Observation
#if os(iOS)
import UIKit
#endif

// MARK: - Space

@MainActor @Observable
public final class SpaceStore {
    public private(set) var launches: [Launch] = []
    public private(set) var events: [SpaceEvent] = []
    public private(set) var crew: Crew = .empty
    public private(set) var news: [NewsArticle] = []
    public private(set) var iss: ISSFix?
    public private(set) var track: [GeoPoint] = []
    public private(set) var updated: [String: Date] = [:]
    public private(set) var stale: [String: Bool] = [:]
    public private(set) var errors: [String: String] = [:]

    /// Tracked mission + provider priorities (SPEC v1.6). Persisted in the shared container; synced through wallhub when configured.
    public var prefs: LaunchPrefs {
        didSet {
            guard prefs != oldValue else { return }
            SharedContainer.save(prefs, key: Self.prefsKey)
            onPrefsChanged?(prefs)
        }
    }
    /// Hook for the app layer (reload widgets, update the Live Activity, push to wallhub).
    public var onPrefsChanged: ((LaunchPrefs) -> Void)?

    nonisolated static let prefsKey = "launch.prefs.v1"
    private var loops: [Task<Void, Never>] = []
    private var lastISSFetch = Date.distantPast
    private var lastISSTrack = Date.distantPast

    public init() {
        prefs = SharedContainer.load(LaunchPrefs.self, key: Self.prefsKey) ?? LaunchPrefs()
        if let c = SpaceAPI.cachedLaunches() { launches = c.value; updated["launches"] = c.fetchedAt; stale["launches"] = c.stale }
        news = SpaceAPI.cachedNews()
    }

    nonisolated public static func storedPrefs() -> LaunchPrefs { SharedContainer.load(LaunchPrefs.self, key: prefsKey) ?? LaunchPrefs() }

    /// wallhub's featured mission and ordered list. While it is fresh it decides what leads; the device's own rules are
    /// only the fallback for when the hub cannot be reached.
    public var featured: Hub.Featured? = Hub.cachedFeatured()

    private func freshFeatured(_ now: Date) -> Hub.Featured? {
        guard let f = featured, now.timeIntervalSince(f.fetchedAt) < 20 * 60 else { return nil }
        return f
    }

    public var selection: MissionSelection { selection(at: .now) }
    public func selection(at now: Date) -> MissionSelection {
        MissionSelection.select(launches: launches, prefs: prefs, featured: freshFeatured(now), hubExpected: Hub.base != nil, now: now)
    }
    /// The manifest: wallhub's order (selected, then its priority-sorted list) when available, otherwise by time.
    public var upcoming: [Launch] {
        if let f = freshFeatured(.now), !f.ordered.isEmpty { return f.ordered }
        return launches.filter { !$0.hasEnded() }
    }

    // MARK: tracking

    public func track(_ launch: Launch) {
        var p = prefs
        p.trackedLaunchID = launch.id
        p.trackedName = "\(launch.rocket) · \(launch.mission)"
        p.updatedAt = .now
        prefs = p
    }

    public func untrack() {
        guard prefs.trackedLaunchID != nil else { return }
        var p = prefs
        p.trackedLaunchID = nil
        p.trackedName = nil
        p.updatedAt = .now
        prefs = p
    }

    public func isTracked(_ l: Launch) -> Bool { prefs.trackedLaunchID == l.id }

    public func setOrder(_ order: [ProviderClass]) { var p = prefs; p.order = order; p.updatedAt = .now; prefs = p }
    public func setHidden(_ c: ProviderClass, _ hidden: Bool) {
        var p = prefs
        if hidden { p.hidden.insert(c) } else { p.hidden.remove(c) }
        p.updatedAt = .now
        prefs = p
    }

    /// The tracked launch ended (or left the feed after its date) → auto-unpin.
    private func autoUnpin() {
        guard let id = prefs.trackedLaunchID else { return }
        if let l = launches.first(where: { $0.id == id }) {
            if l.hasEnded() { untrack() }
        } else if updated["launches"] != nil, stale["launches"] == false, !launches.isEmpty {
            untrack()
        }
    }

    // MARK: refresh

    public func start() {
        guard loops.isEmpty else { return }
        loops = [
            loop(every: 30 * 60) { await $0.refreshLaunches() },
            loop(every: 60 * 60) { await $0.refreshEvents() },
            loop(every: 6 * 3600) { await $0.refreshCrew() },
            loop(every: 15 * 60) { await $0.refreshNews() },
        ]
    }

    public func stop() { loops.forEach { $0.cancel() }; loops = [] }

    private func loop(every seconds: TimeInterval, _ body: @escaping @MainActor (SpaceStore) async -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await body(self)
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    public func refreshAll() async {
        async let a: Void = refreshLaunches()
        async let b: Void = refreshNews()
        async let c: Void = refreshEvents()
        async let d: Void = refreshCrew()
        _ = await (a, b, c, d)
    }

    private func apply<T: Sendable>(_ topic: String, _ load: () async throws -> SpaceAPI.Loaded<T>, _ set: (T) -> Void) async {
        do {
            let r = try await load()
            set(r.value)
            updated[topic] = r.fetchedAt
            stale[topic] = r.stale
            errors[topic] = nil
        } catch {
            stale[topic] = true
            errors[topic] = error.localizedDescription
        }
    }

    public func refreshLaunches() async {
        await apply("launches", { try await SpaceAPI.launches() }) { self.launches = $0 }
        autoUnpin()
    }
    public func refreshEvents() async { await apply("events", { try await SpaceAPI.events() }) { self.events = $0 } }
    public func refreshCrew() async { await apply("crew", { try await SpaceAPI.crew() }) { self.crew = $0 } }
    public func refreshNews() async { await apply("news", { try await SpaceAPI.news() }) { self.news = $0 } }

    /// Runs while a view that shows the ISS is on screen (`.task { await space.watchISS() }`).
    public func watchISS(interval: TimeInterval = 10) async {
        // Several tiles may watch at once; they share one fetch cadence.
        while !Task.isCancelled {
            if Date.now.timeIntervalSince(lastISSFetch) >= interval - 1 {
                lastISSFetch = .now
                if let fix = try? await SpaceAPI.issFix() {
                    iss = fix
                    errors["iss"] = nil
                } else {
                    errors["iss"] = "no fix"
                }
                if Date.now.timeIntervalSince(lastISSTrack) > 10 * 60 {
                    lastISSTrack = .now
                    let t = await SpaceAPI.issTrack()
                    if !t.isEmpty { track = t } else { lastISSTrack = .distantPast }
                }
            }
            try? await Task.sleep(for: .seconds(interval))
        }
    }

    /// Stale = the source said so, or the last good copy is older than `after`.
    public func isStale(_ topic: String, after: TimeInterval, now: Date = .now) -> Bool {
        guard let at = updated[topic] else { return false }
        return stale[topic] == true || now.timeIntervalSince(at) > after
    }

    public func ageText(_ topic: String, now: Date = .now) -> String? {
        guard let at = updated[topic] else { return nil }
        let m = Int(now.timeIntervalSince(at) / 60)
        let age = m < 1 ? "just now" : m < 60 ? "\(m)m ago" : "\(m / 60)h ago"
        return stale[topic] == true ? "last known · \(age)" : age
    }
}

// MARK: - Home Assistant

public struct AlarmState: Codable, Sendable, Equatable {
    public var hour: Int
    public var minute: Int
    public var enabled: Bool
    /// "Home Assistant" when read from `input_datetime.launch_time`, "this device" otherwise.
    public var source: String

    public init(hour: Int = 7, minute: Int = 0, enabled: Bool = false, source: String = "this device", date: Date? = nil) {
        self.hour = hour; self.minute = minute; self.enabled = enabled; self.source = source; self.date = date
    }
    /// When the alarm next rings according to the weekday schedule (nil = derive from hour/minute).
    public var date: Date?
    public var components: DateComponents { DateComponents(hour: hour, minute: minute) }
    /// "Sat 06:30"
    public var label: String {
        guard let date else { return timeText }
        return "\(date.formatted(.dateTime.weekday(.abbreviated))) \(timeText)"
    }
    public var timeText: String { ClockPreferences.parts(hour: hour, minute: minute).text }
    /// The next time this alarm would fire.
    public func nextFire(after now: Date = .now) -> Date {
        if let date, date > now { return date }
        return ClockPreferences.shared.calendar.nextDate(after: now, matching: components, matchingPolicy: .nextTime) ?? now
    }
}

public struct NowPlaying: Sendable, Equatable, Identifiable {
    public var id: String
    public var room: String
    public var title: String
    public var artist: String
    public var app: String
    public var artURL: URL?
    public var isPlaying: Bool
    public var volume: Double?
}

@MainActor @Observable
public final class HomeStore {
    public enum Status: Equatable, Sendable {
        case notConfigured, connecting, connected, unauthorized
        case unreachable(String)

        public var isConnected: Bool { self == .connected }
        public var label: String {
            switch self {
            case .notConfigured: "token needed"
            case .connecting: "connecting…"
            case .connected: "connected"
            case .unauthorized: "token rejected"
            case .unreachable: "unreachable"
            }
        }
    }

    public private(set) var connectionLostAt: Date? = .distantPast
    public private(set) var status: Status = .notConfigured {
        didSet {
            if status.isConnected { connectionLostAt = nil }
            else if oldValue.isConnected { connectionLostAt = .now }
            refreshClock()
        }
    }
    public func refreshClock() {
        ClockPreferences.shared.observeHouse(entities["input_select.time_format"]?.state, reachable: status.isConnected)
    }
    public private(set) var entities: [String: HAEntity] = [:]
    public private(set) var lastError: String?
    public private(set) var roborockRooms: [RoborockRoom] = []
    public private(set) var mediaFavorites: [String: JSONValue] = [:]
    public private(set) var v3VacuumRooms: [JSONValue] = []
    private var favoritesReadAt: [String: Date] = [:]
    public var pairedScreen: Bool { clientInfo?.principal == .screen || connection?.pairedScreen == true }
    public func refreshMediaFavorites(_ entityID: String) async {
        guard contract == 3, !pairedScreen, status.isConnected, let client else { return }
        guard favoritesReadAt[entityID].map({ Date.now.timeIntervalSince($0) >= 600 }) ?? true else { return }
        let origin = connection
        do {
            let result = try await client.mediaFavorites(entityID)
            guard connection == origin, status.isConnected else { return }
            mediaFavorites[entityID] = result; favoritesReadAt[entityID] = .now
        } catch { mediaFavorites[entityID] = nil; favoritesReadAt[entityID] = nil }
    }
    public private(set) var comfortPending = false
    public private(set) var houseCheckPending = false
    public private(set) var devices: [HADevice] = []
    public private(set) var registry = RoleRegistry()
    public var roleSuggestions: RoleSuggestions.Result { RoleSuggestions.make(states: Array(entities.values), registry: registry, hidden: Set(RolesStore.current.roles.hidden)) }
    public var houseCheck: HouseCheck { HouseCheck(entities: entities, connected: status.isConnected) }
    private var roborockMapRevision: String?
    public var smartComfort: SmartComfort { SmartComfort(entities: entities, connected: status.isConnected) }
    public var roborock: Roborock { Roborock(entities: entities, connected: status.isConnected, rooms: roborockRooms, registry: registry) }
    /// Entities hidden or disabled in Home Assistant's registry.
    public private(set) var hidden: Set<String> = []
    /// Most recent house-wide Sleep & Wake event (observe `wallEvent?.id`).
    public private(set) var wakeControlsRefused = false
    public func suppressWakeControls() { wakeControlsRefused = true }
    public private(set) var wakeNightMessage: String?
    public var wallEvent: WallEvent? {
        didSet {
            guard let event = wallEvent, event.id != oldValue?.id else { return }
            switch event.action {
            case .wakeDelayed(let at, _):
                flightDayModel = WakeModelUpdate.applying(event, to: flightDayModel)
                if event.returnsToNight { wakeNightMessage = WakeCopy.text("wake.delayed", time: ClockPreferences.time(at)); audioEvent = nil }
            case .wakeCancelled:
                flightDayModel = WakeModelUpdate.applying(event, to: flightDayModel)
                if event.returnsToNight { wakeNightMessage = WakeCopy.text("wake.cancelled"); audioEvent = nil }
            case .launchSequence, .wake, .up: wakeNightMessage = nil
            default: break
            }
            if event.launchAt != nil || event.alarmID != nil { alarmContext = event }
            switch event.action {
            case .launchSequence, .goodnight: audioEvent = event
            case .up, .scrub, .snooze, .blackout: audioEvent = nil
            case .wake: if case .goodnight = audioEvent?.action { audioEvent = nil }
            default: break
            }
            onWallEvent?(event)
        }
    }
    public private(set) var alarmContext: WallEvent?
    public private(set) var audioEvent: WallEvent?
    public var wakeScreenID = ScreenPrefs.deviceID {
        didSet { if wakeScreenID != oldValue, status.isConnected { wallEvent = recoveredWakeEvent() } }
    }
    public private(set) var mornings: [WakeMorning] = []
    public private(set) var goodnights: [GoodnightRecord] = []
    private var historyGeneration = 0
    public private(set) var morningHistoryUnavailable = false
    /// Hook for the app layer: every Sleep & Wake event, from the house or from this device (notifications, Live Activity).
    public var onWallEvent: ((WallEvent) -> Void)?
    /// The device-local alarm used until Home Assistant provides `input_datetime.launch_time`.
    public var localAlarm: AlarmState { didSet { SharedContainer.save(localAlarm, key: "alarm.local.v1"); onAlarmChanged?(localAlarm) } }
    /// Hook for the app layer (schedule the on-device alarm notification, reload widgets).
    public var onAlarmChanged: ((AlarmState) -> Void)?

    private var connection: HAConnection?
    private var runner: Task<Void, Never>?
    public private(set) var forecasts: [String: HAWeatherForecast] = [:]

    public init() {
        localAlarm = SharedContainer.load(AlarmState.self, key: "alarm.local.v1") ?? AlarmState()
        if let r = SharedContainer.load(Remembered.self, key: "ha.sleep.helpers.v1") { remembered = r.entities; rememberedAt = r.at }
    }

    // The Sleep & Wake helpers as last read from the house. When Home Assistant cannot be reached the wake time, the week
    // and the sound still show — marked "as of" — instead of dropping to this device's own alarm. Lights, media and
    // sleep mode are never taken from here: those must be live or absent.
    private struct Remembered: Codable { var at: Date; var entities: [String: HAEntity] }
    private var remembered: [String: HAEntity] = [:]
    public private(set) var rememberedAt: Date?
    private static func isSleepHelper(_ id: String) -> Bool {
        id.hasPrefix("input_datetime.launch_time") || id.hasPrefix("input_boolean.launch_alarm") || id == "input_select.sleep_sound"
            || id == "input_number.sleep_volume" || id == "input_number.alarm_max_volume" || id == "input_datetime.launch_override" || id == "input_select.briefing_hours"
    }
    private func remember() {
        let helpers = entities.filter { Self.isSleepHelper($0.key) }
        guard !helpers.isEmpty else { return }
        remembered = helpers
        rememberedAt = .now
        SharedContainer.save(Remembered(at: .now, entities: helpers), key: "ha.sleep.helpers.v1")
    }
    /// The house is set up but not reachable right now, and its schedule is shown from the last time it was.
    public var scheduleIsRemembered: Bool { !status.isConnected && connection != nil && !remembered.isEmpty }
    private func helper(_ id: String) -> HAEntity? { status.isConnected ? entities[id] : (connection != nil ? remembered[id] : nil) }

    #if DEBUG
    public var wakeCaptureOverride: Date?
    #endif
    public var wakeControlService: (any WakeControlService)?
    /// HA-W1 confirmed result only; subsequent HA state events remain authoritative.
    public func acceptWakeDelay(_ reply: WakeDelayReply, origin: HAConnection?) {
        guard reply.ok, let at = reply.wakeAt, origin == connection else { return }
        #if DEBUG
        if wakeControlCapture { wakeCaptureOverride = at; return }
        #endif
        if contract == 3 {
            var event = WallEvent(.wakeDelayed(at: at, stateBefore: reply.stateBefore ?? "idle")); event.contract = 3
            wallEvent = event; return
        }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = ClockPreferences.shared.calendar.timeZone; f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        optimistic("input_datetime.launch_override", state: f.string(from: at))
    }

    public func acceptWakeCancel(_ reply: WakeCancelReply, origin: HAConnection?) {
        guard reply.ok, origin == connection, contract == 3 else { return }
        var event = WallEvent(.wakeCancelled(stateBefore: reply.stateBefore ?? "idle")); event.contract = 3; event.nextWake = reply.nextWake; event.hasNextWake = reply.hasNextWake
        wallEvent = event
    }

    public var client: HAClient? { connection.map(HAClient.init) }
    public private(set) var clientInfo: FlightDayInfo?
    public private(set) var screenRecovery: ScreenRecovery?
    public var contract: Int { clientInfo?.contract ?? 2 }
    public private(set) var flightDayModel: JSONValue = .null
    public var integrationModel: FlightDayModel { FlightDayModel(flightDayModel) }
    public var integrations: [FlightDayModel.Integration] { integrationModel.integrations }
    private var authenticatedHAUserID: String?
    public var currentPersonID: String? { integrationModel.personID(haUserID: authenticatedHAUserID, pairedScreen: pairedScreen) }
    public var lines: [FlightDayModel.Line] { integrationModel.lines.filter { $0.person == nil || !pairedScreen && $0.person == currentPersonID } }
    public var checks: [FlightDayModel.Check] { integrationModel.visibleChecks(personID: currentPersonID, pairedScreen: pairedScreen) }
    public private(set) var integrationPending = false
    public private(set) var integrationMessage: String?
    public var canManageIntegrations: Bool {
        #if os(watchOS)
        false
        #else
        contract == 3 && !pairedScreen && clientInfo?.readOnly == false && status.isConnected && (clientInfo?.principal == .admin || DemoHouse.enabled)
        #endif
    }
    public func integrationLines(on surface: String, now: Date) -> [FlightDayModel.Line] {
        var people = Set(currentPersonID.map { [$0] } ?? [])
        if surface == "briefing", !pairedScreen { people.formUnion(flightDayModel["launch"]["crew"].array.compactMap(\.string)) }
        return integrationModel.visibleLines(on: surface, now: now, people: people)
    }
    private func installIntegrationModel(_ value: JSONValue) throws {
        RolesStore.install(try V3RolesSource(model: value)); flightDayModel = value; onModel?(value)
    }
    @discardableResult public func updateIntegrationConfig(_ patch: JSONValue) async -> Bool {
        guard canManageIntegrations, !integrationPending, let client, let revision = flightDayModel["revision"].int else { return false }
        integrationPending = true; integrationMessage = nil; defer { integrationPending = false }
        let origin = connection
        do {
            _ = try await haCommand(client.connection, ["type": "flightday/config/update", "base_revision": .number(Double(revision)), "patch": patch])
            let value = try await haCommand(client.connection, ["type": "flightday/model"])
            guard connection == origin else { return false }
            try installIntegrationModel(value); integrationMessage = "Saved"; return true
        } catch {
            guard connection == origin else { return false }
            if let value = try? await haCommand(client.connection, ["type": "flightday/model"]), connection == origin { try? installIntegrationModel(value) }
            integrationMessage = (error as? FlightDayCommandError)?.code == "revision_conflict" ? "Settings changed. Review the latest values and try again." : "Could not save. Check Home Assistant and try again."
            return false
        }
    }
    @discardableResult public func setIntegration(_ id: String, enabled: Bool) async -> Bool {
        guard integrations.contains(where: { $0.id == id }) else { return false }
        if enabled, let missing = FlightDayIntegrationPolicy.missingRequirement(id, model: flightDayModel, states: entities) { integrationMessage = missing; return false }
        return await updateIntegrationConfig(["modules": .object([id: .bool(enabled)])])
    }
    @discardableResult public func setCrewMemberWakes(_ id: String, wakes: Bool) async -> Bool {
        guard canManageIntegrations else { return false }
        var people = flightDayModel["config"]["people"].array
        guard let index = people.firstIndex(where: { $0["id"].string == id }) else { return false }
        var person = people[index].object; person["wakes"] = .bool(wakes); people[index] = .object(person)
        return await updateIntegrationConfig(["people": .array(people)])
    }
    @discardableResult public func removeIntegration(_ id: String) async -> Bool {
        guard canManageIntegrations, !integrationPending, id.hasPrefix("x_"), integrations.contains(where: { $0.id == id && $0.kind == "external" }), let client else { return false }
        integrationPending = true; defer { integrationPending = false }
        let origin = connection
        do {
            try await client.call("flightday", "unregister_integration", data: ["id": .string(id)])
            let value = try await haCommand(client.connection, ["type": "flightday/model"])
            guard connection == origin else { return false }
            try installIntegrationModel(value); integrationMessage = "Removed"; return true
        } catch { if connection == origin { integrationMessage = "Could not remove this integration" }; return false }
    }
    public func canRunIntegrationCheck(_ check: FlightDayModel.Check) -> Bool {
        guard status.isConnected, !integrationPending, let action = check.allowedAction,
              checks.contains(where: { $0.id == check.id && $0.action == check.action }) else { return false }
        if pairedScreen, action.domain == "vacuum", action.service == "clean_rooms" { return false }
        if pairedScreen, action.domain == "scene" { guard let entity = entities[action.entityID] else { return false }; return canActivate(entity) }
        return true
    }
    @discardableResult public func runIntegrationCheck(_ check: FlightDayModel.Check) async -> Bool {
        guard canRunIntegrationCheck(check), let action = check.allowedAction else { return false }
        integrationPending = true; defer { integrationPending = false }
        let ok = await perform(HAServiceCall(domain: action.domain, service: action.service, entity: action.entityID, data: action.data.object))
        integrationMessage = ok ? "Request sent" : lastError ?? "Could not send this request"
        return ok
    }
    @discardableResult public func postDemoSampleLine() async -> Bool {
        guard DemoHouse.enabled, !pairedScreen, connection?.baseURL.host == "demo.invalid", !integrationPending, let client else { return false }
        integrationPending = true; defer { integrationPending = false }
        do {
            let recording = try DemoHouse.fixture()["extensions"]["calls"].array.first { $0["service"].string == "post_line" }
            guard let recording else { return false }
            try await client.call("flightday", "post_line", data: recording["data"].object)
            let value = try await haCommand(client.connection, ["type": "flightday/model"])
            guard DemoHouse.enabled, connection == client.connection else { return false }
            try installIntegrationModel(value); integrationMessage = "Sample line posted"; return true
        } catch { integrationMessage = "Could not post the sample line"; return false }
    }
    public var onModel: ((JSONValue) -> Void)?
    public var onClientInfo: ((FlightDayInfo) -> Void)?
    private var heartbeat: Task<Void, Never>?
    private var heartbeatActivity = ScreenHeartbeat()
    private var heartbeatState: String?
    public func screenForeground(_ active: Bool) { heartbeatActivity.setForeground(active) }
    public func screenInput() { heartbeatActivity.input() }
    public func screenHeartbeatState(_ state: String) { if ["day", "ambient", "night", "alarm"].contains(state) { heartbeatState = state } }

    public func start(_ conn: HAConnection?) {
        guard conn != connection || runner == nil else { return }
        if conn != connection {
            forecasts = (SharedContainer.load([String: HAWeatherForecast].self, key: "ha.weather.forecasts.v1") ?? [:]).filter { $0.value.origin == conn?.baseURL.absoluteString }
        }
        runner?.cancel()
        connection = conn
        audioEvent = nil; authenticatedHAUserID = nil; integrationMessage = nil
        mediaFavorites = [:]; favoritesReadAt = [:]; v3VacuumRooms = []; roborockRooms = []
        clientInfo = nil; screenRecovery = nil; flightDayModel = .null; wakeControlsRefused = false; heartbeat?.cancel(); heartbeat = nil
        FlightDayIdentity.clear()
        if let conn { RolesStore.activate(origin: conn.baseURL) } else { RolesStore.install(LocalRolesSource(config: .empty)) }
        entities = [:]
        devices = []
        guard let conn else { status = .notConfigured; runner = nil; return }
        status = .connecting
        runner = Task { [weak self] in
            var delay = 2.0
            while !Task.isCancelled {
                do {
                    for try await event in haEventStream(conn) {
                        guard let self, self.connection == conn, !Task.isCancelled else { return }
                        switch event {
                        case .contract(let info):
                            self.clientInfo = info
                            FlightDayIdentity.bind(info, connection: conn)
                            if let id = info.screenID { self.wakeScreenID = id }
                            self.onClientInfo?(info)
                            if info.contract == 3, info.principal != .screen {
                                let user = try? await haCommand(conn, ["type": "auth/current_user"])
                                guard self.connection == conn else { return }
                                self.authenticatedHAUserID = user?["id"].string
                            }
                            self.heartbeat?.cancel()
                            if info.contract == 3 {
                                self.heartbeat = Task { [weak self] in
                                    while !Task.isCancelled {
                                        guard let self, self.connection == conn else { return }
                                        let state = self.heartbeatState ?? (self.launchInProgress ? "alarm" : self.sleepMode ? "night" : "day")
                                        do {
                                            _ = try await haCommand(conn, self.heartbeatActivity.payload(state: state, appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0").object)
                                        } catch {
                                            guard self.connection == conn, !Task.isCancelled else { return }
                                            if self.recordScreenFailure(error) { return }
                                        }
                                        try? await Task.sleep(for: .seconds(60))
                                    }
                                }
                            }
                        case .model(let value):
                            if WakeControlAccess.screenAlarm(info: self.clientInfo, model: self.flightDayModel) != WakeControlAccess.screenAlarm(info: self.clientInfo, model: value) { self.wakeControlsRefused = false }
                            if self.pairedScreen, let recovery = ScreenRecovery.inModel(value, screenID: self.clientInfo?.screenID) {
                                self.recordScreenFailure(FlightDayCommandError(recovery.rawValue)); return
                            }
                            let source = try V3RolesSource(model: value)
                            RolesStore.install(source)
                            self.flightDayModel = value
                            let projection = FlightDayModel(value)
                            if self.pairedScreen || projection.hasEntityInfo {
                                self.registry = projection.entityRegistry
                                self.entities = Dictionary(projection.clientStates(Array(self.entities.values), pairedScreen: self.pairedScreen).map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
                            }
                            ClockPreferences.shared.observeTimeZone(value["home"]["time_zone"].string)
                            self.onModel?(value)
                        case .launch(let value):
                            var model = self.flightDayModel.object; model["launch"] = value; self.flightDayModel = .object(model)
                        case .devices(let devices): self.devices = devices
                        case .registry(let registry): self.registry = registry; if self.contract != 3 { await self.refreshRoborockRooms() }
                        case .comfort:
                            await self.refreshComfort()
                        case .snapshot(let list):
                            let previousAlarm = self.alarm
                            RolesStore.observe(list)
                            self.entities = Dictionary(list.map { ($0.entityID, $0) }, uniquingKeysWith: { $1 })
                            self.status = .connected
                            self.lastError = self.clientInfo?.readOnly == true ? "Update Flight Day" : nil
                            delay = 2
                            self.remember()
                            if self.contract != 3 { self.wallEvent = self.recoveredWakeEvent() }
                            if self.alarm != previousAlarm { self.onAlarmChanged?(self.alarm) }
                            await self.refreshMornings()
                            if self.contract != 3 { await self.refreshRoborockRooms() }
                        case .changed(let id, let entity):
                            let previousAlarm = self.alarm
                            self.entities[id] = entity
                            if let entity { RolesStore.observe([entity]) }
                            if self.contract != 3 && (id == Roborock.mapID || (self.registry.sameDevice(id, Roborock.entityID) && id.hasPrefix("select.") && id.contains("map"))) { await self.refreshRoborockRooms() }
                            if id == "input_select.time_format" { self.refreshClock() }
                            if Self.isSleepHelper(id) { self.remember() }
                            if self.alarm != previousAlarm { self.onAlarmChanged?(self.alarm) }
                            if id == "input_text.launch_last" || id == "script.goodnight" { await self.refreshMornings() }
                        case .wall(let e):
                            self.wallEvent = e
                        case .hidden(let ids):
                            self.hidden = ids
                        case .forecast(let entity, let kind, let rows):
                            guard self.connection == conn else { continue }
                            let key = HouseWeather.cacheKey(entity: entity, kind: kind)
                            if HouseWeather.entities.first == entity { self.forecasts[kind] = nil } // Retire the unscoped legacy cache.
                            if rows.isNull {
                                if var cached = self.forecasts[key] {
                                    cached.available = false; self.forecasts[key] = cached
                                }
                                SharedContainer.save(self.forecasts, key: "ha.weather.forecasts.v1")
                                continue
                            }
                            let unit = self.entities[entity]?["temperature_unit"].string
                            let cached = self.forecasts[key]?.observing(rows, at: .now, unit: unit)
                                ?? HAWeatherForecast(origin: conn.baseURL.absoluteString, observedAt: .now, rows: rows, unit: unit)
                            self.forecasts[key] = cached
                            SharedContainer.save(self.forecasts, key: "ha.weather.forecasts.v1")
                        }
                    }
                } catch {
                    guard let self, self.connection == conn, !Task.isCancelled else { return }
                    if self.recordScreenFailure(error) { return }
                    if ScreenRecovery.isAuthenticationFailure(error) {
                        self.status = .unauthorized; self.lastError = error.localizedDescription; self.heartbeat?.cancel(); return
                    }
                    self.status = .unreachable(error.localizedDescription)
                    self.lastError = error.localizedDescription
                }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 60)
            }
        }
    }

    /// Stop old-token traffic while the rotation probe may authenticate and retire it.
    public func waitForScreenCredential() {
        start(nil)
        status = .connecting
    }

    @discardableResult public func recordScreenFailure(_ error: Error) -> Bool {
        guard let reason = ScreenRecovery.detect(error, pairedScreen: pairedScreen) else { return false }
        screenRecovery = reason; lastError = reason.message; status = .unauthorized
        stop()
        return true
    }

    public func stop() { runner?.cancel(); runner = nil; heartbeat?.cancel(); heartbeat = nil }

    @discardableResult public func editHouseCheck(_ edit: HouseCheck.Edit, by: String) async -> Bool {
        guard !houseCheckPending, status.isConnected, let client else { return false }
        houseCheckPending = true
        defer { houseCheckPending = false }
        let origin = connection
        // Re-read list helpers immediately before a shared edit, preserving other entries and live bounds.
        for id in [HouseCheck.sensorID, edit.helper, HouseCheck.dismissedID] {
            do {
                let value = try await client.state(id)
                guard connection == origin, status.isConnected else { return false }
                entities[id] = value
            } catch { lastError = "House check could not be refreshed"; return false }
        }
        guard let calls = houseCheck.commands(edit, entities: entities, devices: devices, connected: status.isConnected, by: by) else {
            lastError = "House check changed or the setting is unavailable"; return false
        }
        for command in calls {
            guard connection == origin, status.isConnected, await perform(command) else { return false }
        }
        // No optimistic item removal or invented helper value. HA's GET/stream confirms the result.
        for id in [HouseCheck.sensorID, edit.helper, HouseCheck.dismissedID] {
            guard let value = try? await client.state(id), connection == origin, status.isConnected else { continue }
            entities[id] = value
        }
        return true
    }

    public func refreshComfort() async {
        guard status.isConnected, let client else { return }
        let origin = connection
        for id in ["sensor.comfort_status", "sensor.comfort_plan"] {
            guard let value = try? await client.state(id), connection == origin, status.isConnected else { continue }
            if (entities[id]?.lastUpdated ?? .distantPast) <= (value.lastUpdated ?? .distantPast) { entities[id] = value }
        }
    }
    @discardableResult public func cleanVacuumRoom(_ roomID: String) async -> Bool {
        guard contract == 3, !pairedScreen, status.isConnected, let vacuum = RolesStore.current.roles.vacuum,
              v3VacuumRooms.contains(where: { $0["id"].string == roomID }) else { return false }
        return await perform(HAServiceCall(domain: "vacuum", service: "clean_rooms", entity: vacuum, data: ["rooms": [.string(roomID)]]))
    }
    public func refreshRoborockRooms() async {
        if contract == 3 {
            guard !pairedScreen, status.isConnected, let client, let id = RolesStore.current.roles.vacuum else { v3VacuumRooms = []; return }
            let origin = connection
            let result = try? await client.vacuumRooms(id)
            guard connection == origin else { return }
            v3VacuumRooms = result?["adapter"].isNull == false ? result?["rooms"].array ?? [] : []
            return
        }
        guard status.isConnected, let client, entities[Roborock.entityID] != nil, registry.platform(Roborock.entityID) == "roborock" else { roborockRooms = []; return }
        let origin = connection
        let revision = entities[Roborock.mapID]?.state
        roborockRooms = []; roborockMapRevision = revision
        // get_maps is a read-only integration service, not a vacuum action.
        if let data = try? await client.send("services/roborock/get_maps?return_response", method: "POST", body: ["entity_id": .string(Roborock.entityID)]),
           let response = try? JSONValue.parse(data), connection == origin, status.isConnected,
           roborockMapRevision == revision { roborockRooms = Roborock.readRooms(response["service_response"].isNull ? response : response["service_response"]) }
    }
    @discardableResult public func comfortAction(_ action: ComfortAction, by: String) async -> Bool {
        guard !comfortPending else { return false }
        guard let command = SmartComfort.command(action, by: by, entities: entities, connected: status.isConnected) else { lastError = "Comfort action unavailable"; return false }
        comfortPending = true; defer { comfortPending = false }
        let result = await perform(command)
        if result { await refreshComfort() }
        return result
    }
    @discardableResult public func saveComfortSetting(id: String, value: JSONValue) async -> Bool {
        guard !comfortPending else { return false }
        guard let command = SmartComfort.setting(id: id, value: value, entities: entities, connected: status.isConnected) else { lastError = "Comfort setting unavailable or outside its current range"; return false }
        comfortPending = true; defer { comfortPending = false }
        let result = await perform(command)
        if result { await refreshComfort() }
        return result
    }
    @discardableResult public func applyComfortProposal(key: String, value: JSONValue) async -> Bool {
        guard !comfortPending else { return false }
        guard let command = smartComfort.proposal(key: key, value: value, entities: entities, connected: status.isConnected) else { lastError = "Suggestion changed or exceeds one step · check the current setting"; return false }
        comfortPending = true; defer { comfortPending = false }
        let result = await perform(command)
        if result { await refreshComfort() }
        return result
    }
    @discardableResult public func advertisedComfortAction(_ key: String, fields: [String: JSONValue], by: String) async -> Bool {
        guard !comfortPending else { return false }
        if key == "dismiss", !smartComfort.plan["proposals"].array.contains(where: { $0["key"] == fields["key"] && $0["value"] == fields["value"] }) { lastError = "Suggestion is no longer available"; return false }
        guard let command = smartComfort.advertisedAction(key, by: by, entities: entities, connected: status.isConnected, fields: fields) else { lastError = "AI action unavailable"; return false }
        comfortPending = true; defer { comfortPending = false }
        let result = await perform(command)
        if result { await refreshComfort() }
        return result
    }

    // MARK: derived

    private func all(_ domain: String) -> [HAEntity] {
        let key = ["light": "lights", "scene": "scenes"][domain]
        if let key, let list = RolesStore.list(key) { return list.compactMap { entities[$0] }.filter { $0.domain == domain && !$0.isUnavailable && !RolesStore.current.roles.hidden.contains($0.entityID) } }
        return entities.values.filter { $0.domain == domain && !$0.isUnavailable && !hidden.contains($0.entityID) && !RolesStore.current.roles.hidden.contains($0.entityID) && registry.platform($0.entityID) != "flightday" }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static let switchNoise = try! Regex("_(led|auto_off_enabled|auto_update_enabled|child_lock|crossfade|loudness|night_sound|speech_enhancement|surround_enabled|surround_music_full_volume|subwoofer_enabled|touch_controls|status_light|alarm|power_switch|do_not_disturb|shuffle|repeat)(_|$)")

    /// Real lights, plus switches Home Assistant explicitly marks as outlets (lamp plugs). Feature toggles that integrations
    /// expose as switches (TV autoplay, crossfade, anti-theft…) are not lights and stay out.
    public var lights: [HAEntity] {
        if pairedScreen { return PairedScreenLights.read(model: flightDayModel, entities: entities, hidden: Set(RolesStore.current.roles.hidden)) }
        if let list = RolesStore.list("lights") { return list.compactMap { entities[$0] }.filter { !RolesStore.current.roles.hidden.contains($0.entityID) && !$0.isUnavailable } }
        let plugs = all("switch").filter { s in
            s["device_class"].string == "outlet" && s.entityID.firstMatch(of: Self.switchNoise) == nil
        }
        return all("light") + plugs
    }
    public var lightsOn: Int { lights.filter(\.isOn).count }

    static let internalScripts: Set<String> = ["script.comfort_apply", "script.goodnight", "script.launch_alarm", "script.launch_alarm_test", "script.launch_alarm_hold", "script.launch_alarm_scrub", "script.launch_alarm_snooze", "script.sleep_sounds_stop", "script.sleep_sounds_start"]
    /// Scenes, plus scripts that are not part of the Sleep & Wake plumbing.
    public var scenes: [HAEntity] {
        if let list = RolesStore.list("scenes") { return list.compactMap { entities[$0] }.filter { !RolesStore.current.roles.hidden.contains($0.entityID) && !$0.isUnavailable } }
        return all("scene").filter { !RolesStore.current.roles.hidden.contains($0.entityID) } + entities.values.filter { e in
            e.domain == "script" && !hidden.contains(e.entityID) && !RolesStore.current.roles.hidden.contains(e.entityID) && !e.isUnavailable && !Self.internalScripts.contains(e.entityID) && !["sleep_sound", "launch_", "goodnight", "back_to_bed", "comfort_"].contains(where: e.entityID.contains)
        }.sorted { $0.name < $1.name }
    }

    public func scene(named name: String) -> HAEntity? {
        let key = name.lowercased().replacingOccurrences(of: " ", with: "_")
        return scenes.first { $0.entityID.hasSuffix("." + key) } ?? scenes.first { $0.name.localizedCaseInsensitiveContains(name) }
    }

    public var mediaPlayers: [HAEntity] {
        let players = RolesStore.list("speakers").map { ($0 + (RolesStore.list("tvs") ?? [])).compactMap { entities[$0] } } ?? all("media_player")
        return players.filter { !["off", "standby"].contains($0.state) && !RolesStore.current.roles.hidden.contains($0.entityID) }
    }
    public var cameras: [HAEntity] { RolesStore.current.modules.cameras ? RolesStore.current.roles.cameras.compactMap { entities[$0.entity] } : [] }
    public var hasGoodnightScript: Bool { contract == 3 || entities["script.goodnight"] != nil }

    public var nowPlaying: NowPlaying? {
        let players = RolesStore.list("speakers").map { ($0 + (RolesStore.list("tvs") ?? [])).compactMap { entities[$0] } } ?? all("media_player")
        guard let p = players.first(where: { $0.state == "playing" && $0["media_title"].string != nil })
                ?? players.first(where: { $0.state == "playing" })
                ?? players.first(where: { $0.state == "paused" && $0["media_title"].string != nil }) else { return nil }
        return nowPlaying(for: p)
    }

    public func nowPlaying(for p: HAEntity) -> NowPlaying {
        var art: URL?
        if let pic = p["entity_picture"].string, let base = connection?.baseURL {
            art = pic.hasPrefix("http") ? URL(string: pic) : URL(string: base.absoluteString + pic)
        }
        return NowPlaying(id: p.entityID, room: ParityRules.roomName(p.name), title: p["media_title"].string ?? p["app_name"].string ?? p.state.capitalized,
                          artist: p["media_artist"].string ?? p["media_series_title"].string ?? p["app_name"].string ?? "",
                          app: p["app_name"].string ?? p["source"].string ?? "", artURL: art, isPlaying: p.state == "playing",
                          volume: p["volume_level"].double)
    }

    public var weather: Weather? {
        status.isConnected ? HouseWeather.select(entities: entities, supplement: nil, forecasts: forecasts) : nil
    }

    /// One day of the weekly wake schedule.
    public struct WakeDay: Identifiable, Sendable, Equatable {
        public var id: Int          // Calendar weekday, 1 = Sunday
        public var name: String
        public var hour: Int
        public var minute: Int
        public var enabled: Bool
        public var timeText: String { ClockPreferences.parts(hour: hour, minute: minute).text }
    }

    /// The weekly schedule (`input_datetime.launch_time_<weekday>` + `input_boolean.launch_alarm_<weekday>`), Monday first.
    public var week: [WakeDay] {
        guard status.isConnected || scheduleIsRemembered else { return [] }
        let days: [WakeDay] = HAClient.weekdays.enumerated().compactMap { i, name in
            guard let t = helper("input_datetime.launch_time_\(name)")?.state else { return nil }
            let p = t.split(separator: ":").compactMap { Int($0) }
            guard p.count >= 2 else { return nil }
            return WakeDay(id: i + 1, name: name, hour: p[0], minute: p[1], enabled: helper("input_boolean.launch_alarm_\(name)")?.isOn ?? false)
        }
        return Array(days.dropFirst()) + days.prefix(1)
    }

    /// Launch alarm: the next ring from Home Assistant's weekly schedule when connected, otherwise the device-local value.
    public var alarm: AlarmState {
        guard status.isConnected || scheduleIsRemembered else { return localAlarm }
        return WakeSchedule.next(entities: status.isConnected ? entities : remembered, fallback: localAlarm)
    }
    public var alarmMaxVolume: Double? { (helper("input_number.alarm_max_volume")?.state).flatMap { Double($0) } }
    public var alarmMaxVolumeRange: ClosedRange<Double> {
        let e = entities["input_number.alarm_max_volume"]
        return (e?["min"].double ?? 0)...(e?["max"].double ?? 100)
    }
    @discardableResult public func setAlarmMaxVolume(_ v: Double) async -> Bool {
        optimistic("input_number.alarm_max_volume", state: String(v))
        return await run { try await $0.setAlarmMaxVolume(v) }
    }
    public var sleepVolume: Double? { (helper("input_number.sleep_volume")?.state).flatMap { Double($0) } }
    public var sleepMode: Bool { entities["input_boolean.sleep_mode"]?.isOn ?? false }
    public var launchInProgress: Bool { entities["input_boolean.launch_in_progress"]?.isOn ?? false }
    public var sleepSound: String? { helper("input_select.sleep_sound")?.state }
    public var briefingDuration: BriefingDuration { BriefingDuration(rawValue: helper("input_select.briefing_hours")?.state ?? "2") ?? .two }
    public func briefingWake(fallback: Date) -> Date {
        let launch = alarmContext?.launchAt ?? entities["input_datetime.launch_at"]?.helperDate ?? fallback
        if alarmIsUp, let up = entities["input_datetime.launch_up_at"]?.helperDate,
           Calendar.current.isDate(up, inSameDayAs: launch) { return min(launch, up) }
        return launch
    }
    public func dismissBriefing(wake: Date) { SharedContainer.save(wake, key: "briefing.dismissed.wake.v1") }
    public func briefingWasDismissed(wake: Date) -> Bool {
        guard let dismissed = SharedContainer.load(Date.self, key: "briefing.dismissed.wake.v1") else { return false }
        return abs(dismissed.timeIntervalSince(wake)) < 1
    }
    @discardableResult public func setBriefingDuration(_ duration: BriefingDuration) async -> Bool {
        await run { try await $0.call("input_select", "select_option", entity: "input_select.briefing_hours", data: ["option": .string(duration.rawValue)]) }
    }
    @discardableResult public func perform(_ command: HAServiceCall, personTap: Bool = false) async -> Bool {
        await run { client in
            if personTap { try await client.personControl(command) }
            else { try await client.call(command.domain, command.service, entity: command.entity, data: command.data) }
        }
    }
    /// Schedule writes never mutate displayed values; HA's state stream is authoritative.
    @discardableResult public func saveComfort(_ command: HAServiceCall) async -> Bool {
        guard status.isConnected, ComfortSchedule.validate(command, entities: entities) else { lastError = "Comfort setting unavailable or changed · check its current range"; return false }
        return await perform(ScheduleWrite(domain: command.domain, service: command.service, entities: [command.entity], data: command.data))
    }
    @discardableResult public func perform(_ command: ScheduleWrite) async -> Bool {
        guard status.isConnected else { lastError = "Home Assistant is offline"; return false }
        guard await run({ try await $0.call(command.domain, command.service, entities: command.entities, data: command.data) }) else { return false }
        for _ in 0..<40 {
            guard status.isConnected, !Task.isCancelled else { lastError = "Connection lost · check the house before retrying"; return false }
            if command.isConfirmed(by: entities) { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        lastError = "The house has not confirmed this change yet · check before retrying"
        return false
    }
    public var scheduleDays: [ScheduleDay] { SleepSchedule.read(entities, connected: status.isConnected) }
    public func bedtimeSummary(wake: Date? = nil) -> String? {
        guard let wake = wake ?? tomorrowAlarm.date else { return nil }
        let name = HAClient.weekdays[ClockPreferences.shared.calendar.component(.weekday, from: wake) - 1]
        guard let time = entities["input_datetime.bedtime_\(name)"].flatMap({ ScheduleTime($0.state) }) else { return nil }
        return "Bedtime \(time.label) · \(SleepSchedule.opportunity(wake: wake, bedtime: time)) until launch"
    }
    public var favoriteSensor: HAEntity? {
        guard let speaker = RolesStore.current.roles.sleep_speaker else { return nil }
        return entities.values.sorted { $0.entityID < $1.entityID }.first { $0.domain == "sensor" && registry.platform($0.entityID) == "sonos" && (registry.sameDevice($0.entityID, speaker) || registry.device(of: $0.entityID) == nil) && $0.name.localizedCaseInsensitiveContains("favorite") }
    }
    @discardableResult public func sleepSpeaker(_ service: String, data: [String: JSONValue] = [:]) async -> Bool {
        guard let id = RolesStore.current.roles.sleep_speaker else { lastError = "No bedroom speaker chosen · volume control off"; return false }
        return await media(id, service, data: data)
    }
    public var sonosVolume: Double? {
        guard status.isConnected, let sonos = entities[role: RolesStore.current.roles.sleep_speaker], !sonos.isUnavailable,
              let volume = sonos["volume_level"].double, volume.isFinite, (0...1).contains(volume) else { return nil }
        return volume * 100
    }
    public var sonosVolumeLabel: String { sonosVolume.map { "\(Int($0.rounded()))%" } ?? "Unavailable" }
    public var canBackToBed: Bool {
        status.isConnected && entities["input_boolean.back_to_bed"]?.isOn != true
            && WakeMorning.canReturnToBed(state: entities["input_select.launch_state"]?.state,
                                         upAt: entities["input_datetime.launch_up_at"]?.helperDate)
    }
    public var alarmIsUp: Bool { entities["input_select.launch_state"]?.state == "up" || wallEvent?.action == .up }
    public var snoozeLabel: String {
        let minutes = Double(entities["input_number.snooze_minutes"]?.state ?? "10") ?? 10
        let fitted = alarmContext?.deadline.map { min(minutes, max(0, $0.timeIntervalSinceNow / 60 - 1)) } ?? minutes
        return "Snooze \(Int(fitted.rounded(.down))) min"
    }
    public func sleepApplies(to screenID: String) -> Bool {
        sleepMode && (entities["input_select.sleep_scope"]?.state != "bedroom" || RolesStore.current.isBedroomScreen(screenID))
    }
    public func crew(for day: String) -> WakeCrew {
        WakeCrew(rawValue: entities["input_select.launch_crew_\(day)"]?.state ?? WakeCrew.everyone.rawValue) ?? .everyone
    }
    public func upBy(for day: String) -> String {
        let value = entities["input_datetime.up_by_\(day)"]?.state ?? "00:00:00"
        return value == "00:00:00" ? "Not set" : ClockPreferences.helperTime(value)
    }
    public func recoveredWakeEvent() -> WallEvent? {
        guard var event = WakeRecovery.event(entities: entities, screenID: wakeScreenID) else { return nil }
        if event.action == .up, let launch = event.launchAt {
            let up = entities["input_datetime.launch_up_at"]?.helperDate
            let wake = up.flatMap { Calendar.current.isDate($0, inSameDayAs: launch) ? min(launch, $0) : nil } ?? launch
            event.launchAt = wake
            if briefingWasDismissed(wake: wake) || briefingDuration.end(wake: wake) <= .now { return nil }
        }
        return event
    }
    public func refreshMornings() async {
        guard let client, status.isConnected else { return }
        historyGeneration += 1
        let generation = historyGeneration, origin = connection
        do {
            if contract == 3, !DemoHouse.enabled {
                let rows = try await haCommand(client.connection, ["type": "flightday/history/mornings", "days": 7]).array
                guard historyGeneration == generation, connection == origin, status.isConnected else { return }
                mornings = rows.compactMap { row in
                    return WakeMorning(flightDay: row, model: flightDayModel)
                }
                goodnights = []; morningHistoryUnavailable = false
                return
            }
            let rows = try await client.sleepScheduleHistory()
            guard historyGeneration == generation, connection == origin, status.isConnected else { return }
            mornings = WakeMorning.history(rows.filter { $0["entity_id"].string == "input_text.launch_last" }, current: entities["input_text.launch_last"]?.state)
            goodnights = GoodnightHistory.records(rows: rows, current: entities, mornings: mornings)
            morningHistoryUnavailable = false
        } catch {
            guard historyGeneration == generation, connection == origin, status.isConnected else { return }
            mornings = WakeMorning.history([], current: entities["input_text.launch_last"]?.state)
            goodnights = []
            morningHistoryUnavailable = true
        }
    }
    @discardableResult public func setCrew(_ crew: WakeCrew, day: String) async -> Bool {
        await run { try await $0.call("input_select", "select_option", entity: "input_select.launch_crew_\(day)", data: ["option": .string(crew.rawValue)]) }
    }
    @discardableResult public func shiftUpBy(_ day: WakeDay, minutes: Int?) async -> Bool {
        let existing = entities["input_datetime.up_by_\(day.name)"]?.state.split(separator: ":").compactMap { Int($0) } ?? []
        let start = existing.count >= 2 && existing[0] + existing[1] > 0 ? existing[0] * 60 + existing[1] : day.hour * 60 + day.minute
        let total = minutes.map { min(1439, max(1, start + $0)) } ?? 0
        let time = String(format: "%02d:%02d:00", total / 60, total % 60)
        return await run { try await $0.call("input_datetime", "set_datetime", entity: "input_datetime.up_by_\(day.name)", data: ["time": .string(time)]) }
    }
    @discardableResult public func setWakeNumber(_ id: String, value: Double) async -> Bool {
        guard ["snooze_minutes", "snooze_window", "launch_ready_lead"].contains(id),
              let entity = entities["input_number.\(id)"], let minimum = entity["min"].double, let maximum = entity["max"].double else { return false }
        let bounded = min(maximum, max(minimum, value))
        return await run { try await $0.call("input_number", "set_value", entity: "input_number.\(id)", data: ["value": .number(bounded)]) }
    }
    @discardableResult public func setSonosVolume(_ value: Double) async -> Bool {
        guard sonosVolume != nil else { return false }
        return await sleepSpeaker("volume_set", data: ["volume_level": .number(min(100, max(0, value)) / 100)])
    }

    // MARK: actions

    private func run(_ work: @escaping @Sendable (HAClient) async throws -> Void) async -> Bool {
        guard let client else { lastError = HAError.notConfigured.localizedDescription; return false }
        let origin = connection
        do { try await work(client); guard connection == origin else { return false }; lastError = nil; return true }
        catch {
            guard connection == origin else { return false }
            if !recordScreenFailure(error) { lastError = error.localizedDescription }
            return false
        }
    }

    private func optimistic(_ id: String, state: String) {
        if var e = entities[id] { e.state = state; entities[id] = e }
    }

    @discardableResult public func toggle(_ e: HAEntity) async -> Bool {
        guard canControl(e.entityID) else { lastError = controlExplanation(e.entityID); return false }
        if !e.isOn, let command = HouseCommand.warmLight(e) { return await perform(command) }
        optimistic(e.entityID, state: e.isOn ? "off" : "on")
        let on = !e.isOn, id = e.entityID
        return await controlled(id) { try await $0.call("homeassistant", on ? "turn_on" : "turn_off", entity: id) }
    }

    @discardableResult public func setAllLights(on: Bool) async -> Bool {
        let controllableLights = lights.filter { canControl($0.entityID) }
        guard !controllableLights.isEmpty else { return false }
        if on {
            let commands = controllableLights.map { entity in
                HouseCommand.warmLight(entity) ?? HAServiceCall(domain: "homeassistant", service: "turn_on", entity: entity.entityID, data: [:])
            }
            guard !commands.isEmpty else { return false }
            return await run { client in
                for command in commands { try await client.call(command.domain, command.service, entity: command.entity, data: command.data) }
            }
        }
        let ids = controllableLights.map(\.entityID)
        guard !ids.isEmpty else { return false }
        ids.forEach { optimistic($0, state: on ? "on" : "off") }
        return await run { try await $0.call("homeassistant", on ? "turn_on" : "turn_off", entities: ids) }
    }

    @discardableResult public func setBrightness(_ e: HAEntity, percent: Int) async -> Bool {
        guard canControl(e.entityID) else { lastError = controlExplanation(e.entityID); return false }
        guard let command = HouseCommand.warmLight(e, brightness: percent) else { return false }
        return await perform(command)
    }

    public func canControl(_ id: String) -> Bool {
        FlightDayModel(flightDayModel).canControlEntity(id, pairedScreen: pairedScreen)
    }
    public func controlExplanation(_ id: String) -> String {
        FlightDayModel(flightDayModel).controlExplanation(id)
    }
    public func canActivate(_ scene: HAEntity) -> Bool {
        guard pairedScreen else { return true }
        return scene.domain == "scene" && flightDayModel["lists"]["scenes"].array.compactMap(\.string).contains(scene.entityID) && canControl(scene.entityID)
    }
    @discardableResult public func activate(_ scene: HAEntity) async -> Bool {
        guard canActivate(scene) else { lastError = controlExplanation(scene.entityID); return false }
        return await controlled(scene.entityID) { try await $0.call(scene.domain, "turn_on", entity: scene.entityID) }
    }
    private func controlled(_ id: String, work: @escaping @Sendable (HAClient) async throws -> Void) async -> Bool {
        guard canControl(id) else { lastError = controlExplanation(id); return false }
        // run surfaces policy_denied. Fresh model hints, rather than a refusal cache, drive the next render.
        return await run(work)
    }

    @discardableResult public func media(_ id: String, _ service: String, data: [String: JSONValue] = [:]) async -> Bool {
        await controlled(id) { try await $0.call("media_player", service, entity: id, data: data) }
    }

    @discardableResult public func script(_ name: String) async -> Bool {
        await run { try await $0.call("script", "turn_on", entity: "script.\(name)") }
    }

    @discardableResult public func runGoodnight(_ snapshot: GoodnightSnapshot, draft: GoodnightDraft) async -> Bool {
        guard snapshot.connected, let client else { return false }
        let origin = connection
        do {
            try await client.applyGoodnight(snapshot, draft: draft)
            guard connection == origin else { return false }
            lastError = nil; return true
        } catch {
            guard connection == origin else { return false }
            lastError = GoodnightCopy.text("refused"); return false
        }
    }

    /// Goodnight: stores the wake time, then runs `script.goodnight` (lights off, TVs off, sleep sounds — defined in HA).
    @discardableResult public func goodnight(hour: Int, minute: Int, alarm: Bool, sound: String?, sleepTimer: Int?, volume: Double? = nil) async -> Bool {
        localAlarm = AlarmState(hour: hour, minute: minute, enabled: alarm)
        let wake = DateComponents(hour: hour, minute: minute)
        return await run { try await $0.goodnight(wakeTime: wake, alarm: alarm, sound: sound, sleepTimer: sleepTimer, volume: volume) }
    }

    /// Moves one weekday's wake time by `minutes`.
    @discardableResult public func shiftWeekday(_ day: WakeDay, minutes: Int) async -> Bool {
        let total = ((day.hour * 60 + day.minute + minutes) % 1440 + 1440) % 1440
        optimistic("input_datetime.launch_time_\(day.name)", state: String(format: "%02d:%02d:00", total / 60, total % 60))
        let name = day.name
        return await run { try await $0.setWeekdayTime(name, hour: total / 60, minute: total % 60) }
    }

    @discardableResult public func setSleepSound(_ sound: String?, volume: Double?) async -> Bool {
        if let sound { optimistic("input_select.sleep_sound", state: sound) }
        if let volume { optimistic("input_number.sleep_volume", state: String(volume)) }
        return await run { try await $0.setSleepSound(sound, volume: volume) }
    }

    /// Ends sleep mode on every screen.
    @discardableResult public func wake() async -> Bool {
        optimistic("input_boolean.sleep_mode", state: "off")
        wallEvent = WallEvent(.wake)
        return await run { try await $0.wake() }
    }

    /// How this device signs its alarm controls (`by`, kept in the house's record of the morning; 25 characters at most).
    public static let controlLabel: String = {
        #if os(tvOS)
        "apple-tv"
        #elseif os(watchOS)
        "apple-watch"
        #elseif os(macOS)
        "mac"
        #else
        "iphone-ipad"
        #endif
    }()

    /// Scrub: this screen stops the alarm at once (even when the house cannot be reached), then the house is told.
    @discardableResult public func scrubAlarm() async -> Bool {
        wallEvent = WallEvent(.scrub)
        guard client != nil else { return true }
        return await run { try await $0.scrubAlarm(by: Self.controlLabel) }
    }

    /// Snooze ten minutes, then a one-minute countdown. This screen shows "Snoozed" at once; the house's script drives the
    /// countdown, and a screen that never hears it runs the countdown itself.
    @discardableResult public func snoozeAlarm() async -> Bool {
        let until = Date.now.addingTimeInterval(WallEvent.snoozeLength)
        guard client != nil else { wallEvent = WallEvent(.snooze(until: until)); return true }
        return await run { try await $0.snoozeAlarm(until: until, by: Self.controlLabel) }
    }

    @discardableResult public func advanceAlarm(launchNow: Bool = false) async -> Bool {
        guard client != nil else {
            guard let current = alarmContext?.launchAt ?? { if case .launchSequence(let at) = wallEvent?.action { return at }; return nil }(), current > .now else { return false }
            let at = WakeCommand.advancedTime(from: current, now: .now, launchNow: launchNow)
            var event = WallEvent(.launchSequence(at: at))
            event.launchAt = at; event.advanced = true
            wallEvent = event
            return true
        }
        return await run { try await $0.wakeCommand(launchNow ? .launchNow : .advance, by: Self.controlLabel) }
    }

    @discardableResult public func backToBed() async -> Bool {
        guard canBackToBed else { return false }
        return await run { try await $0.wakeCommand(.backToBed, by: Self.controlLabel) }
    }

    /// I'm up / Dismiss after the alarm: `script.launch_alarm_up` while the house is in an alarm, else the plain wake.
    @discardableResult public func alarmUp() async -> Bool {
        optimistic("input_boolean.sleep_mode", state: "off")
        wallEvent = WallEvent(.up)
        guard client != nil else { return true }
        return await run { try await $0.alarmUp(by: Self.controlLabel) }
    }

    /// Whether the house still allows a Snooze (wake v2 sends `can_snooze` with every alarm event). Unknown = allowed.
    public var canSnooze: Bool { wallEvent?.canSnooze ?? alarmContext?.canSnooze ?? true }

    @discardableResult public func setAlarm(hour: Int, minute: Int, enabled: Bool) async -> Bool {
        localAlarm = AlarmState(hour: hour, minute: minute, enabled: enabled)
        guard client != nil else { return true }   // device-local alarm still applies
        let t = DateComponents(hour: hour, minute: minute)
        return await run { try await $0.setLaunchAlarm(time: t, enabled: enabled) }
    }
}

// MARK: - App model

@MainActor @Observable
public final class AppModel {
    public static let shared = AppModel()
    public var onDemoChanged: (() -> Void)?
    public private(set) var isDemo = DemoHouse.enabled
    public func setDemo(_ enabled: Bool, selection: DemoHouse.Selection? = nil) {
        let agendaHandler = agenda.onEventsChanged
        home.stop(); space.stop(); agenda.stop(); backgrounds.stop()
        hubTask?.cancel(); loops.forEach { $0.cancel() }; loops = []
        DemoHouse.select(enabled ? selection ?? DemoHouse.Selection() : nil)
        isDemo = enabled
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
        config = ConnectionConfig.load()
        Hub.configure(config.wallhubURL)
        weatherSupplement = nil; rainNowcast = nil; alerts = []; dueNext = []; usage = nil; limits = []; builds = []
        home = HomeStore(); space = SpaceStore(); agenda = AgendaStore()
        agenda.onEventsChanged = agendaHandler
        activity = nil; headlines = []; objects = []; nextPass = nil; aiBrief = nil; aiNews = []; sharedSleep = []
        screen = ScreenPrefs.load(); sleepPrefs = SleepPrefs.load(); screens = [ScreenPrefs.deviceID: screen]
        backgrounds.shared = nil; backgrounds.apod = nil
        started = false; start()
        onDemoChanged?()
        Task { await agenda.refresh(); await refreshWeather(); await refreshRain(); await refreshHub(); await space.refreshAll() }
    }
    public var comfortScreenNight = false

    public private(set) var space = SpaceStore()
    public private(set) var home = HomeStore()
    public private(set) var agenda = AgendaStore()
    public let goNoGoFeed = GoNoGoFeed()
    public let backgrounds = BackgroundEngine()

    public private(set) var config: ConnectionConfig
    public var themeID: String {
        get { screen.theme }
        set { screen.theme = newValue; syncBackgroundContext() }
    }
    private var weatherSupplement: Weather?
    public private(set) var weatherClock = DisplayClock.now
    public var weather: Weather? {
        if DemoHouse.enabled { return try? DemoWeather.current() }
        return home.status.isConnected ? HouseWeather.select(entities: home.entities, supplement: weatherSupplement, forecasts: home.forecasts, now: weatherClock) : weatherSupplement
    }
    public private(set) var usage: UsageReport?
    public private(set) var builds: [HubBuild] = []
    public private(set) var buildsAvailable = false
    public private(set) var usageError: String?
    public private(set) var wallhub: WallhubStatus = .notConfigured
    /// Subscription plan limits from wallhub (providers it cannot measure are already removed).
    public private(set) var limits: [Hub.PlanLimit] = Hub.cachedLimits()
    public private(set) var limitsAt: Date?
    /// Active severe-weather alerts for home.
    public private(set) var alerts: [WeatherAlert] = []
    /// Due items from a school calendar in Home Assistant or configured to-do sources.
    public private(set) var dueNext: [AgendaEvent] = []
    /// When `dueNext` was last read from the calendar (nil until the first answer; restored from the last run at launch).
    public private(set) var dueLoadedAt: Date?
    private var dueFailed = false

    public enum DueState: Sendable, Equatable {
        /// No configured due source in this house (or no house at all): nothing to show.
        case hidden
        /// The house is connecting or the calendar has not answered yet: show a skeleton, never an empty gap.
        case loading
        case loaded
        /// The calendar exists but the last read failed and there is no earlier list to fall back on.
        case failed
    }

    /// What the Due next tile should draw right now.
    public var dueState: DueState {
        // OW_DUE=loading|failed (captures only) shows that state without waiting for it to happen.
        if let forced = ProcessInfo.processInfo.environment["OW_DUE"] { return forced == "failed" ? .failed : .loading }
        if dueLoadedAt != nil { return .loaded }
        switch home.status {
        case .notConfigured, .unauthorized: return .hidden
        case .connecting: return .loading
        case .unreachable: return .failed
        case .connected:
            if RolesStore.current.roles.due.isEmpty { return .hidden }
            return dueFailed ? .failed : .loading
        }
    }

    /// The list is older than 20 minutes (the house has been unreachable): dim it and say when it is from.
    public var dueIsStale: Bool { dueLoadedAt.map { Date.now.timeIntervalSince($0) > 20 * 60 } ?? false }

    private struct DueCache: Codable { var at: Date; var items: [AgendaEvent] }
    /// This device's sleep-log choices (who, whether Health is read, whether the summary is shared).
    public var sleepPrefs: SleepPrefs { didSet { if sleepPrefs != oldValue { sleepPrefs.save(); Task { await syncSleepSharing() } } } }
    /// This person's own summary (from Health on their iPhone, or from Goodnight / wake times).
    public private(set) var mySleep: SleepSummary?
    /// Everyone who chose to share with the house, from wallhub.
    public private(set) var sharedSleep: [SleepSummary] = []
    /// Whether the last attempt to share reached wallhub (nil = not sharing).
    public private(set) var sleepShared: Bool?
    /// Supplied by the iPhone app: reads Health and returns summarised nights, or nil when Health is off or empty.
    public var healthSleep: (() async -> (source: String, nights: [SleepNight])?)?

    /// Own summary first, then the other people who share.
    public var sleepPeople: [SleepSummary] {
        var out = mySleep.map { [$0] } ?? []
        out += sharedSleep.filter { $0.id != sleepPrefs.personID }
        return out
    }

    /// Rebuilds this person's summary — Health when it is switched on and has data, otherwise Goodnight / wake times from
    /// Home Assistant — then shares it if (and only if) sharing is on.
    public func refreshSleep() async {
        var result: (source: String, nights: [SleepNight])?
        if sleepPrefs.useHealth, let read = healthSleep { result = await read() }
        if result == nil || result?.nights.isEmpty == true, let client = home.client, let nights = try? await client.sleepModeNights(), !nights.isEmpty {
            result = ("home-assistant", nights)
        }
        if let result, !result.nights.isEmpty {
            mySleep = SleepSummary.make(id: sleepPrefs.personID, name: sleepPrefs.name.isEmpty ? "Me" : sleepPrefs.name, source: result.source, nights: result.nights)
        } else {
            mySleep = nil
        }
        sharedSleep = await Hub.sleep(token: config.wallhubToken)
        await syncSleepSharing()
    }

    private func syncSleepSharing() async {
        guard Hub.base != nil else { sleepShared = nil; return }
        let key = "sleep.onHub"
        if sleepPrefs.share, let mine = mySleep {
            let ok = await Hub.shareSleep(mine, personID: sleepPrefs.personID, token: config.wallhubToken)
            sleepShared = ok
            if ok { SharedContainer.defaults.set(true, forKey: key) }
        } else {
            // Sharing is off (or there is nothing to share): withdraw anything this phone sent earlier.
            if !sleepPrefs.share, SharedContainer.defaults.bool(forKey: key),
               await Hub.shareSleep(nil, personID: sleepPrefs.personID, token: config.wallhubToken) {
                SharedContainer.defaults.set(false, forKey: key)
            }
            sleepShared = nil
        }
    }

    /// General-news headlines from wallhub (empty without it).
    public private(set) var headlines: [NewsArticle] = []
    /// The next ISS pass over home, from wallhub.
    public private(set) var nextPass: Hub.Pass?

    /// "Look up!": the station is on a naked-eye pass over home right now. Direction and height are worked out here from
    /// the live ISS position and the home location; the pass window and its visibility come from wallhub.
    public var lookUp: LookUp? {
        let test = ProcessInfo.processInfo.environment["OW_LOOKUP"] == "1"
        guard let home = homeLocation, let iss = space.iss else { return nil }
        let (az, el) = Geo.lookAngles(from: home, latitude: iss.latitude, longitude: iss.longitude, altitudeKm: iss.altitudeKm)
        if let p = nextPass, p.visible, p.rise <= .now, let set = p.set, set > .now, el > 0 {
            return LookUp(azimuth: az, elevation: el, rising: p.culmination.map { $0 > .now } ?? false, until: set, test: false)
        }
        return test ? LookUp(azimuth: az, elevation: el, rising: true, until: Date.now.addingTimeInterval(180), test: true) : nil
    }
    /// The daily AI brief and AI news from wallhub (nil / empty when missing or stale).
    public private(set) var aiBrief: Hub.AIBrief?
    public private(set) var aiNews: [NewsArticle] = []
    /// T3 agent activity across machines, from wallhub.
    public private(set) var activity: Hub.Activity?
    /// Other tracked spacecraft (Hubble, Tiangong, visiting vehicles), from wallhub.
    public private(set) var objects: [Hub.OrbitObject] = []
    /// Home position read from Home Assistant's own configuration (SPEC v1.7 — never hardcoded).
    public private(set) var haHome: GeoPoint?
    /// Settings override first, then Home Assistant.
    public var homeLocation: GeoPoint? { config.home ?? haHome }
    public func visibility(of launch: Launch) -> HomeVisibility? { HomeVisibility.assess(launch, home: homeLocation) }
    /// How this screen is set up (name, areas, Home tiles, night look). Saved on the device; synced through wallhub once it stores screens.
    public var screen: ScreenPrefs {
        didSet {
            guard screen != oldValue else { return }
            screen.save()
            home.wakeScreenID = screen.wakeScreenID
            screens[ScreenPrefs.deviceID] = screen
            if !applyingRemote { let diff = screen.changes(from: oldValue); Task { await patchScreen(ScreenPrefs.deviceID, diff) } }
        }
    }
    /// The alarm's volume ceiling as mirrored by wallhub (Home Assistant's `input_number.alarm_max_volume` is the truth).
    public private(set) var hubAlarmMaxVolume: Int?
    /// Every screen wallhub knows about, keyed by device id (this device is always present).
    public private(set) var screens: [String: ScreenPrefs] = [:]
    /// Whether wallhub can store per-screen settings yet (its prefs document carries a `screens` section).
    public private(set) var hubStoresScreens = false

    /// Called when the morning briefing comes on screen (the iPhone starts its briefing Live Activity from this).
    public var onBriefing: ((Date) -> Void)?
    public var onBriefingEnd: (() -> Void)?
    public var rainProvider: any RainNowcastProviding = HouseRainNowcast()
    public private(set) var rainNowcast: RainNowcast?
    private var rainCheckedAt: Date?
    private var rainLoading = false
    private var rainGeneration = 0
    public var briefingWeatherLines: [BriefingWeather.Clause] {
        guard var facts = weather?.briefingWeather else { return [] }
        if !isDemo, let point = homeLocation {
            facts = BriefingWeather.remember(facts, key: "briefing-weather-high:\(point.latitude):\(point.longitude):\(facts.source)", now: weatherClock)
        }
        return BriefingWeather.phrases(facts, unit: weather?.unit ?? "°F", now: weatherClock)
    }
    public var showsRainNowcast: Bool {
        rainHint != nil
    }
    public var rainAttribution: URL? {
        guard rainHint != nil, rainNowcast?.usable(now: weatherClock) == true else { return nil }
        return rainNowcast?.attributionURL
    }
    public var appleWeatherAttribution: URL? {
        if DemoHouse.enabled { return nil }
        if weather?.usesAppleWeather == true || briefingWeatherLines.contains(where: { $0.source == "Apple Weather" }) { return rainAttribution ?? HouseWeather.appleAttributionURL }
        return rainAttribution
    }
    public var appleWeatherAttributionLabel: String {
        weather?.usesAppleWeather == true ? (rainAttribution != nil ? "Forecast & next-hour rain" : "Forecast") : "Next-hour rain"
    }
    private var rainAllowed: Bool {
        guard let zone = home.entities["zone.home"], let latitude = zone["latitude"].double, let longitude = zone["longitude"].double,
              latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude) else { return false }
        return RainNowcast.canShow(bedroom: RolesStore.current.isBedroomScreen(screen.wakeScreenID), sleeping: home.sleepMode,
                           now: weatherClock, sunrise: weather?.sunrise, sunset: weather?.sunset, calendar: ClockPreferences.shared.calendar)
    }
    public var rainHint: String? {
        guard rainAllowed else { return nil }
        return rainNowcast?.summary(now: weatherClock)
    }

    /// Set when a `omarchywall://configure` link arrives; the UI must confirm before it is saved.
    public var pendingConfig: ConnectionConfig?

    private var started = false
    private var loops: [Task<Void, Never>] = []
    private var hubTask: Task<Void, Never>?

    public init() {
        #if os(iOS)
        DemoHouse.configurePlatform(UIDevice.current.userInterfaceIdiom == .pad ? "ipados" : "ios")
        #endif
        if DemoHouse.enabled { DemoHouse.select(DemoHouse.selection) }
        ConnectionConfig.provisionFromEnvironment()
        let loadedConfig = ConnectionConfig.load()
        config = loadedConfig
        if loadedConfig.haMode != .legacyV2 && !DemoHouse.enabled { Hub.configure("") }
        // Build locally, then assign once: @Observable stored properties can't be mutated before init completes.
        var initialScreen = ScreenPrefs.load()
        if WallpaperFeature.available, SharedContainer.defaults.data(forKey: "screen.prefs") == nil {
            #if os(iOS)
            initialScreen.ambient = UIDevice.current.userInterfaceIdiom == .pad ? "wallpaper" : "still"
            #elseif os(macOS) || os(tvOS)
            initialScreen.ambient = "wallpaper"
            #endif
        }
        if WallpaperFeature.available && DemoHouse.enabled { initialScreen.ambient = "wallpaper"; initialScreen.wallpaper.source = "scenes" }
        #if DEBUG
        // Capture harness only: choose still before the first view can start a wallpaper renderer.
        // Keep the override in memory; release builds and normal Demo launches retain their defaults.
        let captureArguments = ProcessInfo.processInfo.arguments
        if DemoHouse.enabled, ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] == "1",
           let option = captureArguments.firstIndex(of: "-FDCaptureAmbient"), option + 1 < captureArguments.count,
           captureArguments[option + 1] == "still" {
            initialScreen.ambient = "still"
        }
        #endif
        screen = initialScreen
        sleepPrefs = SleepPrefs.load()
        screens[ScreenPrefs.deviceID] = screen
        haHome = SharedContainer.load(GeoPoint.self, key: "home.location.ha")
        restoreHubSnapshot()
    }

    private let houseClientMigration = HouseClientMigration()
    private var houseMigrationOrigin: ConnectionConfig?
    private func runHouseClientMigration() async {
        guard HouseClientMigration.enabled else { return }
        #if os(watchOS)
        return
        #endif
        guard !DemoHouse.enabled else { return }
        if houseMigrationOrigin == nil, !HouseClientMigration.hasJournal {
            houseMigrationOrigin = HouseClientMigration.legacyOrigin(config: config, legacy: Keychain.get("connection.v1"))
        }
        guard houseMigrationOrigin != nil || HouseClientMigration.hasJournal else { return }
        let legacyID = HouseClientMigration.pendingLegacyID ?? ScreenPrefs.deviceID
        let configured = RolesStore.current.screen(legacyID) ?? home.clientInfo?.screenID.flatMap { RolesStore.current.screen($0) }
        #if os(tvOS)
        let pairScreen = true, platform = "tvos", kind = "tv"
        #elseif os(macOS)
        let pairScreen = false, platform = "macos", kind = "computer"
        #elseif os(iOS)
        let pairScreen = false, platform = "ios", kind = UIDevice.current.userInterfaceIdiom == .phone ? "phone" : "tablet"
        #else
        let pairScreen = false, platform = "watchos", kind = "watch"
        #endif
        let value: JSONValue = ["id": configured.map { .string($0.id) } ?? .null,
            "name": .string(configured?.name ?? screen.name), "kind": .string(configured?.kind ?? kind),
            "platform": .string(configured?.platform ?? platform), "area": configured?.area.map(JSONValue.string) ?? .null,
            "control": .string(configured?.control.rawValue ?? "house")]
        let origin = config.ha
        if HouseClientMigration.hasJournal, home.status.isConnected {
            let kind = home.clientInfo?.principal == .screen ? "screen" : home.clientInfo?.principal == .user || config.oauthRefreshToken != nil ? "person" : "legacy"
            houseClientMigration.reportActiveBackend(contract: home.contract, credential: kind)
        }
        _ = await houseClientMigration.attempt(config: config, legacyID: legacyID, screen: value, pairScreen: pairScreen, origin: houseMigrationOrigin,
            safe: { [weak self] in
                guard let self, self.config.ha == origin, self.home.status.isConnected, !self.home.sleepMode,
                      !["countdown", "ringing", "snoozed"].contains(self.home.entities["input_select.launch_state"]?.state ?? "") else { return false }
                #if os(tvOS)
                let hour = Calendar.current.component(.hour, from: .now), minute = Calendar.current.component(.minute, from: .now)
                guard hour >= 6, hour < 21, !(510..<555).contains(hour * 60 + minute) else { return false }
                if let tv = configured?.tv {
                    guard let state = self.home.entities[tv], ["off", "standby"].contains(state.state),
                          let at = state.lastUpdated ?? state.lastChanged, Date.now.timeIntervalSince(at) >= 0,
                          Date.now.timeIntervalSince(at) <= 180, state["media_title"].string == nil else { return false }
                }
                #endif
                return true
            }, rollbackSafe: { [weak self] in self?.config.ha == origin }, acceptPrefs: { [weak self] raw in
                guard let self, let prefs = try? JSONDecoder().decode(ScreenPrefs.self, from: raw.data) else { return }
                self.applyingRemote = true; self.screen = prefs; self.screens[ScreenPrefs.deviceID] = prefs; self.applyingRemote = false
            }, activate: { [weak self] replacement in
                guard let self, self.config.ha == origin else { return }
                self.config = replacement; self.home.start(replacement.ha)
            })
    }

    /// Called after device Keychain replacement; reconnect without a second persistence operation.
    public func adoptPersistedScreenCredential(_ replacement: ConnectionConfig) {
        guard replacement.pairedScreen, replacement.ha != nil, !DemoHouse.enabled else { return }
        config = replacement
        home.start(replacement.ha)
    }

    /// Pause an invalid screen session while setup repairs it. Device preferences and synced credentials remain intact.
    public func suspendPairedScreen() {
        guard home.pairedScreen || config.pairedScreen else { return }
        config = ConnectionConfig(haURL: config.haURL, haToken: "", wallhubURL: "", haMode: .v3, pairedScreen: true)
        Hub.configure(""); haHome = nil
        home.start(nil)
    }

    /// First-run local core. Never saves a connection or replaces a configured installation.
    @discardableResult public func startDeviceCore() -> Bool {
        guard config.ha == nil, Keychain.allowsFirstRun, !DemoHouse.enabled else { return false }
        config = ConnectionConfig(haURL: "", usageURL: "", wallhubURL: "", haMode: .automatic)
        Hub.configure(""); haHome = nil
        UserDefaults.standard.set(true, forKey: LocalProvider.enabledKey)
        home.start(nil)
        if let schedule = OnboardingDeviceSchedule.load() { home.localAlarm = schedule.alarm() }
        // Device-only services; no hub loop, shared sleep, Health sharing or remote preferences.
        agenda.start(home: home)
        space.start()
        return true
    }

    public func start() {
        guard !started else { return }
        started = true
        PerfLog.startMemoryLog { [weak self] in await MainActor.run { self?.backgrounds.current.id ?? "-" } }
        space.start()
        backgrounds.start()
        home.wakeScreenID = screen.wakeScreenID
        home.onClientInfo = { [weak self] info in
            guard let self, !DemoHouse.enabled else { return }
            if info.legacy { self.startWallhub(); return }
            guard info.contract == 3 else { return }
            let origin = self.home.client?.connection
            Task { [weak self] in
                guard let self, let client = self.home.client,
                      let raw = try? await client.screenPrefs(), let prefs = try? JSONDecoder().decode(ScreenPrefs.self, from: raw.data),
                      self.home.client?.connection == origin else { return }
                self.applyingRemote = true; self.screen = prefs; self.applyingRemote = false
            }
        }
        home.onModel = { [weak self] model in
            guard let self else { return }
            self.config.wallhubURL = model["hub"]["url"].string ?? ""
            self.config.wallhubToken = self.home.clientInfo?.principal == .admin ? model["hub"]["token"].string ?? "" : ""
            self.haHome = model["home"]["latitude"].double.flatMap { latitude in model["home"]["longitude"].double.map { GeoPoint(latitude: latitude, longitude: $0) } }
            Hub.configure(self.config.wallhubURL)
            self.startWallhub()
        }
        if houseMigrationOrigin == nil, config.haMode == .legacyV2 { houseMigrationOrigin = config }
        home.start(config.ha)
        agenda.start(home: home)
        loops = [
            Task { [weak self] in while !Task.isCancelled { await self?.runHouseClientMigration(); try? await Task.sleep(for: .seconds(60)) } },
            Task { [weak self] in while !Task.isCancelled { self?.home.refreshClock(); self?.weatherClock = DisplayClock.now; await self?.refreshRain(); try? await Task.sleep(for: .seconds(60)) } },
            Task { [weak self] in while !Task.isCancelled { await self?.refreshWeather(); try? await Task.sleep(for: .seconds(900)) } },
            Task { [weak self] in while !Task.isCancelled { await self?.refreshUsage(); try? await Task.sleep(for: .seconds(120)) } },
            Task { [weak self] in while !Task.isCancelled { self?.syncBackgroundContext(); try? await Task.sleep(for: .seconds(30)) } },
            Task { [weak self] in while !Task.isCancelled { await self?.refreshHub(); try? await Task.sleep(for: .seconds(60)) } },
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                while !Task.isCancelled { await self?.refreshSleep(); try? await Task.sleep(for: .seconds(1800)) }
            },
            Task { [weak self] in
                // Right after Home Assistant connects (checked every second until the first answer), then every five minutes.
                if let self, let c = SharedContainer.load(DueCache.self, key: "due.next.v1"), Date.now.timeIntervalSince(c.at) < 36 * 3600 {
                    self.dueNext = c.items.filter { $0.end > .now }
                    self.dueLoadedAt = c.at
                }
                var fresh = false
                while !Task.isCancelled {
                    let ok = await self?.refreshDue() ?? false
                    if ok { fresh = true }
                    try? await Task.sleep(for: .seconds(ok ? 300 : fresh ? 30 : self?.dueFailed == true ? 10 : 1))
                }
            },
            Task { [weak self] in
                guard let self else { return }
                self.backgrounds.apod = await SpaceAPI.apod(key: self.config.nasaKey)
            },
        ]
        startWallhub()
    }

    /// Saves to the Keychain and reconnects everything that depends on it. Returns false when the Keychain refused.
    @discardableResult
    public func update(config new: ConnectionConfig, onboardingOnlyIfAbsent: Bool = false) -> Bool {
        guard !DemoHouse.enabled, new.haURL != DemoHouse.connection.baseURL.absoluteString else { return false }
        #if os(tvOS)
        let ok = onboardingOnlyIfAbsent ? TelevisionConnectionStore.create(new) : new.save()
        #else
        let ok = onboardingOnlyIfAbsent ? ((try? JSONEncoder().encode(new)).map(Keychain.createFirstConnection) ?? false) : new.save()
        #endif
        guard ok || !onboardingOnlyIfAbsent else { return false }
        config = new
        home.start(new.ha)
        startWallhub()
        Task { await refreshWeather(); await refreshUsage(); await agenda.refresh(); await refreshHub(); await space.refreshAll() }
        return ok
    }

    /// Changes another screen's settings from the control center. Only the changed fields are sent.
    public func update(screenID: String, _ prefs: ScreenPrefs) {
        if screenID == currentScreenID || screenID == ScreenPrefs.deviceID { screen = prefs; return }
        let diff = prefs.changes(from: screens[screenID])
        screens[screenID] = prefs
        Task { await patchScreen(screenID, diff) }
    }

    /// Fetches permitted screen preferences without sending an edit.
    public func readScreenPrefs(_ id: String) async {
        guard home.contract == 3, let client = home.client,
              id == currentScreenID || (RolesStore.current.screen(id) != nil && home.clientInfo?.principal == .admin) else { return }
        let origin = client.connection
        do {
            let value = try await client.screenPrefs(for: id == currentScreenID ? nil : id)
            let prefs = try JSONDecoder().decode(ScreenPrefs.self, from: value.data)
            guard home.client?.connection == origin else { return }
            if id == currentScreenID { applyingRemote = true; screen = prefs; applyingRemote = false }
            else { screens[id] = prefs }
        } catch { lastHubError = error.localizedDescription }
    }

    /// Removes a screen's entry from wallhub (a device that no longer exists).
    public func forget(screenID: String) {
        guard screenID != ScreenPrefs.deviceID else { return }
        screens[screenID] = nil
        Task { await patchHub(["screens": .object([screenID: .null])]) }
    }

    private func patchScreen(_ id: String, _ diff: [String: JSONValue]) async {
        guard !diff.isEmpty else { return }
        if home.contract == 3, let client = home.client {
            let target = id == ScreenPrefs.deviceID || id == home.clientInfo?.screenID ? nil : id
            do {
                let original = try await client.screenPrefs(for: target)
                let merged = Self.mergePrefs(original, patch: .object(diff))
                _ = try await client.screenPrefs(merged, for: target); lastHubError = nil
            } catch { lastHubError = error.localizedDescription }
            return
        }
        guard home.clientInfo?.legacy == true else { return }
        guard hubStoresScreens, !diff.isEmpty else { return }
        // A simulator is not a screen in the house: it never adds or changes its own entry in the shared preferences.
        if id == ScreenPrefs.deviceID, !ScreenPrefs.registersWithHub { return }
        await patchHub(["screens": .object([id: .object(diff)])])
    }

    private static func mergePrefs(_ original: JSONValue, patch: JSONValue) -> JSONValue {
        guard case .object(let fields) = patch else { return patch }
        var result = original.object
        for (key, value) in fields {
            if value.isNull { result[key] = nil }
            else { result[key] = mergePrefs(result[key] ?? .null, patch: value) }
        }
        return .object(result)
    }

    /// RFC 7396 merge patch to wallhub's preferences. Needs the preferences token; without it changes stay on this device.
    @discardableResult
    public func patchHub(_ body: [String: JSONValue]) async -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] == "1" { return false }
        #endif
        guard let hub = WallhubClient(config.wallhubURL, token: config.wallhubToken), !config.wallhubToken.isEmpty else { return false }
        do { try await hub.patch(.object(body)); lastHubError = nil; return true }
        catch { lastHubError = error.localizedDescription; return false }
    }

    public func handle(url: URL) {
        if let c = config.applying(configureURL: url), c != config { pendingConfig = c }
    }

    public func refreshWeather() async {
        if config.home == nil, haHome == nil, let client = home.client, let p = try? await client.homeLocation() {
            haHome = p
            SharedContainer.save(p, key: "home.location.ha")
        }
        if let p = homeLocation { alerts = await SpaceAPI.weatherAlerts(at: p) }
        await refreshDue()
        let supplement: Weather?
        if let location = homeLocation { supplement = try? await SpaceAPI.weather(at: location) }
        else { supplement = nil }
        weatherSupplement = supplement
        await refreshRain()
        syncBackgroundContext()
    }

    public func refreshRain() async {
        let cadence: Double = 300 // Hub every five minutes; provider caches Open-Meteo for fifteen.
        if !rainLoading, rainCheckedAt.map({ Date.now.timeIntervalSince($0) >= cadence }) ?? true,
           let zone = home.entities["zone.home"], let latitude = zone["latitude"].double, let longitude = zone["longitude"].double {
            guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude) else { return }
            rainLoading = true
            defer { rainLoading = false }
            let generation = rainGeneration
            let result = try? await rainProvider.forecast(home: GeoPoint(latitude: latitude, longitude: longitude), now: .now)
            guard generation == rainGeneration else { return } // Stream delivery supersedes this GET, including dry/unavailable.
            rainNowcast = result
            rainCheckedAt = .now
        }
    }

    /// Due items from a school calendar in Home Assistant or configured to-do sources for the next ten days.
    /// Returns true when the calendar answered.
    @discardableResult public func refreshDue() async -> Bool {
        guard let client = home.client, home.status.isConnected else { return false }
        guard !RolesStore.current.roles.due.isEmpty else {
            // The calendar is gone from the house: drop what was remembered instead of showing it forever.
            if dueLoadedAt != nil { dueNext = []; dueLoadedAt = nil; SharedContainer.save(DueCache(at: .distantPast, items: []), key: "due.next.v1") }
            return false
        }
        do {
            var due: [AgendaEvent] = []
            for source in RolesStore.current.roles.due {
                if source.hasPrefix("calendar.") { due += try await client.events(calendar: source, from: Calendar.current.startOfDay(for: .now), to: Date.now.addingTimeInterval(10 * 86400)) }
                else if source.hasPrefix("todo.") { due += try await client.dueItems(source) }
            }
            dueNext = due.filter { $0.end > .now }
            dueLoadedAt = .now
            dueFailed = false
            SharedContainer.save(DueCache(at: .now, items: dueNext), key: "due.next.v1")
            return true
        } catch {
            dueFailed = true
            return false
        }
    }

    public func refreshUsage() async {
        #if FLIGHTDAY_HOUSE

        guard RolesStore.current.modules.builder_desk, !config.usageURL.isEmpty else { usage = nil; usageError = nil; return }
        do { usage = try await SpaceAPI.usage(from: config.usageURL); usageError = nil }
        catch { usageError = error.localizedDescription }
    
    
        #else
        usage = nil; usageError = nil
        #endif
    }

    /// Plan limits, agent activity, tracked objects and the shared background scene — all from wallhub when it is set.
    public func refreshHub() async {
        guard Hub.base != nil else {
            limits = []; activity = nil; objects = []; backgrounds.shared = nil; space.featured = nil; aiBrief = nil; aiNews = []; hubAt = nil
            return
        }
        var reached = false
        if let f = try? await Hub.featured() { space.featured = f; reached = true }
        if RolesStore.current.modules.builder_desk {
            if let l = try? await Hub.limits() { limits = l.visible; limitsAt = l.generatedAt ?? .now; reached = true }
        } else { limits = []; limitsAt = nil; activity = nil; usage = nil; builds = []; buildsAvailable = false }
        // Two calls without an answer: wallhub is down. Stop here instead of waiting out a timeout on every other call.
        hubFailing = !reached
        guard reached else {
            backgrounds.shared = nil; backgrounds.stream = nil
            // What was last read stays on screen, marked "as of". Positions of other spacecraft go out of date in
            // minutes, so those are dropped rather than drawn in the wrong place; a pass that is over is dropped too.
            if let at = hubAt, Date.now.timeIntervalSince(at) > 10 * 60 { objects = [] }
            if let p = nextPass, (p.set ?? p.rise) < .now { nextPass = nil }
            return
        }
        if RolesStore.current.modules.builder_desk {
            if let a = try? await Hub.activity() { activity = a; reached = true }
            if let url = Hub.url("usage"), let report = try? await SpaceAPI.usage(from: url.absoluteString) {
                usage = report; builds = HubBuild.pullRequests(report); buildsAvailable = true
            } else { builds = []; buildsAvailable = false }
        }
        if let o = try? await Hub.objects() { objects = o; reached = true }
        if let both = try? await Hub.sceneAndStream() { backgrounds.shared = both.scene; backgrounds.stream = both.stream; reached = true }
        else { backgrounds.shared = nil; backgrounds.stream = nil }
        if let h = try? await Hub.headlines(), !h.isEmpty { headlines = h }
        if let a = try? await Hub.apod() { backgrounds.apod = a }
        // These three answer "nothing" and "no answer" the same way, so they are only taken while the hub is answering.
        nextPass = await Hub.nextPass()
        aiBrief = await Hub.aiBrief()
        aiNews = await Hub.aiNews()
        hubAt = .now
        SharedContainer.save(HubSnapshot(at: .now, limits: limits, limitsAt: limitsAt, activity: activity, headlines: headlines, nextPass: nextPass,
                                         aiBrief: aiBrief, aiNews: aiNews), key: "hub.snapshot.v1")
    }

    private var hubFailing = false
    /// When wallhub last answered (restored from the previous run at launch).
    public private(set) var hubAt: Date?
    /// wallhub is set up but unreachable (or silent for five minutes): its tiles show their last values, dimmed, with "as of".
    public var hubIsStale: Bool {
        guard Hub.base != nil, let at = hubAt else { return false }
        return hubFailing || wallhub == .unreachable || Date.now.timeIntervalSince(at) > 5 * 60
    }

    private struct HubSnapshot: Codable {
        var at: Date
        var limits: [Hub.PlanLimit]
        var limitsAt: Date?
        var activity: Hub.Activity?
        var headlines: [NewsArticle]
        var nextPass: Hub.Pass?
        var aiBrief: Hub.AIBrief?
        var aiNews: [NewsArticle]
    }

    private func restoreHubSnapshot() {
        guard let s = SharedContainer.load(HubSnapshot.self, key: "hub.snapshot.v1"), Date.now.timeIntervalSince(s.at) < 3 * 86400 else { return }
        hubAt = s.at
        if limits.isEmpty { limits = s.limits }
        limitsAt = s.limitsAt ?? s.at
        activity = s.activity
        headlines = s.headlines
        if let p = s.nextPass, (p.set ?? p.rise) > .now { nextPass = p }
        aiBrief = s.aiBrief
        aiNews = s.aiNews
    }

    public func syncBackgroundContext() {
        let sel = space.selection
        let themeBackdrop = (themeID == "starship" || themeID == "console") ? Backdrop.dawn.id : Backdrop.liftoff.id
        backgrounds.context = BackdropContext(focus: sel.focus, live: sel.live, nextEvent: agenda.next, weather: weather ?? home.weather, themeBackdropID: themeBackdrop)
    }

    // MARK: wallhub (SPEC v1.6 — tracked mission + tiers stored server-side and pushed to every screen)

    private var hubBaseHook: ((LaunchPrefs) -> Void)?
    private var hubHooked = false

    private func startWallhub() {
        hubTask?.cancel()
        guard home.clientInfo?.legacy == true || home.contract == 3 && !home.flightDayModel.isNull || DemoHouse.enabled else { return }
        if !hubHooked { hubBaseHook = space.onPrefsChanged; hubHooked = true }
        guard let hub = WallhubClient(config.wallhubURL, token: config.wallhubToken) else {
            wallhub = .notConfigured
            space.featured = nil
            space.onPrefsChanged = hubBaseHook
            return
        }
        wallhub = .connecting
        space.onPrefsChanged = { [weak self] prefs in
            self?.hubBaseHook?(prefs)
            guard let self, !self.applyingRemote else { return }
            Task { await self.pushPrefs(prefs, hub: hub) }
        }
        hubTask = Task { [weak self] in
            var delay = 2.0
            while !Task.isCancelled {
                do {
                    for try await event in hub.stream() {
                        guard let self else { return }
                        self.wallhub = .connected
                        delay = 2
                        switch event {
                        case .prefs(let doc): self.apply(doc)
                        case .featured(let json):
                            self.space.featured = Hub.parseFeatured(json)
                            NetCache.shared.store(json.data, key: "hub-featured")
                        case .sleep(let json): self.sharedSleep = Hub.parseSleep(json)
                        case .weatherNowcast(let json):
                            self.rainGeneration += 1
                            let generation = self.rainGeneration
                            let rain = try? await self.rainProvider.delivery(json, now: .now)
                            guard generation == self.rainGeneration else { continue }
                            if let rain { self.rainNowcast = rain; self.rainCheckedAt = .now }
                            else { self.rainNowcast = nil; self.rainCheckedAt = nil; await self.refreshRain() }
                        case .resync: if let doc = try? await hub.fetchPrefs() { self.apply(doc) }
                        }
                    }
                } catch {}
                self?.wallhub = .unreachable
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 60)
            }
        }
    }

    private var applyingRemote = false

    /// The hub is the source of truth for the pin and tier order once connected.
    private func apply(_ doc: WallhubClient.Prefs) {
        hubStoresScreens = home.clientInfo?.legacy == true && doc.storesScreens
        hubAlarmMaxVolume = doc.raw["global"]["alarmMaxVolume"].int
        if hubStoresScreens {
            var all = doc.screens
            if var mine = all[ScreenPrefs.deviceID] {
                mine.wakeRoom = screen.wakeRoom
                if mine != screen { applyingRemote = true; screen = mine; applyingRemote = false }
            } else {
                // First contact: introduce this screen so the control center on other devices can find it.
                let intro = screen.changes(from: nil)
                Task { await patchScreen(ScreenPrefs.deviceID, intro) }
            }
            all[ScreenPrefs.deviceID] = screen
            screens = all
        }
        var p = space.prefs
        p.boost = doc.raw["global"]["launchPriorityTweaks"]["boost"].array.compactMap(\.string)
        p.demote = doc.raw["global"]["launchPriorityTweaks"]["demote"].array.compactMap(\.string)
        p.trackedLaunchID = doc.pinnedLaunchID
        if p.trackedLaunchID == nil { p.trackedName = nil }
        if let order = doc.tierOrder { p.order = order }
        p.updatedAt = .now
        guard p.trackedLaunchID != space.prefs.trackedLaunchID || p.order != space.prefs.order || p.boost != space.prefs.boost || p.demote != space.prefs.demote else { return }
        applyingRemote = true
        space.prefs = p
        applyingRemote = false
    }

    /// Sends only what this device is responsible for: the pin, the tier order when the hub uses plain tiers, and the tweaks.
    private func pushPrefs(_ prefs: LaunchPrefs, hub: WallhubClient) async {
        guard let doc = try? await hub.fetchPrefs() else { return }
        var body: [String: JSONValue] = [:]
        if doc.pinnedLaunchID != prefs.trackedLaunchID, prefs.trackedLaunchID != nil || doc.pinnedLaunchID != nil {
            body["pinned_mission_id"] = prefs.trackedLaunchID.map { .string("launch:\($0)") } ?? .null
            body["pin_expires_at"] = .null
        }
        if let current = doc.tierOrder, current != prefs.normalizedOrder {
            body["priorities"] = .array(prefs.normalizedOrder.compactMap { WallhubClient.Prefs.tierNames[$0] }.map(JSONValue.string))
        }
        let boost = doc.raw["global"]["launchPriorityTweaks"]["boost"].array.compactMap(\.string)
        let demote = doc.raw["global"]["launchPriorityTweaks"]["demote"].array.compactMap(\.string)
        if boost != prefs.boost || demote != prefs.demote {
            body["global"] = ["launchPriorityTweaks": ["boost": .array(prefs.boost.map(JSONValue.string)), "demote": .array(prefs.demote.map(JSONValue.string))]]
        }
        guard !body.isEmpty else { return }
        await patchHub(body)
    }
    public private(set) var lastHubError: String?
}

public enum WallhubStatus: Sendable, Equatable { case notConfigured, connecting, connected, unreachable }

/// Client for wallhub (`../omarchy-wall-rust`): `GET/PUT /v1/prefs` (PUT needs the preferences bearer token) and the
/// `/v1/stream` WebSocket, which sends a `snapshot` and then `{topic, data}` updates (`prefs`, `featured`, `resync`, …).
public struct WallhubClient: Sendable {
    let base: URL
    let token: String

    public init?(_ urlString: String, token: String = "") {
        let t = urlString.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !t.isEmpty, let u = URL(string: t), u.scheme?.hasPrefix("http") == true else { return nil }
        base = DemoHouse.enabled ? DemoHouse.connection.baseURL : u
        self.token = DemoHouse.enabled ? "sample" : token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The hub's preferences document. Unknown priority strings and hidden-provider filters are carried through untouched.
    public struct Prefs: Sendable, Equatable {
        public var raw: JSONValue

        public static let tierNames: [ProviderClass: String] = [.spacexNasa: "spacex+nasa", .blueAmazon: "blue-origin+amazon", .otherUSA: "usa", .rest: "others"]

        public var pinnedLaunchID: String? {
            guard let id = raw["pinned_mission_id"].string, id.hasPrefix("launch:") else { return nil }
            return String(id.dropFirst("launch:".count))
        }
        /// Tier order when the hub's priorities are exactly the four tier names; nil when someone set custom keywords there.
        public var tierOrder: [ProviderClass]? {
            let names = raw["priorities"].array.compactMap(\.string)
            let mapped = names.compactMap { n in Self.tierNames.first { $0.value == n }?.key }
            return mapped.count == names.count && Set(mapped).count == ProviderClass.allCases.count ? mapped : nil
        }
        public mutating func setPinned(launchID: String?) {
            var o = raw.object
            let new: JSONValue = launchID.map { .string("launch:\($0)") } ?? .null
            if o["pinned_mission_id"] != new { o["pin_expires_at"] = .null }
            // Leave an event pin made elsewhere alone unless we are pinning a launch.
            if launchID != nil || pinnedLaunchID != nil { o["pinned_mission_id"] = new }
            raw = .object(o)
        }
        /// wallhub stores per-screen settings only once its prefs document has a `screens` object; until then nothing extra is sent
        /// (its schema rejects unknown fields).
        public var storesScreens: Bool { if case .object = raw["screens"] { return true }; return false }
        public var screens: [String: ScreenPrefs] {
            var out: [String: ScreenPrefs] = [:]
            for (id, v) in raw["screens"].object { if let p = try? JSONDecoder().decode(ScreenPrefs.self, from: v.data) { out[id] = p } }
            return out
        }
        public mutating func setTierOrder(_ order: [ProviderClass]) {
            guard tierOrder != nil || raw["priorities"].array.isEmpty else { return }
            var o = raw.object
            o["priorities"] = .array(order.compactMap { Self.tierNames[$0] }.map(JSONValue.string))
            raw = .object(o)
        }
    }

    public enum Event: Sendable {
        case prefs(Prefs)
        case featured(JSONValue)
        /// Shared sleep summaries (sent only to clients that connected with the preferences token).
        case sleep(JSONValue)
        case weatherNowcast(JSONValue)
        case resync
    }

    public func fetchPrefs() async throws -> Prefs {
        if DemoHouse.enabled || base.host == "demo.invalid" { return Prefs(raw: try await DemoHouse.transport.hub("prefs")) }
        let (data, resp) = try await URLSession.shared.data(from: base.appendingPathComponent("v1/prefs"))
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return Prefs(raw: try JSONValue.parse(data))
    }

    /// RFC 7396 merge patch: objects merge, null deletes. The only write the apps use — it never replaces what it did not change.
    public func patch(_ body: JSONValue) async throws {
        if DemoHouse.enabled || base.host == "demo.invalid" { _ = try await DemoHouse.transport.hub("prefs", body: body); return }
        #if DEBUG
        if ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] == "1" { throw HAError.protocolError("Read-only capture") }
        #endif
        var r = URLRequest(url: base.appendingPathComponent("v1/prefs"))
        r.httpMethod = "PATCH"
        r.setValue("application/merge-patch+json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        r.httpBody = body.data
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw HAError.protocolError("wallhub rejected the preferences token") }
        guard (200..<300).contains(code) else {
            let detail = (try? JSONValue.parse(data))?["detail"].string
            throw HAError.protocolError("wallhub answered HTTP \(code)" + (detail.map { ": \($0)" } ?? ""))
        }
    }

    public func put(_ prefs: Prefs) async throws {
        if DemoHouse.enabled || base.host == "demo.invalid" { _ = try await DemoHouse.transport.hub("prefs", body: prefs.raw); return }
        #if DEBUG
        if ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] == "1" { throw HAError.protocolError("Read-only capture") }
        #endif
        var r = URLRequest(url: base.appendingPathComponent("v1/prefs"))
        r.httpMethod = "PUT"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        r.httpBody = prefs.raw.data
        let (_, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw HAError.protocolError("wallhub rejected the preferences token") }
        guard (200..<300).contains(code) else { throw HAError.protocolError("wallhub answered HTTP \(code)") }
    }

    public func stream() -> AsyncThrowingStream<Event, Error> {
        if DemoHouse.enabled || base.host == "demo.invalid" {
            return AsyncThrowingStream { c in
                let task = Task {
                    do { c.yield(.prefs(try await fetchPrefs())); c.yield(.featured(try await DemoHouse.transport.hub("launches/featured"))) } catch { c.finish(throwing: error) }
                }
                c.onTermination = { _ in task.cancel() }
            }
        }
        return AsyncThrowingStream { continuation in
            var comps = URLComponents(url: base.appendingPathComponent("v1/stream"), resolvingAgainstBaseURL: false)!
            comps.scheme = base.scheme == "https" ? "wss" : "ws"
            // Authenticated clients also receive the `sleep` topic.
            var request = URLRequest(url: comps.url!)
            if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            let ws = URLSession.shared.webSocketTask(with: request)
            ws.maximumMessageSize = 16 * 1024 * 1024
            ws.resume()
            let task = Task {
                do {
                    while !Task.isCancelled {
                        let data: Data = switch try await ws.receive() {
                        case .string(let s): Data(s.utf8)
                        case .data(let d): d
                        @unknown default: Data()
                        }
                        guard let msg = try? JSONValue.parse(data) else { continue }
                        switch msg["topic"].string {
                        case "snapshot":
                            continuation.yield(.prefs(Prefs(raw: msg["data"]["prefs"])))
                            continuation.yield(.featured(msg["data"]["featured"]))
                            if !msg["data"]["weather_nowcast"].isNull { continuation.yield(.weatherNowcast(msg["data"]["weather_nowcast"])) }
                            // Present only on sockets opened with the preferences token.
                            if !msg["data"]["sleep"].isNull { continuation.yield(.sleep(msg["data"]["sleep"])) }
                        case "prefs": continuation.yield(.prefs(Prefs(raw: msg["data"])))
                        case "featured": continuation.yield(.featured(msg["data"]))
                        case "sleep": continuation.yield(.sleep(msg["data"]))
                        case "weather_nowcast": continuation.yield(.weatherNowcast(msg["data"]))
                        case "resync": continuation.yield(.resync)
                        default: break
                        }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel(); ws.cancel(with: .goingAway, reason: nil) }
        }
    }
}
