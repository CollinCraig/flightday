import AppIntents
import Foundation
import FlightDayCore

// HA credentials already use AfterFirstUnlock; do not change Keychain protection here.
enum WakeIntentServices {
    static func make() async throws -> any WakeControlService {
        if DemoHouse.enabled {
            let client = DemoFlightDayClient()
            let info = try await client.info()
            return try V3WakeControlService(info: info, command: { try await client.command($0) })
        }
        #if os(watchOS)
        if ConnectionConfig.load().ha == nil { return WatchWakeRelayService() }
        #endif
        let client = try IntentSupport.client()
        let info = try await client.clientInfo()
        if info.contract == 3 { return try V3WakeControlService(connection: client.connection, info: info) }
        return try HAWakeControlService(client: client, info: info)
    }
    static func dialog(_ text: String) -> String { DemoHouse.enabled ? "Demo house, sample data. " + text : text }
    static var by: String {
        #if os(watchOS)
        "Watch"
        #elseif os(macOS)
        "Mac"
        #else
        "iPhone"
        #endif
    }
}

// Phrase parameters must enumerate known values; arbitrary strings remain available through the query prompt.
struct WakeDelayValue: AppEntity, Sendable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Wake time or delay"
    static let defaultQuery = WakeDelayValueQuery()
    let id: String
    var displayRepresentation: DisplayRepresentation {
        guard let target = try? WakeIntentParsing.target(id) else { return DisplayRepresentation(title: "Choose a wake time") }
        switch target {
        case .minutes(let n):
            return DisplayRepresentation(title: "\(n) minutes", synonyms: n == 30 ? ["half an hour"] : [])
        case .at(let clock):
            let parts = clock.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2, let date = ClockPreferences.shared.calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: .now) else { return DisplayRepresentation(title: "Choose a wake time") }
            return DisplayRepresentation(title: "\(ClockPreferences.time(date))", synonyms: ["\(clock)"])
        }
    }
}
struct WakeDelayValueQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [WakeDelayValue] {
        identifiers.compactMap { id in (try? WakeIntentParsing.target(id)) == nil ? nil : WakeDelayValue(id: id) }
    }
    func entities(matching string: String) async throws -> [WakeDelayValue] { try await entities(for: [string]) }
    func suggestedEntities() async throws -> [WakeDelayValue] {
        // 99 non-private values, not a user's schedule. Quarter-hour times include the requested 11:30 phrase.
        let delays = [15, 30, 60].map { WakeDelayValue(id: "\($0) minutes") }
        let times = (0..<96).map { WakeDelayValue(id: String(format: "%02d:%02d", $0 / 4, ($0 % 4) * 15)) }
        return delays + times
    }
}

struct DelayWakeIntent: AppIntent {
    static let title: LocalizedStringResource = "Delay wake"
    static let description = IntentDescription("Moves the house wake after a quiet confirmation.")
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    @Parameter(title: "Minutes or time", requestValueDialog: "How many minutes, or what time?") var when: WakeDelayValue
    static var parameterSummary: some ParameterSummary { Summary("Push my wake to or by \(\.$when)") }
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let target = try WakeIntentParsing.target(when.id)
        let service = try await WakeIntentServices.make()
        let spoken = try await WakeVoiceFlow.delay(target: target, service: service, by: WakeIntentServices.by) { text in
            try await requestConfirmation(dialog: "\(WakeIntentServices.dialog(text))")
        }
        return .result(dialog: "\(WakeIntentServices.dialog(spoken))")
    }
}
struct CancelWakeIntent: AppIntent {
    static let title: LocalizedStringResource = "Cancel today's wake"
    // Always ask explicitly. Apple still enforces its device/Personal Requests authentication policy.
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let service = try await WakeIntentServices.make()
        let spoken = try await WakeVoiceFlow.cancel(service: service, by: WakeIntentServices.by) { text in
            try await requestConfirmation(dialog: "\(WakeIntentServices.dialog(text))")
        }
        return .result(dialog: "\(WakeIntentServices.dialog(spoken))")
    }
}
struct NextWakeIntent: AppIntent {
    static let title: LocalizedStringResource = "Next wake"
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let service = try await WakeIntentServices.make()
        let wake = try await service.nextWake()
        return .result(dialog: "\(WakeIntentServices.dialog(wake.spoken))")
    }
}
