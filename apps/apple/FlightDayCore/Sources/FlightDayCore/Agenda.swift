import Foundation
import Observation
#if canImport(EventKit) && !os(tvOS) && !os(watchOS)
import EventKit
#endif

/// Calendar: EventKit on devices that have it (iPhone, iPad, Mac, Watch), Home Assistant calendars as the fallback (Apple TV).
@MainActor @Observable
public final class AgendaStore {
    public enum Source: Equatable, Sendable {
        case none                 // nothing to read from yet
        case needsPermission      // EventKit available, access not decided
        case denied               // EventKit access refused
        case eventKit
        case phone
        case homeAssistant
    }

    public private(set) var events: [AgendaEvent] = [] { didSet { onEventsChanged?() } }
    public var onEventsChanged: (() -> Void)?
    public func receiveFromPhone(_ list: [AgendaEvent]) {
        events = list.sorted { $0.start < $1.start }
        source = .phone
        SharedContainer.save(events, key: "watch.agenda")
    }
    public private(set) var source: Source = .none
    public private(set) var lastError: String?

    private weak var home: HomeStore?
    private var loop: Task<Void, Never>?
    #if canImport(EventKit) && !os(tvOS) && !os(watchOS)
    private let store = EKEventStore()
    private var observer: (any NSObjectProtocol)?
    #endif

    public init() {
        #if os(watchOS)
        if let saved = SharedContainer.load([AgendaEvent].self, key: "watch.agenda") { events = saved; source = .phone }
        #endif
    }

    public var upcoming: [AgendaEvent] { events.filter { $0.end > .now } }
    /// The next timed event that has not started (drives "T-minus", leave-by, the wake-time suggestion).
    public var next: AgendaEvent? { events.first { !$0.allDay && $0.start > .now } }
    public func firstEvent(on day: Date) -> AgendaEvent? {
        events.first { !$0.allDay && Calendar.current.isDate($0.start, inSameDayAs: day) }
    }
    public var remainingToday: Int { events.filter { !$0.allDay && $0.start > .now && Calendar.current.isDateInToday($0.start) }.count }

    public func stop() {
        loop?.cancel(); loop = nil
        #if canImport(EventKit) && !os(tvOS) && !os(watchOS)
        if let observer { NotificationCenter.default.removeObserver(observer) }; observer = nil
        #endif
    }

    public func start(home: HomeStore) {
        self.home = home
        guard loop == nil else { return }
        #if canImport(EventKit) && !os(tvOS) && !os(watchOS)
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        #endif
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    public var canRequestAccess: Bool { source == .needsPermission }

    public func requestAccess() async {
        #if canImport(EventKit) && !os(tvOS) && !os(watchOS)
        _ = try? await store.requestFullAccessToEvents()
        #endif
        await refresh()
    }

    public func refresh() async {
        if DemoHouse.enabled {
            events = (try? await HAClient(DemoHouse.connection).calendarEvents(from: DemoHouse.now, to: DemoHouse.now.addingTimeInterval(7 * 86400))) ?? []
            source = .homeAssistant; return
        }
        #if os(watchOS)
        if source == .phone { return }
        #endif
        let from = Calendar.current.startOfDay(for: .now)
        let to = from.addingTimeInterval(7 * 86400)
        #if canImport(EventKit) && !os(tvOS) && !os(watchOS)
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            let found = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
            events = found.map { e in
                AgendaEvent(id: (e.eventIdentifier ?? UUID().uuidString) + "@\(e.startDate.timeIntervalSince1970)", title: e.title ?? "Event",
                            start: e.startDate, end: e.endDate, allDay: e.isAllDay, location: e.location ?? "",
                            calendar: e.calendar?.title ?? "", colorHex: e.calendar.flatMap { Self.hex($0.cgColor) }, source: "Calendar")
            }.sorted { $0.start < $1.start }
            source = .eventKit
            return
        case .notDetermined:
            source = .needsPermission
        default:
            source = .denied
        }
        #endif
        // Fallback: Home Assistant calendars.
        if let client = home?.client {
            do {
                events = try await client.calendarEvents(from: from, to: to)
                source = .homeAssistant
                lastError = nil
            } catch { lastError = error.localizedDescription }
        } else if source == .eventKit || source == .homeAssistant {
            source = .none
            events = []
        }
    }

    #if os(iOS) || os(macOS)
    /// Quick-add into the default calendar (needs full access).
    public func add(title: String, start: Date, duration: TimeInterval = 3600) throws {
        let e = EKEvent(eventStore: store)
        e.title = title
        e.startDate = start
        e.endDate = start.addingTimeInterval(duration)
        e.calendar = store.defaultCalendarForNewEvents
        try store.save(e, span: .thisEvent)
    }
    #endif

    #if canImport(EventKit) && !os(tvOS) && !os(watchOS)
    static func hex(_ c: CGColor?) -> String? {
        guard let comps = c?.components, comps.count >= 3 else { return nil }
        return String(format: "#%02x%02x%02x", Int(comps[0] * 255), Int(comps[1] * 255), Int(comps[2] * 255))
    }
    #endif
}
