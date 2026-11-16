import Foundation
import Observation

/// Shared setup state; no connection persistence, permission prompts, or household writes on navigation.
@MainActor @Observable public final class FlightDayOnboarding {
    public enum Step: String, CaseIterable, Codable, Sendable { case welcome, find, signIn, integration, screen, integrations, wake, done }
    public enum Device: String, Sendable { case phone, tablet, mac, tv }
    public private(set) var step: Step
    public private(set) var busy = false
    public private(set) var error: String?
    public private(set) var metadata: FlightDayInfo?
    public private(set) var screenRecovery: ScreenRecovery?
    private var connectingPairedScreen = false
    public private(set) var model: JSONValue = .null
    public private(set) var localRoles: Roles?
    public private(set) var suggestions: JSONValue = .null
    public var modules: [String: JSONValue] = [:]
    public var picks: [String: JSONValue] = [:]
    public var changedRoles: Set<String> = []
    public private(set) var entities: [HAEntity] = []
    public private(set) var savedWake = false
    public private(set) var coreOnDevice = false
    public var canEditWake: Bool { coreOnDevice || admin }
    public var wake = [420, 510, 510]
    public var alarms = [true, false, false]
    public var crew = "everyone"
    public var screenName = "Flight Day"
    public var area = ""
    public var night = "dim"
    public var screenAlarm = false
    public var quietPhone = false
    public var quietPerson = ""
    public private(set) var screenID: String?
    public private(set) var elapsed: [String: TimeInterval] = [:]
    public private(set) var entered = Date.now
    private let defaults: UserDefaults
    private let device: Device
    private var client: (any FlightDayClient)?
    private var importingLocalSchedule = false
    public var admin: Bool { metadata?.principal == .admin && metadata?.readOnly == false }
    public var installed: Bool { metadata?.contract == 3 }
    public private(set) var configuringHouse = false
    public var firstHouse: Bool { model["setup_complete"].bool == false }
    public init(device: Device, defaults: UserDefaults = .standard) {
        self.device = device; self.defaults = defaults
        if device == .tv { screenName = "Apple TV" }
        step = defaults.string(forKey: "flightday.onboarding.step").flatMap(Step.init(rawValue:)) ?? .welcome
        restoreDraft()

    }
    public func move(_ next: Step) {
        elapsed[step.rawValue, default: 0] += Date.now.timeIntervalSince(entered)
        entered = .now; step = next; error = nil
        defaults.set(next.rawValue, forKey: "flightday.onboarding.step")
        let draft: JSONValue = ["wake": .array(wake.map { .number(Double($0)) }), "alarms": .array(alarms.map(JSONValue.bool)), "crew": .string(crew), "name": .string(screenName), "area": .string(area), "night": .string(night), "screenAlarm": .bool(screenAlarm), "quietPhone": .bool(quietPhone), "coreOnDevice": .bool(coreOnDevice), "picks": .object(picks), "modules": .object(modules), "changed": .array(changedRoles.sorted().map(JSONValue.string))]
        defaults.set(draft.data, forKey: "flightday.onboarding.draft")
    }
    public func restoreDraft(_ data: Data? = nil) {
        guard let data = data ?? defaults.data(forKey: "flightday.onboarding.draft"), let draft = try? JSONValue.parse(data) else { return }
        let times = draft["wake"].array.compactMap(\.int), switches = draft["alarms"].array.compactMap(\.bool)
        if times.count == 3 { wake = times }; if switches.count == 3 { alarms = switches }
        crew = draft["crew"].string ?? crew; screenName = draft["name"].string ?? screenName
        area = draft["area"].string ?? area; night = draft["night"].string ?? night
        screenAlarm = draft["screenAlarm"].bool ?? screenAlarm; quietPhone = draft["quietPhone"].bool ?? quietPhone
        coreOnDevice = draft["coreOnDevice"].bool ?? coreOnDevice
        picks = draft["picks"].object; modules = draft["modules"].object
        changedRoles = Set(draft["changed"].array.compactMap(\.string))
    }
    public func connect(_ client: any FlightDayClient, clientID: String, pairedScreen: Bool = false) async {
        await perform {
            screenRecovery = nil; connectingPairedScreen = pairedScreen
            self.client = client
            coreOnDevice = false
            metadata = try await client.info()
            entities = (try? await client.command(["type": "get_states"]))?.array.compactMap(HAEntity.init(json:)) ?? []
            if installed {
                model = try await client.command(["type": "flightday/model"])
                if metadata?.principal == .screen, let reason = ScreenRecovery.inModel(model, screenID: metadata?.screenID) { enterRecovery(reason); return }
                configuringHouse = firstHouse
                modules = model["config"]["modules"].object
                let registered: JSONValue
                if metadata?.principal == .screen {
                    screenID = metadata?.screenID
                    registered = ["screen": model["config"]["screens"].array.first { $0["id"].string == screenID } ?? .null]
                } else {
                    registered = try await client.command(["type": "flightday/screen/register", "client_id": .string(clientID), "name": .string(screenName), "kind": .string(device == .phone ? "phone" : device == .tablet ? "tablet" : device == .tv ? "tv" : "computer"), "platform": .string(device == .mac ? "macos" : device == .tv ? "tvos" : device == .tablet ? "ipados" : "ios"), "app_version": "2.0"])
                    screenID = registered["screen"]["id"].string ?? metadata?.screenID
                    model = try await client.command(["type": "flightday/model"])
                }
                guard screenID != nil else { throw FlightDayCommandError("screen_missing") }
                screenName = registered["screen"]["name"].string ?? screenName
                area = registered["screen"]["area"].string ?? ""
                night = registered["screen"]["night"].string ?? "dim"
                screenAlarm = registered["screen"]["alarm"].bool ?? false
                if admin && firstHouse && device != .tv { try await loadSuggestions() }
            }
            if !installed {
                let states = try await client.command(["type": "get_states"]).array.compactMap(HAEntity.init(json:))
                let entities = (try? await client.command(["type": "config/entity_registry/list"]))?.array ?? []
                let devices = (try? await client.command(["type": "config/device_registry/list"]))?.array ?? []
                let areas = (try? await client.command(["type": "config/area_registry/list"]))?.array ?? []
                localRoles = RoleSuggestions.make(states: states, registry: RoleRegistry(entities: entities, devices: devices, areas: areas)).config
            }
            if installed, admin, defaults.bool(forKey: LocalProvider.enabledKey), OnboardingDeviceSchedule.load(defaults: defaults) != nil {
                importDeviceSchedule(); importingLocalSchedule = true
            }
            move(installed && device == .tv ? .screen : installed && !firstHouse ? (device == .tablet ? .screen : importingLocalSchedule ? .wake : .done) : .integration)
        }
    }
    public func continueIntegration() { move(device == .tablet || device == .tv ? .screen : installed ? .integrations : .done) }
    public var waitingForHouseSetup: Bool { device == .tv && installed && firstHouse && step == .integration }
    public func refreshHouseSetup() async {
        guard device == .tv, installed, let client else { return }
        await perform {
            model = try await client.command(["type": "flightday/model"])
            if let reason = ScreenRecovery.inModel(model, screenID: screenID) { enterRecovery(reason); return }
            if !firstHouse { move(.done) }
        }
    }
    public func skipIntegration() { coreOnDevice = true; move(.wake) }
    public func continueWithoutHomeAssistant() { coreOnDevice = true; client = nil; metadata = nil; move(.wake) }
    public func importDeviceSchedule() {
        guard let schedule = OnboardingDeviceSchedule.load(defaults: defaults) else { return }
        wake = schedule.minutes; alarms = schedule.enabled
    }
    public func loadSuggestions() async throws {
        guard admin, let client else { return }
        suggestions = try await client.command(["type": "flightday/roles/suggest"])
        modules = suggestions["modules"].object
        picks = suggestions["roles"].object.mapValues { $0["pick"] }
    }
    public func chooseArea(_ id: String) {
        area = id
        let bedroom = model["config"]["rooms"].array.contains { $0["area"].string == id && $0["kind"].string == "bedroom" }
        night = bedroom ? "dark" : "dim"; screenAlarm = bedroom
    }
    public func saveScreen() async {
        await perform {
            if installed, let screenID {
                if admin {
                    var screens = model["config"]["screens"].array
                    if let i = screens.firstIndex(where: { $0["id"].string == screenID }) {
                        var row = screens[i].object; row["name"] = .string(screenName); row["area"] = area.isEmpty ? .null : .string(area)
                        row["night"] = .string(night); row["alarm"] = .bool(screenAlarm)
                        if device == .tv {
                            let matches = model["config"]["roles"]["tvs"].array.filter { $0["area"].string == area }
                            if matches.count == 1 { row["tv"] = matches[0]["media_player"] }
                            else if !matches.contains(where: { $0["media_player"] == row["tv"] }) { row["tv"] = .null }
                        }
                        screens[i] = .object(row)
                        try await update(["screens": .array(screens)])
                    }
                } else if device == .tv, let client, metadata?.readOnly == false {
                    _ = try await client.command(Self.set("screen_" + screenID + "_night", .string(night)))
                    _ = try await client.command(Self.set("screen_" + screenID + "_alarm", .bool(screenAlarm)))
                }
            }
            move(device == .tv && installed && firstHouse ? .integration : device == .tv ? .done : installed && configuringHouse ? .integrations : importingLocalSchedule ? .wake : .done)
        }
    }
    public func acceptSuggestions(skip: Bool) async {
        await perform {
            if device == .tv { move(.integration); return }
            if admin, installed {
                var patch = suggestions.object
                patch["roles"] = skip ? .object(suggestions["roles"].object.mapValues { $0["pick"] }) : .object(picks)
                patch["modules"] = skip ? suggestions["modules"] : .object(modules)
                let accepted = suggestions["roles"].object.keys.filter { skip || (!changedRoles.contains($0) && suggestions["roles"][$0]["ask"].bool != true) }.sorted()
                try await update(.object(patch), accepted: accepted, markSetupComplete: true)
            }
            move(.wake)
        }
    }
    private func update(_ patch: JSONValue, accepted: [String]? = nil, markSetupComplete: Bool = false) async throws {
        guard let client, let revision = model["revision"].int else { throw FlightDayCommandError("invalid") }
        var command: [String: JSONValue] = ["type": "flightday/config/update", "base_revision": .number(Double(revision)), "patch": patch]
        if let accepted { command["accepted"] = .array(accepted.map(JSONValue.string)) }
        if markSetupComplete { command["mark_setup_complete"] = true }
        let result = try await client.command(.object(command))
        if !result["model"].isNull { model = result["model"] }
        else { var value = model.object; value["revision"] = result["revision"]; model = .object(value) }
    }
    public func saveWake(skip: Bool) async {
        await perform {
            if !skip, device != .tv, admin, installed, let client {
                for (index, days) in [["mon", "tue", "wed", "thu", "fri"], ["sat"], ["sun"]].enumerated() {
                    for day in days {
                        let time = String(format: "%02d:%02d:00", wake[index] / 60, wake[index] % 60)
                        _ = try await client.command(Self.set("wake_" + day, .string(time)))
                        _ = try await client.command(Self.set("alarm_" + day, .bool(alarms[index])))
                        _ = try await client.command(Self.set("crew_" + day, .string(crew)))
                    }
                }
            }
            savedWake = !skip && (coreOnDevice || admin && installed)
            move(.done)
        }
    }
    public var bedroomScreen: Bool { model["config"]["rooms"].array.contains { $0["area"].string == area && $0["kind"].string == "bedroom" } }
    public func preview() async {
        await perform {
            guard !bedroomScreen, let client, let screenID else { return }
            _ = try await client.command(["type": "flightday/action", "action": "test_alarm", "data": ["seconds": 60, "screens": [.string(screenID)]]])
        }
    }
    public func saveQuietPhone() async {
        guard quietPhone else { return }
        await perform {
            guard admin, let screenID else { throw FlightDayCommandError("not_admin") }
            let people = model["config"]["people"].array.compactMap { $0["id"].string }
            let person = quietPerson.isEmpty && people.count == 1 ? people[0] : quietPerson
            guard people.contains(person) else { throw FlightDayCommandError("choose_person") }
            var screens = model["config"]["screens"].array
            guard let i = screens.firstIndex(where: { $0["id"].string == screenID }) else { throw FlightDayCommandError("screen_missing") }
            var screen = screens[i].object; screen["wakes_person"] = .string(person); screens[i] = .object(screen)
            try await update(["screens": .array(screens)])
        }
    }
    public func chooseRole(_ role: String, _ candidate: JSONValue) {
        changedRoles.insert(role)
        if case .array = picks[role] {
            let original = suggestions["roles"][role]["pick"].array
            let entry = original.first { $0["entity"] == candidate || $0["temperature"] == candidate } ?? candidate
            picks[role] = .array([entry])
        } else { picks[role] = candidate }
    }
    public func clearRole(_ role: String) {
        changedRoles.insert(role)
        if role == "weather" { picks[role] = ["open_meteo"] }
        else if role == "goodnight_off" { picks[role] = ["lights": "none", "media": "none", "switches": [], "except": []] }
        else if role == "sleep_sound_on" { picks[role] = "off" }
        else if case .array = picks[role] { picks[role] = [] }
        else { picks[role] = .null }
    }
    public func enterRecovery(_ reason: ScreenRecovery) {
        screenRecovery = reason
        client = nil; metadata = nil; model = .null; entities = []
        move(reason.initialStep)
        error = reason.message
    }
    public func report(_ message: String) { error = message }
    private static func set(_ key: String, _ value: JSONValue) -> JSONValue { ["type": "flightday/action", "action": "set", "data": ["key": .string(key), "value": value]] }
    private func perform(_ work: () async throws -> Void) async {
        guard !busy else { return }; busy = true; error = nil
        defer { busy = false }
        do { try await work() } catch let failure as FlightDayCommandError {
            if let reason = ScreenRecovery.detect(failure, pairedScreen: connectingPairedScreen || metadata?.principal == .screen) { enterRecovery(reason); return }
            error = failure.code == "revision_conflict" ? "House settings changed. Sign in again to review the latest choices." : failure.localizedDescription
        } catch {
            if let reason = ScreenRecovery.detect(error, pairedScreen: connectingPairedScreen || metadata?.principal == .screen) { enterRecovery(reason); return }
            self.error = "Couldn't connect to Home Assistant. Try again."
        }
    }
}

public enum OnboardingAddress {
    public static func normalize(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, var value = URLComponents(string: text.contains("://") ? text : "http://" + text),
              ["http", "https"].contains(value.scheme ?? ""), value.host != nil, value.user == nil, value.password == nil,
              value.query == nil, value.fragment == nil else { return nil }
        if value.port == nil && value.scheme == "http" { value.port = 8123 }
        value.path = ""; return value.url
    }
}
