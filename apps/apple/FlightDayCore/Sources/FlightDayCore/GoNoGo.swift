import Foundation

/// GO-NO-GO.md (FE-D7). A deterministic briefing calculation; never performs an action or fetch.
public enum GoNoGo {
    public enum Verdict: String, Sendable, Equatable { case go, noGo = "no_go", incomplete }
    public struct Result: Sendable, Equatable {
        public let verdict: Verdict
        public let text: String
        /// Full source audit, reserved for accessibility and the explicit details view.
        public let sourceDetail: String
        public let notice: String?
        /// Main-card copy is empty or one calm sentence, never a diagnostic source list.
        public var detail: String { notice ?? "" }
        public var accessibilityLabel: String { text + (sourceDetail.isEmpty ? "" : ". " + sourceDetail) }
        public var compact: String {
            switch verdict { case .go: "Go"; case .noGo: "No-Go"; case .incomplete: "Checks incomplete" }
        }
    }
    public struct Hour: Sendable, Equatable {
        public var time: Date
        public var probability: Double?
        public var precipitationMM: Double?
        public init(time: Date, probability: Double? = nil, precipitationMM: Double? = nil) {
            self.time = time; self.probability = probability; self.precipitationMM = precipitationMM
        }
        fileprivate var wet: Bool { (probability ?? 0) >= 40 || (precipitationMM ?? 0) >= 0.1 }
        fileprivate var band: String {
            let amount = (precipitationMM ?? 0) / 4
            return amount > 4 ? "heavy" : amount >= 1 ? "moderate" : "light"
        }
    }
    public struct Alert: Sendable, Equatable {
        public var event: String
        public var severity: String
        public var starts: Date
        public var ends: Date
        public init(event: String, severity: String, starts: Date, ends: Date) {
            self.event = event; self.severity = severity; self.starts = starts; self.ends = ends
        }
    }
    public struct Event: Sendable, Equatable {
        public var summary: String
        public var start: Date
        public var end: Date
        public var allDay: Bool
        public var calendar: String?
        public init(summary: String, start: Date, end: Date, allDay: Bool = false, calendar: String? = nil) {
            self.summary = summary; self.start = start; self.end = end; self.allDay = allDay; self.calendar = calendar
        }
    }
    public struct Check: Sendable, Equatable {
        public var status: String
        public var morning: Bool
        public var title: String
        public init(status: String, morning: Bool, title: String) { self.status = status; self.morning = morning; self.title = title }
    }
    public struct Input: Sendable {
        public var now: Date
        /// Original wake from alarm_id, never a retimed snooze or deadline.
        public var wake: Date
        public var calendar: Calendar
        public var timeFormat: String
        public var disconnectedSeconds: TimeInterval
        public var weatherAsOf: Date?
        public var forecastAsOf: Date?
        public var hourly: [Hour]
        public var alertsHaveSource: Bool
        public var alertsAsOf: Date?
        public var alerts: [Alert]
        /// nil for older recorded vectors; false only when the caller has no configured calendar.
        public var calendarHasSource: Bool? = nil
        public var calendarRequired: Bool
        public var calendarAsOf: Date?
        public var wakeRuleEvents: [Event]
        public var agendaEvents: [Event]
        public var houseCheckOn: Bool
        public var houseChecksAvailable: Bool
        public var checks: [Check]
        /// Other people's configured private_sources on a quiet launch; supplied by the roles adapter.
        public var excludedCalendars: Set<String>

        public init(now: Date, wake: Date, calendar: Calendar, timeFormat: String = "12h",
                    disconnectedSeconds: TimeInterval = 0, weatherAsOf: Date? = nil, forecastAsOf: Date? = nil,
                    hourly: [Hour] = [], alertsHaveSource: Bool = false, alertsAsOf: Date? = nil, alerts: [Alert] = [],
                    calendarRequired: Bool = false, calendarAsOf: Date? = nil, wakeRuleEvents: [Event] = [], agendaEvents: [Event] = [],
                    houseCheckOn: Bool = false, houseChecksAvailable: Bool = true, checks: [Check] = [], excludedCalendars: Set<String> = []) {
            self.now = now; self.wake = wake; self.calendar = calendar; self.timeFormat = timeFormat
            self.disconnectedSeconds = disconnectedSeconds; self.weatherAsOf = weatherAsOf; self.forecastAsOf = forecastAsOf
            self.hourly = hourly; self.alertsHaveSource = alertsHaveSource; self.alertsAsOf = alertsAsOf; self.alerts = alerts
            self.calendarRequired = calendarRequired; self.calendarAsOf = calendarAsOf
            self.wakeRuleEvents = wakeRuleEvents; self.agendaEvents = agendaEvents
            self.houseCheckOn = houseCheckOn; self.houseChecksAvailable = houseChecksAvailable; self.checks = checks; self.excludedCalendars = excludedCalendars
        }

        /// Canonical FE-D7 websocket-shaped recording. Local timestamps use the supplied home time zone.
        public init(json: JSONValue, timeZone: TimeZone) throws {
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
            guard let now = GoNoGo.date(json["now"], calendar: calendar), let wake = GoNoGo.date(json["wake"], calendar: calendar) else { throw InputError.invalidClock }
            func date(_ value: JSONValue) -> Date? { GoNoGo.date(value, calendar: calendar) }
            func events(_ rows: JSONValue) -> [Event] {
                rows.array.compactMap { row in
                    guard let start = date(row["start"]), let end = date(row["end"]), let summary = row["summary"].string else { return nil }
                    return Event(summary: summary, start: start, end: end,
                                 allDay: row["all_day"].bool == true || row["allDay"].bool == true || !(row["start"].string?.contains("T") ?? false),
                                 calendar: row["calendar"].string)
                }
            }
            self.init(now: now, wake: wake, calendar: calendar, timeFormat: json["time_format"].string ?? "12h",
                      disconnectedSeconds: json["disconnected_s"].double ?? .infinity,
                      weatherAsOf: date(json["weather"]["as_of"]), forecastAsOf: date(json["forecast"]["as_of"]),
                      hourly: json["forecast"]["hourly"].array.compactMap { row in
                          date(row["t"]).map { Hour(time: $0, probability: row["precip_prob"].double, precipitationMM: row["precip_mm"].double) }
                      }, alertsHaveSource: json["alerts"]["source"].bool == true, alertsAsOf: date(json["alerts"]["as_of"]),
                      alerts: json["alerts"]["items"].array.compactMap { row in
                          guard let start = date(row["starts"]), let end = date(row["ends"]), let event = row["event"].string, let severity = row["severity"].string else { return nil }
                          return Alert(event: event, severity: severity, starts: start, ends: end)
                      }, calendarRequired: json["calendar"]["required"].bool == true, calendarAsOf: date(json["calendar"]["as_of"]),
                      wakeRuleEvents: events(json["calendar"]["wake_rule_events"]), agendaEvents: events(json["calendar"]["agenda_events"]),
                      houseCheckOn: json["house_check_on"].bool == true, houseChecksAvailable: !json["checks"].isNull,
                      checks: json["checks"].array.compactMap { row in
                          guard let title = row["title"].string else { return nil }
                          return Check(status: row["status"].string ?? "unknown", morning: row["morning"].bool == true, title: title)
                      }, excludedCalendars: Set(json["excluded_calendars"].array.compactMap(\.string)))
        }
    }
    public enum InputError: Error { case invalidClock }

    /// Parse the original local alarm id in the home calendar, without using the device time zone.
    public static func originalWake(alarmID: String, calendar: Calendar) -> Date? { date(.string(alarmID), calendar: calendar) }

    /// Visibility is separate from the verdict, so a hidden line is never mistaken for a Go.
    public static func isVisible(_ input: Input, enabled: Bool = true, quietBedroom: Bool = false, ambient: Bool = false) -> Bool {
        guard enabled, !quietBedroom, !ambient,
              let noon = input.calendar.date(bySettingHour: 12, minute: 0, second: 0, of: input.wake) else { return false }
        return input.now >= input.wake.addingTimeInterval(-600) && input.now < noon
    }

    public static func evaluate(_ input: Input) -> Result {
        func time(_ date: Date) -> String {
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = input.calendar; formatter.timeZone = input.calendar.timeZone
            // The shared clock uses 24-hour primary and 12-hour secondary in `both` mode.
            formatter.dateFormat = ["24h", "both"].contains(input.timeFormat) ? "HH:mm" : "h:mm a"
            return formatter.string(from: date)
        }
        func fresh(_ date: Date?, minutes: Double) -> Bool { date.map { input.now.timeIntervalSince($0) <= minutes * 60 } ?? false }
        var stale: [String] = [], checked: [String] = [], notChecked: [String] = []
        func freshness(_ name: String, _ date: Date?, _ minutes: Double, available: Bool = true) {
            if !available || date == nil { stale.append("no " + name) }
            else if !fresh(date, minutes: minutes) { stale.append(name + " as of " + time(date!)) }
            else { checked.append(name) }
        }
        freshness("weather", input.weatherAsOf, 90)
        let hours = input.hourly.filter { $0.time.addingTimeInterval(3600) > input.now }.sorted { $0.time < $1.time }
        freshness("forecast", input.forecastAsOf, 360, available: !hours.isEmpty)
        if input.alertsHaveSource { freshness("weather alerts", input.alertsAsOf, 30) }
        else { notChecked.append("weather alerts (no source)") }
        if input.calendarRequired { freshness("calendar", input.calendarAsOf, 30) }
        else { notChecked.append("calendar (no source)") }
        if input.houseCheckOn && !input.houseChecksAvailable { stale.append("no house checks"); notChecked.append("house (not received)") }
        else if input.houseCheckOn && input.disconnectedSeconds < 120 { checked.append("house") }
        else if !input.houseCheckOn { notChecked.append("house (off)") }
        var detail = checked.isEmpty ? "" : "Checked: " + checked.joined(separator: ", ")
        if !notChecked.isEmpty { detail += (detail.isEmpty ? "" : " · ") + "Not checked: " + notChecked.joined(separator: ", ") }

        let notice: String?
        if !fresh(input.weatherAsOf, minutes: 90) { notice = "Weather couldn't be checked this morning" }
        else if !fresh(input.forecastAsOf, minutes: 360) || hours.isEmpty { notice = "Forecast couldn't be checked this morning" }
        else if input.alertsHaveSource && !fresh(input.alertsAsOf, minutes: 30) { notice = "Weather alerts couldn't be checked this morning" }
        else if input.calendarRequired && !fresh(input.calendarAsOf, minutes: 30) { notice = "Calendar couldn't be checked this morning" }
        else if input.houseCheckOn && (!input.houseChecksAvailable || input.disconnectedSeconds >= 120) { notice = "House checks couldn't be checked this morning" }
        else if input.calendarHasSource == false { notice = "Connect your calendar to see your day here" }
        else { notice = nil }

        func visible(_ event: Event) -> Bool { event.calendar.map { !input.excludedCalendars.contains($0) } ?? true }
        var blockers: [String] = []
        if input.disconnectedSeconds >= 120 { blockers.append("Home Assistant offline · retrying") }
        for alert in input.alerts where ["severe", "extreme"].contains(alert.severity.lowercased()) && alert.starts <= input.now.addingTimeInterval(10800) && alert.ends > input.now {
            blockers.append(alert.event.lowercased() + " until " + time(alert.ends))
        }
        if input.houseCheckOn {
            blockers += input.checks.filter { $0.status == "problem" && $0.morning }.map(\.title)
        }
        blockers += input.wakeRuleEvents.filter { !$0.allDay && visible($0) && $0.start < input.wake && $0.start <= input.now && $0.end > input.now }.map { $0.summary + " started " + time($0.start) }
        if let first = blockers.first {
            return Result(verdict: .noGo, text: "No-Go: " + first + (blockers.count > 1 ? " · +\(blockers.count - 1) more" : "") + (stale.isEmpty ? "" : " · checks incomplete"), sourceDetail: detail, notice: notice)
        }
        if let first = stale.first { return Result(verdict: .incomplete, text: "Checks incomplete · " + first, sourceDetail: detail, notice: notice) }

        let today = input.calendar.startOfDay(for: input.now)
        let tomorrow = input.calendar.date(byAdding: .day, value: 1, to: today)!
        let wet = hours.first { $0.wet && $0.time < tomorrow }
        let weather: String
        if let current = hours.first, current.time <= input.now, current.wet { weather = "Rain now, " + current.band }
        else if let wet, wet.time.timeIntervalSince(input.now) <= 10800 { weather = "Rain from " + time(wet.time) + ", " + wet.band }
        else if let wet { weather = "Dry until " + time(wet.time) }
        else { weather = "Dry all day" }
        let event = input.agendaEvents.filter { !$0.allDay && visible($0) && $0.start >= input.now && $0.start < tomorrow }.sorted { $0.start < $1.start }.first
        // An absent calendar is not an empty checked calendar. Older canonical recordings
        // omit this source flag; live adapters always provide it explicitly.
        let calendarFact = input.calendarHasSource == false ? "" : " · " + (event.map { "first event " + time($0.start) } ?? "nothing on the calendar")
        return Result(verdict: .go, text: "Go. " + weather + calendarFact, sourceDetail: detail, notice: notice)
    }

    private static func date(_ value: JSONValue, calendar: Calendar) -> Date? {
        guard let text = value.string else { return nil }
        if let date = ISO.parse(text) { return date }
        let formats = [#"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$"#: "yyyy-MM-dd'T'HH:mm", #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$"#: "yyyy-MM-dd'T'HH:mm:ss", #"^\d{4}-\d{2}-\d{2}$"#: "yyyy-MM-dd"]
        guard let format = formats.first(where: { text.range(of: $0.key, options: .regularExpression) != nil })?.value else { return nil }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone; formatter.dateFormat = format; formatter.isLenient = false
        return formatter.date(from: text)
    }
}
