import Foundation

public enum DisplayClock {
    public static var now: Date {
        if DemoHouse.enabled { return DemoHouse.now }
        #if DEBUG
        if let text = ProcessInfo.processInfo.environment["OW_NOW"], let date = ISO.parse(text) { return date }
        #endif
        return .now
    }
}

public enum ParityRules {
    public static func wakeHours(_ now: Date, calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: now)
        return hour >= 20 || hour < 4
    }
    public static func launchLeads(_ launch: Launch, trackedID: String?, now: Date, calendar: Calendar = .current) -> Bool {
        launch.isLive(now: now) || (launch.net >= now && launch.net.timeIntervalSince(now) <= 3600)
            || (launch.id == trackedID && calendar.isDate(launch.net, inSameDayAs: now))
    }
    public static func flightDirector(_ launch: Launch, now: Date) -> Bool {
        (-3600...1200).contains(now.timeIntervalSince(launch.net))
    }
    public static func tomorrowLeads(_ events: [AgendaEvent], now: Date, calendar: Calendar = .current) -> Bool {
        let today = events.filter { calendar.isDate($0.start, inSameDayAs: now) }
        return calendar.component(.hour, from: now) >= 20 || (!today.isEmpty && today.allSatisfy { $0.end <= now })
    }
    public static func agenda(_ events: [AgendaEvent], now: Date, calendar: Calendar = .current) -> [AgendaEvent] {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: tomorrowLeads(events, now: now, calendar: calendar) ? 1 : 0, to: today) ?? today
        return events.filter { $0.end > now && $0.start >= start }.sorted { $0.start < $1.start }
    }
    public static func corner(_ now: Date) -> Int { Int(now.timeIntervalSince1970 / 900) % 4 }
    public static func roomName(_ name: String) -> String {
        var words: [String] = []
        for word in name.split(separator: " ").map(String.init) {
            if word.first == "(", word.last == ")", Int(word.dropFirst().dropLast()) != nil { continue }
            if words.last?.lowercased() != word.lowercased() { words.append(word) }
        }
        // HA often prefixes a room to a device whose own name already includes that room.
        var changed = true
        while changed {
            changed = false
            for width in stride(from: words.count / 2, through: 1, by: -1) {
                guard words.count >= width * 2 else { continue }
                for start in 0...(words.count - width * 2) {
                    if words[start..<(start + width)].map({ $0.lowercased() }) == words[(start + width)..<(start + width * 2)].map({ $0.lowercased() }) {
                        words.removeSubrange((start + width)..<(start + width * 2)); changed = true; break
                    }
                }
                if changed { break }
            }
        }
        return words.joined(separator: " ")
    }
    public static func mediaState(_ entity: HAEntity) -> String {
        guard let app = entity["app_name"].string, !app.isEmpty else { return entity.state.capitalized }
        if app.localizedCaseInsensitiveContains("flightday") || app.localizedCaseInsensitiveContains("omarchy") { return "Flight Day" }
        if app.localizedCaseInsensitiveContains("youtube") { return "YouTube" }
        if app.localizedCaseInsensitiveContains("tvlauncher") { return "Home screen" }
        return app.split(separator: ".").count > 2 ? entity.state.capitalized : app
    }
    public static func roomLabel(_ name: String) -> String {
        var label = roomName(name)
        for suffix in [" Apple TV", " Sonos", " TV", " Speaker"] where label.lowercased().hasSuffix(suffix.lowercased()) { label = String(label.dropLast(suffix.count)) }
        return label
    }
    public static func isTV(_ entity: HAEntity) -> Bool {
        entity["device_class"].string == "tv" || ["tv", "television", "apple_tv", "bravia"].contains(where: entity.entityID.contains) || ["apple tv", "television", "bravia"].contains { entity.name.localizedCaseInsensitiveContains($0) }
    }
}

extension HomeStore {
    public var tomorrowDay: String {
        let calendar = ClockPreferences.shared.calendar
        return HAClient.weekdays[calendar.component(.weekday, from: calendar.date(byAdding: .day, value: 1, to: .now) ?? .now) - 1]
    }
    public var tomorrowAlarm: AlarmState {
        let calendar = ClockPreferences.shared.calendar
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: .now) ?? .now
        let day = week.first { $0.name == tomorrowDay }
        let hour = day?.hour ?? alarm.hour, minute = day?.minute ?? alarm.minute
        let planned = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: tomorrow) ?? tomorrow
        let override = entities["input_datetime.launch_override"]?.helperDate ?? alarm.date
        let date = override.flatMap { calendar.isDate($0, inSameDayAs: tomorrow) ? $0 : nil } ?? planned
        let master = entities["input_boolean.launch_alarm_enabled"]?.isOn ?? alarm.enabled
        return AlarmState(hour: calendar.component(.hour, from: date), minute: calendar.component(.minute, from: date), enabled: master && (day?.enabled ?? true), source: alarm.source, date: date)
    }
    public var televisions: [HAEntity] { RolesStore.current.roles.tvs.compactMap { entities[$0.media_player] } }
    public var speakers: [HAEntity] { (RolesStore.list("speakers").map { ids in ids.compactMap { entities[$0] } } ?? entities.values.filter { $0.domain == "media_player" && !ParityRules.isTV($0) }).filter { !RolesStore.current.roles.hidden.contains($0.entityID) }.sorted { $0.name < $1.name } }
    public var sensors: [HAEntity] {
        if contract == 3 {
            return [RolesStore.current.roles.security, RolesStore.current.roles.doorbell].compactMap { $0.flatMap { entities[$0] } }
        }
        return entities.values.filter { $0.domain == "alarm_control_panel" || ($0.domain == "binary_sensor" && ["motion", "occupancy", "presence", "safety", "door", "window"].contains($0["device_class"].string ?? "")) }.sorted { $0.name < $1.name }
    }
    @discardableResult public func shiftTomorrow(minutes: Int) async -> Bool {
        guard let client else { return false }
        let calendar = ClockPreferences.shared.calendar
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: .now) ?? .now
        guard let seed = WakeControl.tomorrowTime(entities),
              let planned = calendar.date(bySettingHour: seed.hour, minute: seed.minute, second: 0, of: tomorrow) else { return false }
        let override = entities["input_datetime.launch_override"]?.helperDate
        let current = override.flatMap { calendar.isDate($0, inSameDayAs: tomorrow) ? $0 : nil } ?? planned
        guard let next = calendar.date(byAdding: .minute, value: minutes, to: current), calendar.isDate(next, inSameDayAs: tomorrow) else { return false }
        do {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            try await client.call("input_datetime", "set_datetime", entity: "input_datetime.launch_override", data: ["datetime": .string(formatter.string(from: next))])
            return true
        } catch { return false }
    }
}
