import AppIntents
import Foundation
import FlightDayCore
#if canImport(WidgetKit)
import WidgetKit
#endif

// Intents shared by the apps and their widget extensions. They talk to Home Assistant through the Keychain-stored
// connection, so Siri, Shortcuts, widgets and the Action button all work without the app in the foreground.

enum IntentSupport {
    static func comfort(_ action: ComfortAction) async throws {
        let client = try client()
        let states = try await client.states()
        let entities = Dictionary(states.map { ($0.entityID, $0) }, uniquingKeysWith: { $1 })
        guard let command = SmartComfort.command(action, by: ScreenPrefs.deviceID, entities: entities, connected: true) else { throw IntentFailure.message("Comfort action is not available from the house yet.") }
        try await client.call(command.domain, command.service, entity: command.entity, data: command.data)
    }
    static func client() throws -> HAClient {
        do { return try HAClient.fromKeychain() }
        catch { throw IntentFailure.message("Home Assistant is not connected on this device yet.") }
    }
    static func saveLocalAlarm(hour: Int, minute: Int, enabled: Bool) {
        SharedContainer.save(AlarmState(hour: hour, minute: minute, enabled: enabled), key: "alarm.local.v1")
    }
    static func timeText(_ c: DateComponents) -> String { ClockPreferences.parts(hour: c.hour ?? 0, minute: c.minute ?? 0).text }
    /// wallhub's featured mission when it can be reached, otherwise the same rules applied here.
    static func headline() async -> Launch? { await Hub.selectionForExtensions().headline }
}

enum IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    case message(String)
    var localizedStringResource: LocalizedStringResource {
        switch self { case .message(let m): "\(m)" }
    }
}

struct GoodnightIntent: AppIntent {
    static let title: LocalizedStringResource = "Goodnight"
    static let description = IntentDescription("Runs Goodnight using your remembered house preferences.")

    @Parameter(title: "Wake time", kind: .time) var wakeTime: Date?
    @Parameter(title: "Sample data", default: false) var demo: Bool
    init() {}
    init(demo: Bool) { self.demo = demo }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !demo || DemoHouse.enabled else { throw IntentFailure.message("Open Demo house to try this sample control.") }
        let comps = wakeTime.map { Calendar.current.dateComponents([.hour, .minute], from: $0) }
        if let hour = comps?.hour, let minute = comps?.minute { IntentSupport.saveLocalAlarm(hour: hour, minute: minute, enabled: true) }
        try await IntentSupport.client().goodnightFromPreferences(wakeTime: comps)
        if comps != nil { await HouseClockRefresh.shared.refresh() }
        return .result(dialog: comps.map { "Goodnight. Wake is set for \(IntentSupport.timeText($0))." } ?? "Goodnight.")
    }
}

struct SetLaunchAlarmIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Launch Alarm"
    static let description = IntentDescription("Sets tomorrow's launch (wake) time and arms or disarms the alarm.")

    @Parameter(title: "Time", kind: .time) var time: Date
    @Parameter(title: "Armed", default: true) var armed: Bool

    static var parameterSummary: some ParameterSummary { Summary("Launch alarm at \(\.$time)") { \.$armed } }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let c = Calendar.current.dateComponents([.hour, .minute], from: time)
        IntentSupport.saveLocalAlarm(hour: c.hour ?? 7, minute: c.minute ?? 0, enabled: armed)
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
        guard let client = try? HAClient.fromKeychain() else {
            ClockPreferences.shared.observeHouse(nil, reachable: false)
            return .result(dialog: "Launch alarm \(armed ? "set for \(IntentSupport.timeText(c))" : "off") on this device. Home Assistant is not connected, so the house routine was not changed.")
        }
        try await client.setLaunchAlarm(time: c, enabled: armed)
        await HouseClockRefresh.shared.refresh()
        return .result(dialog: armed ? "Launch alarm set for \(IntentSupport.timeText(c))." : "Launch alarm is off.")
    }
}

struct NextWakeTimeIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Wake Time"
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let client = try IntentSupport.client()
        let info = try await client.clientInfo()
        let service: any WakeControlService = info.contract == 3 ? try V3WakeControlService(connection: client.connection, info: info) : try HAWakeControlService(client: client, info: info)
        let wake = try await service.nextWake()
        return .result(dialog: "\(wake.spoken)")
    }
}

// Schedule actions are discoverable in Shortcuts alongside the existing ten automatic App Shortcuts.
// They edit the weekly plan; Set Launch Alarm continues to mean tomorrow only.
enum ScheduleIntentDays: String, AppEnum {
    case weekdays, saturday, sunday, everyDay
    case monday, tuesday, wednesday, thursday, friday

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Schedule days"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .weekdays: "Mon–Fri", .saturday: "Saturday", .sunday: "Sunday", .everyDay: "Every day",
        .monday: "Monday", .tuesday: "Tuesday", .wednesday: "Wednesday", .thursday: "Thursday", .friday: "Friday"
    ]
    var selection: ScheduleDays { ScheduleDays(rawValue: rawValue)! }
}

struct SetScheduledWakeTimeIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Scheduled Wake Time"
    static let description = IntentDescription("Sets the weekly wake time for Mon–Fri, a single day or every day. Keeps alarm switches and tomorrow's just-once override unchanged.")
    @Parameter(title: "Days", default: .weekdays) var days: ScheduleIntentDays
    @Parameter(title: "Wake time", kind: .time) var time: Date
    static var parameterSummary: some ParameterSummary { Summary("Set \(\.$days) wake time to \(\.$time)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let clock = ScheduleTime(clock: time) else { throw IntentFailure.message("Choose a valid wake time.") }
        try await IntentSupport.client().setSleepSchedule(days: days.selection, field: .wake, time: clock)
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
        return .result(dialog: "\(days.selection.label) wake time is \(clock.label). Alarm switches and tomorrow's override are unchanged.")
    }
}

struct SetBedtimeTargetIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Bedtime Target"
    static let description = IntentDescription("Sets a bedtime target for the night before the selected wake days. Never starts Goodnight or any automatic action.")
    @Parameter(title: "Wake days", default: .weekdays) var days: ScheduleIntentDays
    @Parameter(title: "Bedtime", kind: .time) var time: Date
    static var parameterSummary: some ParameterSummary { Summary("Set bedtime before \(\.$days) to \(\.$time)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let clock = ScheduleTime(clock: time) else { throw IntentFailure.message("Choose a valid bedtime.") }
        try await IntentSupport.client().setSleepSchedule(days: days.selection, field: .bedtime, time: clock)
        return .result(dialog: "Bedtime before \(days.selection.label) is \(clock.label). This is a target; only you start Goodnight.")
    }
}

struct SetScheduledAlarmIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Scheduled Alarm"
    static let description = IntentDescription("Turns the weekly alarm on or off for the selected days. Keeps wake times and tomorrow's just-once override unchanged.")
    @Parameter(title: "Days", default: .weekdays) var days: ScheduleIntentDays
    @Parameter(title: "Alarm on", default: true) var enabled: Bool
    static var parameterSummary: some ParameterSummary { Summary("Set \(\.$days) alarm to \(\.$enabled)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentSupport.client().setSleepSchedule(days: days.selection, field: .enabled, enabled: enabled)
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
        return .result(dialog: "\(days.selection.label) alarm is \(enabled ? "on" : "off"). Tomorrow's override is unchanged.")
    }
}

struct MovieNightIntent: AppIntent {
    static let title: LocalizedStringResource = "Movie Night"
    static let description = IntentDescription("Activates the Movie Night scene in Home Assistant.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let client = try IntentSupport.client()
        let states = try await client.states()
        guard let scene = states.first(where: { ["scene", "script"].contains($0.domain) && ($0.entityID.contains("movie") || $0.name.localizedCaseInsensitiveContains("movie")) }) else {
            throw IntentFailure.message("There is no Movie Night scene in Home Assistant yet.")
        }
        try await client.call(scene.domain, "turn_on", entity: scene.entityID)
        return .result(dialog: "\(scene.name) is on.")
    }
}

struct SceneEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Scene"
    static let defaultQuery = SceneQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct SceneQuery: EntityQuery {
    func all() async throws -> [SceneEntity] {
        guard let client = try? HAClient.fromKeychain(), let states = try? await client.states() else { return [] }
        return states.filter { $0.domain == "scene" }.map { SceneEntity(id: $0.entityID, name: $0.name) }.sorted { $0.name < $1.name }
    }
    func entities(for identifiers: [String]) async throws -> [SceneEntity] { try await all().filter { identifiers.contains($0.id) } }
    func suggestedEntities() async throws -> [SceneEntity] { try await all() }
}

struct RunSceneIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Scene"
    static let description = IntentDescription("Activates a Home Assistant scene.")
    @Parameter(title: "Scene") var scene: SceneEntity

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentSupport.client().call("scene", "turn_on", entity: scene.id)
        return .result(dialog: "\(scene.name) is on.")
    }
}

struct NextLaunchIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Launch"
    static let description = IntentDescription("Tells you the next rocket launch — your tracked mission first.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let l = await IntentSupport.headline() else { throw IntentFailure.message("Launch data is not available right now.") }
        let when = l.isLive() ? "is live now" : l.precise ? "launches in \(Countdown.compact(to: l.net))" : "is expected \(l.net.formatted(.dateTime.month(.wide).day()))"
        var text = "\(l.rocket), \(l.mission), \(when) from \(l.pad.isEmpty ? l.location : l.pad)."
        if let home = SharedContainer.load(GeoPoint.self, key: "home.location.ha") ?? ConnectionConfig.load().home, let v = HomeVisibility.assess(l, home: home) {
            text += " It should be visible from home — look \(v.compass)."
        }
        return .result(dialog: "\(text)")
    }
}

/// Widget buttons.
struct ToggleLightIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Light"
    static let isDiscoverable = false
    @Parameter(title: "Entity") var entityID: String
    @Parameter(title: "Sample data", default: false) var demo: Bool

    init() {}
    init(entityID: String, demo: Bool = false) { self.entityID = entityID; self.demo = demo }

    func perform() async throws -> some IntentResult {
        guard !demo || DemoHouse.enabled else { throw IntentFailure.message("Open Demo house to try this sample control.") }
        try await IntentSupport.client().call("homeassistant", "toggle", entity: entityID)
        try? await Task.sleep(for: .milliseconds(700))
        return .result()
    }
}

struct AllLightsOffIntent: AppIntent {
    static let title: LocalizedStringResource = "All Lights Off"
    static let description = IntentDescription("Turns off every light Home Assistant knows about.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let client = try IntentSupport.client()
        let lights = try await client.states().filter { $0.domain == "light" && $0.isOn }.map(\.entityID)
        if !lights.isEmpty { try await client.call("light", "turn_off", entities: lights) }
        return .result(dialog: lights.isEmpty ? "The lights are already off." : "Turned off \(lights.count) light\(lights.count == 1 ? "" : "s").")
    }
}

struct PlanLeftIntent: AppIntent {
    static let title: LocalizedStringResource = "How Much Claude Is Left"
    static let description = IntentDescription("Tells you how much of your Claude and Codex plan limits is left this week.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let l = try? await Hub.limits(), !l.visible.isEmpty else { throw IntentFailure.message("Plan limits are not available right now.") }
        await HouseClockRefresh.shared.refresh()
        let parts = l.visible.map { p -> String in
            var s = "\(p.label) has \(Int(p.leftPercent.rounded())) percent of the \(p.windowLabel) limit left"
            if let r = p.resetsAt, r > .now { s += ", resetting \(r.formatted(.dateTime.weekday(.wide))) at \(ClockPreferences.time(r))" }
            return s
        }
        return .result(dialog: "\(parts.joined(separator: ". ")).")
    }
}

struct WakeNowIntent: AppIntent {
    static let title: LocalizedStringResource = "Wake Up Now"
    static let description = IntentDescription("Ends sleep mode on every screen.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentSupport.client().wake()
        return .result(dialog: "Good morning.")
    }
}

/// Control Center toggle: every light on, or every light off.
struct SetAllLightsIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Set All Lights"
    static let isDiscoverable = false
    @Parameter(title: "On") var value: Bool

    func perform() async throws -> some IntentResult {
        let client = try IntentSupport.client()
        let states = try await client.states().filter { $0.domain == "light" && !$0.isUnavailable }
        let lights = states.map(\.entityID)
        if value {
            for entity in states where lights.contains(entity.entityID) {
                if let command = HouseCommand.warmLight(entity) { try await client.call(command.domain, command.service, entity: command.entity, data: command.data) }
            }
        } else if !lights.isEmpty { try await client.call("light", "turn_off", entities: lights) }
        return .result()
    }
}

// MARK: - Launch alarm: Snooze and Scrub (Live Activity buttons, Shortcuts, Siri)

enum AlarmIntentSupport {
    /// Inside the app (Live Activity buttons run there) the app's own model does it, so this screen follows at once.
    static var inApp: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// Runs Snooze or Scrub through the app's model; false when this device has no house connection.
    enum Control { case snooze, scrub, up }
    @MainActor static func viaApp(_ c: Control) async -> Bool {
        let home = AppModel.shared.home
        guard home.client != nil else { return false }
        switch c {
        case .snooze: return await home.snoozeAlarm()
        case .scrub: return await home.scrubAlarm()
        case .up: return await home.alarmUp()
        }
    }
}

struct SnoozeLaunchAlarmIntent: AppIntent {
    static let title: LocalizedStringResource = "Snooze Launch Alarm"
    static let description = IntentDescription("Requests the house's snooze duration and one-minute relaunch, subject to the morning deadline.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let until = Date.now.addingTimeInterval(WallEvent.snoozeLength)
        if AlarmIntentSupport.inApp {
            guard await AlarmIntentSupport.viaApp(.snooze) else { throw IntentFailure.message("Home Assistant is not connected on this device yet.") }
        } else {
            try await IntentSupport.client().snoozeAlarm(until: until)
        }
        return .result(dialog: "Snooze requested. The house checks your must-be-up deadline.")
    }
}

struct ScrubLaunchAlarmIntent: AppIntent {
    static let title: LocalizedStringResource = "Scrub Launch Alarm"
    static let description = IntentDescription("Calls the launch alarm off on every screen; the house goes back to night.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        if AlarmIntentSupport.inApp {
            guard await AlarmIntentSupport.viaApp(.scrub) else { throw IntentFailure.message("Home Assistant is not connected on this device yet.") }
        } else {
            try await IntentSupport.client().scrubAlarm()
        }
        return .result(dialog: "Launch scrubbed. Back to night.")
    }
}

struct ImUpLaunchAlarmIntent: AppIntent {
    static let title: LocalizedStringResource = "I'm Up"
    static let description = IntentDescription("Ends the launch alarm and sleep mode on every screen; the morning briefing stays.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        if AlarmIntentSupport.inApp {
            guard await AlarmIntentSupport.viaApp(.up) else { throw IntentFailure.message("Home Assistant is not connected on this device yet.") }
        } else {
            try await IntentSupport.client().alarmUp()
        }
        return .result(dialog: "Good morning.")
    }
}

#if os(iOS)
// Live Activity buttons run these inside the app.
extension SnoozeLaunchAlarmIntent: LiveActivityIntent {}
extension ScrubLaunchAlarmIntent: LiveActivityIntent {}
extension ImUpLaunchAlarmIntent: LiveActivityIntent {}
#endif

struct AdvanceLaunchAlarmIntent: AppIntent {
    static let title: LocalizedStringResource = "Advance Launch Alarm"
    static let description = IntentDescription("Moves liftoff one minute earlier, never below a one-minute countdown.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentSupport.client().wakeCommand(.advance, by: HomeStore.controlLabel)
        return .result(dialog: "Advance requested.")
    }
}

struct LaunchNowIntent: AppIntent {
    static let title: LocalizedStringResource = "Launch Now"
    static let description = IntentDescription("Requests a ten-second final countdown for the current launch alarm.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentSupport.client().wakeCommand(.launchNow, by: HomeStore.controlLabel)
        return .result(dialog: "Ten-second countdown requested.")
    }
}

struct BackToBedIntent: AppIntent {
    static let title: LocalizedStringResource = "Back to Bed"
    static let description = IntentDescription("After I'm up, until noon, returns only the bedroom to night without setting another alarm.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentSupport.client().wakeCommand(.backToBed, by: HomeStore.controlLabel)
        return .result(dialog: "Bedroom night requested. No new alarm is set.")
    }
}

struct FreshAirModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Fresh Air Mode"
    static let description = IntentDescription("Asks Home Assistant to start Fresh air mode using the house's guards.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentSupport.comfort(.freshAir)
        return .result(dialog: "Fresh air mode requested.")
    }
}

struct CloseUpIntent: AppIntent {
    static let title: LocalizedStringResource = "Close Up"
    static let description = IntentDescription("Ends Fresh air and asks the house to resume Auto comfort.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentSupport.comfort(.closeUp)
        return .result(dialog: "Close up requested.")
    }
}

struct ResumeComfortIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume Comfort"
    static let description = IntentDescription("Asks the house to resume Auto comfort, subject to its safety guards.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentSupport.comfort(.resume)
        return .result(dialog: "Resume comfort requested.")
    }
}

struct SkipComfortPlanTodayIntent: AppIntent {
    static let title: LocalizedStringResource = "Skip Comfort Plan Today"
    static let description = IntentDescription("Asks the house to skip today's AI plan and use the schedule.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentSupport.comfort(.skip)
        return .result(dialog: "Skip today requested. Check Comfort for the house's current plan.")
    }
}
