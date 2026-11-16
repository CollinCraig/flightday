import Foundation

/// The same audience policy drives briefing, Home, Due and Builder desk on every screen.
public struct PersonalContext: Sendable {
    public let crew: Set<String>
    public let quiet: Bool
    public let excludedSources: Set<String>
    public let showsBuilderDesk: Bool
    public init(config: Roles, crew: [String]? = nil, legacyCrew: String? = nil, quiet: Bool? = nil) {
        self.crew = crew.map { Set($0) } ?? config.crewIDs(legacyCrew)
        let inferredQuiet: Bool
        if let crew { inferredQuiet = Set(crew) != Set(config.people.filter(\.wakes).map(\.id)) }
        else { inferredQuiet = legacyCrew.map { !["both", "everyone"].contains($0) } ?? false }
        self.quiet = quiet ?? inferredQuiet
        excludedSources = self.quiet || crew != nil || legacyCrew != nil ? config.privateSources(excluding: self.crew) : []
        showsBuilderDesk = config.showsBuilderDesk(crew: self.crew, quiet: self.quiet)
    }
    public func allows(person: String?, sharedScreen: Bool) -> Bool {
        guard let person else { return true }
        return !sharedScreen && (!quiet || crew.contains(person))
    }
    public func visible(_ events: [AgendaEvent]) -> [AgendaEvent] { events.filter { !excludedSources.contains($0.calendar) } }
}

/// Leading [TAG] chips work for any due source. Trailing tags remain readable for existing calendars.
public struct TaggedTitle: Sendable, Equatable {
    public let title: String
    public let tag: String?
    public init(_ value: String) {
        if value.hasPrefix("["), let close = value.firstIndex(of: "]") {
            let tag = value[value.index(after: value.startIndex)..<close].trimmingCharacters(in: .whitespaces)
            let rest = value[value.index(after: close)...].trimmingCharacters(in: .whitespaces)
            if !tag.isEmpty, !rest.isEmpty { self.title = rest; self.tag = tag; return }
        }
        if value.hasSuffix("]"), let open = value.lastIndex(of: "[") {
            let tag = value[value.index(after: open)..<value.index(before: value.endIndex)].trimmingCharacters(in: .whitespaces)
            let rest = value[..<open].trimmingCharacters(in: .whitespaces)
            if !tag.isEmpty, !rest.isEmpty { self.title = rest; self.tag = tag; return }
        }
        title = value; tag = nil
    }
}

@MainActor public extension AppModel {
    var personalContext: PersonalContext {
        let launch = home.flightDayModel["launch"]
        let crew = launch["crew"].isNull ? nil : launch["crew"].array.compactMap(\.string)
        let legacy = home.alarmContext?.crew
        // Old v2 events can identify a quiet crew without carrying the newer quiet flag.
        let quiet = launch["quiet"].bool ?? (home.alarmContext?.quiet == true ? true : nil)
        return PersonalContext(config: RolesStore.current, crew: crew, legacyCrew: legacy, quiet: quiet)
    }
    var visibleAgendaEvents: [AgendaEvent] { personalContext.visible(agenda.events) }
    var visibleDueItems: [AgendaEvent] { personalContext.visible(dueNext) }
    var currentScreenID: String { home.clientInfo?.screenID ?? ScreenPrefs.deviceID }
    /// Config supplies the roster; screen/prefs supplies device choices. Legacy hub entries remain house-only.
    var configuredScreens: [String: ScreenPrefs] {
        _ = home.flightDayModel
        var result: [String: ScreenPrefs] = home.contract == 3 ? [:] : screens
        for configured in RolesStore.current.screens {
            let id = home.contract == 3 ? configured.id : configured.legacy_id ?? configured.id
            var prefs = screens[id] ?? ScreenPrefs(name: configured.name, nightBehavior: configured.night == "dark" ? "off" : configured.night)
            prefs.name = configured.name; prefs.wakeRoom = configured.area
            result[id] = prefs
        }
        var own = screen
        if home.contract == 3, let configured = RolesStore.current.screen(currentScreenID) { own.name = configured.name }
        result[currentScreenID] = own
        return result
    }
}

public extension HomeStore {
    func crewOptions(for day: String) -> [WakeCrew] {
        let offered = entities["input_select.launch_crew_" + day]?["options"].array.compactMap(\.string) ?? []
        let choices = offered.compactMap(WakeCrew.init(rawValue:))
        return choices.isEmpty ? WakeCrew.allCases : choices
    }
}
