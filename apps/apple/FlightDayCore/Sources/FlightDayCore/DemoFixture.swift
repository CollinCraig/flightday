import Foundation
import os

/// Pure time-token interpreter shared by all demo resources. Calendar arithmetic uses the fixture's home zone.
public struct DemoTimeResolver: Sendable {
    public var now: Date
    public var calendar: Calendar
    public var lastWake: Date
    public var scenario: JSONValue
    public var launch: JSONValue
    public var nextLiftoff: Date
    public var sunrise: Date?
    public var sunset: Date?
    public init(now: Date, zone: TimeZone, lastWake: Date? = nil, scenario: JSONValue = [:], launch: JSONValue = [:], nextLiftoff: Date? = nil) {
        self.now = now; self.calendar = Calendar(identifier: .gregorian); self.calendar.timeZone = zone
        self.lastWake = lastWake ?? now; self.scenario = scenario; self.launch = launch; self.nextLiftoff = nextLiftoff ?? now
    }
    public static func parse(_ text: String, zone: TimeZone = TimeZone(identifier: "America/New_York")!) -> Date? {
        if let date = ISO.parse(text) { return date }
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"] {
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = zone; formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
    public func iso(_ date: Date, local: Bool = false, dateOnly: Bool = false) -> String {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = calendar.timeZone
        formatter.dateFormat = dateOnly ? "yyyy-MM-dd" : local ? "yyyy-MM-dd'T'HH:mm" : "yyyy-MM-dd'T'HH:mm:ssXXX"
        return formatter.string(from: date)
    }
    public func resolve(_ value: JSONValue, path: String = "", depth: Int = 0) -> JSONValue {
        guard depth < 32 else { return .null }
        switch value {
        case .array(let rows): return .array(rows.enumerated().map { resolve($0.element, path: path + "." + String($0.offset), depth: depth + 1) })
        case .object(let fields): return .object(fields.mapValues { $0 }.reduce(into: [:]) { result, item in result[item.key] = resolve(item.value, path: path + "." + item.key, depth: depth + 1) })
        case .string(let text) where text.hasPrefix("@"):
            if text.hasPrefix("@scenario.") {
                let parts = text.dropFirst(10).split(separator: ".")
                let value = parts.reduce(scenario) { $0[String($1)] }
                return resolve(value, path: path, depth: depth + 1)
            }
            if text == "@derived" {
                if path.hasSuffix(".next_rising") { return sunrise.map { .string(iso($0)) } ?? .null }
                if path.hasSuffix(".next_setting") { return sunset.map { .string(iso($0)) } ?? .null }
                if path.hasSuffix(".launch") { return launch }
                if path.hasSuffix(".day") { return .string(iso(nextLiftoff, dateOnly: true)) }
                if path.hasSuffix(".crew") { return launch["crew"] }
                if path.hasSuffix(".state") { return .string(iso(nextLiftoff)) }
                return .null
            }
            return token(text) ?? .null
        default: return value
        }
    }
    public func token(_ original: String) -> JSONValue? {
        let local = original.hasPrefix("@local:")
        let text = local ? "@" + original.dropFirst(7) : original
        let pattern = #"^@(now|today|tomorrow|day[+-]\d+|hour[+-]\d+|lastwake)((?:[+-]\d+[smhd])*)(?: (\d{2}):(\d{2}))?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern), let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            Logger(subsystem: "FlightDay", category: "DemoFixture").error("Unrecognized time token in bundled demo fixture")
            return nil
        }
        func part(_ index: Int) -> String { Range(match.range(at: index), in: text).map { String(text[$0]) } ?? "" }
        let anchor = part(1), offsets = part(2), hour = Int(part(3)), minute = Int(part(4))
        var date = now
        let dateAnchor = anchor == "today" || anchor == "tomorrow" || anchor.hasPrefix("day")
        if dateAnchor {
            let days = anchor == "tomorrow" ? 1 : anchor.hasPrefix("day") ? Int(anchor.dropFirst(3)) ?? 0 : 0
            guard let shifted = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)) else { return nil }; date = shifted
        } else if anchor.hasPrefix("hour") {
            guard let top = calendar.dateInterval(of: .hour, for: now)?.start,
                  let shifted = calendar.date(byAdding: .hour, value: Int(anchor.dropFirst(4)) ?? 0, to: top) else { return nil }; date = shifted
        } else if anchor == "lastwake" { date = lastWake }
        if let hour, let minute {
            guard (0...23).contains(hour), (0...59).contains(minute), let clock = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date) else { return nil }; date = clock
        }
        let terms = try! NSRegularExpression(pattern: #"([+-])(\d+)([smhd])"#)
        for term in terms.matches(in: offsets, range: NSRange(offsets.startIndex..., in: offsets)) {
            func termPart(_ n: Int) -> String { String(offsets[Range(term.range(at: n), in: offsets)!]) }
            let amount = (Int(termPart(2)) ?? 0) * (termPart(1) == "-" ? -1 : 1)
            let unit: Calendar.Component = ["s": .second, "m": .minute, "h": .hour, "d": .day][termPart(3)]!
            guard let shifted = calendar.date(byAdding: unit, value: amount, to: date) else { return nil }; date = shifted
        }
        return .string(iso(date, local: local, dateOnly: dateAnchor && hour == nil && offsets.isEmpty && !local))
    }
}

public struct DemoFixture: Sendable {
    public let clock: Date
    public let value: JSONValue
    public static func readSnapshot() throws -> JSONValue { try read("space/space-snapshot.json") }
    static func read(_ file: String) throws -> JSONValue {
        let parts = (file as NSString).deletingPathExtension
        let ext = (file as NSString).pathExtension
        let url = Bundle.main.url(forResource: parts, withExtension: ext, subdirectory: "DemoHouse")
            ?? Bundle.module.url(forResource: parts, withExtension: ext, subdirectory: "DemoHouse")
            ?? Bundle.module.url(forResource: (parts as NSString).lastPathComponent, withExtension: ext) // SwiftPM flattens processed resources.
        guard let url else { throw HAError.protocolError("Bundled demo resource unavailable") }
        return try JSONValue.parse(Data(contentsOf: url))
    }
    public static func load(selection: DemoHouse.Selection, platform: String) throws -> DemoFixture {
        let manifest = try read("manifest.json"), ha = try read("ha.json"), scenarios = try read("scenarios.json")
        var rawModel = try read("model.json")
        var scenario = scenarios[selection.scenario.rawValue]
        if let other = scenario["weather"].string { var copy = scenario.object; copy["weather"] = scenarios[other]["weather"]; scenario = .object(copy) }
        if !scenario["config_override"].isNull {
            var config = rawModel["config"].object
            for key in ["roles", "modules"] { if !scenario["config_override"][key].isNull { config[key] = scenario["config_override"][key] } }
            var source = rawModel.object; source["config"] = .object(config)
            source["lists"] = ["lights": [], "scenes": [], "speakers": [], "tvs": []]
            source["integrations"] = .array(rawModel["integrations"].array.map { item in
                var row = item.object; let id = item["id"].string ?? ""
                let enabled = config["modules"]?[id].bool == true
                row["enabled"] = .bool(enabled); row["status"] = .string(enabled ? "on" : "off"); row["reason"] = .null
                if id == "launch_alarm" { row["summary"] = "Alarm on this screen · visual dawn" }
                if id == "goodnight" { row["summary"] = "Night and sleep sound on this device" }
                if id == "weather" { row["summary"] = "Open-Meteo · no setup" }
                if !enabled { row["summary"] = .string("Add " + (item["title"].string ?? item["name"].string ?? id.replacingOccurrences(of: "_", with: " "))) }
                return .object(row)
            })
            source["lines"] = []; source["checks"] = []; source["issues"] = []
            rawModel = .object(source)
        }
        let zone = TimeZone(identifier: rawModel["home"]["time_zone"].string ?? "America/New_York")!
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let reference = selection.now ?? .now
        let clock: Date
        if selection.now == nil, let time = scenario["clock"].string, let h = Int(time.prefix(2)), let m = Int(time.suffix(2)) { clock = calendar.date(bySettingHour: h, minute: m, second: 0, of: reference) ?? reference }
        else { clock = reference }
        let rawStates = ha["states"].array.compactMap(HAEntity.init(json:))
        let states = Dictionary(rawStates.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        func wake(on date: Date) -> Date {
            let day = HAClient.weekdays[calendar.component(.weekday, from: date) - 1]
            let id = rawModel["entities"]["wake_" + day.prefix(3)].string ?? ""
            let parts = states[id]?.state.split(separator: ":").compactMap { Int($0) } ?? [6, 45]
            return calendar.date(bySettingHour: parts.first ?? 6, minute: parts.count > 1 ? parts[1] : 45, second: 0, of: date) ?? date
        }
        let todayWake = wake(on: clock)
        let lastWake = todayWake <= clock ? todayWake : wake(on: calendar.date(byAdding: .day, value: -1, to: clock)!)
        let master = states[rawModel["entities"]["alarm_enabled"].string ?? ""]?.isOn == true
        let nextWake = (0..<8).compactMap { offset -> Date? in
            guard let date = calendar.date(byAdding: .day, value: offset, to: clock) else { return nil }
            let key = "alarm_" + HAClient.weekdays[calendar.component(.weekday, from: date) - 1].prefix(3)
            let candidate = wake(on: date)
            return master && states[rawModel["entities"][key].string ?? ""]?.isOn == true && candidate > clock ? candidate : nil
        }.first ?? todayWake
        var resolver = DemoTimeResolver(now: clock, zone: zone, lastWake: lastWake, scenario: scenario, nextLiftoff: nextWake)
        var launch: [String: JSONValue] = ["state": scenario["launch_state"], "alarm_id": .string(resolver.iso(todayWake, local: true)), "seq": 1, "test": false,
            "launch_at": .string(resolver.iso(todayWake)), "count_at": .string(resolver.iso(todayWake.addingTimeInterval(-600))),
            "deadline": .string(resolver.iso(todayWake.addingTimeInterval(1800))), "crew": ["sam", "riley"], "quiet": false, "bedroom": "full", "snoozes": 0,
            "can_snooze": true, "screens": .array(rawModel["config"]["screens"].array.filter { $0["alarm"].bool == true }.compactMap { $0["id"].string.map(JSONValue.string) }), "sleep_scope": "house", "back_to_bed": false]
        launch.merge(resolver.resolve(scenario["launch"]).object) { _, new in new }
        let day = HAClient.weekdays[calendar.component(.weekday, from: clock) - 1]
        if states[rawModel["entities"]["crew_" + day.prefix(3)].string ?? ""]?.state == "sam" {
            launch["crew"] = ["sam"]; launch["quiet"] = true; launch["bedroom"] = "silent"
            launch["screens"] = .array(rawModel["config"]["screens"].array.filter {
                ($0["alarm"].bool == true || $0["wakes_person"].string == "sam") && ($0["area"].string != rawModel["config"]["roles"]["bedroom"].string || $0["wakes_person"].string == "sam")
            }.compactMap { $0["id"].string.map(JSONValue.string) })
        }
        let thisScreen = manifest["this_screen"][platform].string ?? "scr_demophone"
        if !scenario["config_override"].isNull { launch["screens"] = [.string(thisScreen)]; launch["quiet"] = false; launch["bedroom"] = "full" }
        let audioMode = rawModel["config"]["roles"]["sleep_sound_on"].string ?? "screens"
        if audioMode == "screens" {
            let bedroom = rawModel["config"]["roles"]["bedroom"].string
            launch["audio_screens"] = .array((launch["screens"]?.array ?? []).filter { target in
                guard launch["quiet"]?.bool == true, let bedroom else { return true }
                return rawModel["config"]["screens"].array.first { $0["id"] == target }?["area"].string != bedroom
            })
        } else if audioMode.hasPrefix("screen:") { launch["audio_screens"] = [.string(String(audioMode.dropFirst(7)))] }
        else { launch["audio_screens"] = [] }
        if launch["quiet"]?.bool == true {
            let bedroom = rawModel["config"]["roles"]["bedroom"].string
            let phones = rawModel["config"]["screens"].array.filter { $0["wakes_person"].string == "sam" && $0["area"].string != bedroom }.compactMap { $0["id"].string }.map(JSONValue.string)
            launch["audio_screens"] = .array(phones)
        }
        let effectiveWake = ["countdown", "ringing", "snoozed"].contains(launch["state"]?.string ?? "") ? launch["launch_at"]?.date ?? nextWake : nextWake
        let effectiveDay = HAClient.weekdays[calendar.component(.weekday, from: effectiveWake) - 1]
        let upByID = rawModel["entities"]["up_by_" + effectiveDay.prefix(3)].string ?? ""
        let upBy = states[upByID].flatMap { ScheduleTime($0.state) }.flatMap { time -> Date? in
            guard time.hour != 0 || time.minute != 0 else { return nil } // Contract: midnight means not set.
            return calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: effectiveWake)
        }
        launch["next_wake"] = WakeDemoProjection.next(at: master ? effectiveWake : nil, source: "weekly", now: clock, calendar: calendar, upBy: upBy)
        resolver.launch = .object(launch)
        // Solar timestamps are computed from the public fixture location, never fetched from household services.
        let solar = DemoSolar.times(on: clock, latitude: rawModel["home"]["latitude"].double ?? 28.5244, longitude: rawModel["home"]["longitude"].double ?? -80.6823, calendar: calendar)
        resolver.sunrise = solar.rise; resolver.sunset = solar.set
        var model = resolver.resolve(rawModel).object
        var resolvedHA = resolver.resolve(ha).object
        var resolvedStates = resolvedHA["states"]!.array.compactMap(HAEntity.init(json:))
        let weather = resolver.resolve(scenario["weather"])
        for i in resolvedStates.indices {
            let id = resolvedStates[i].id
            if let override = scenario["states"][id].stateString { resolvedStates[i].state = override }
            if case .object(let attrs) = resolver.resolve(scenario["states"][id]["attributes"]) { resolvedStates[i].attributes.merge(attrs) { _, new in new } }
            if id == model["entities"]?["sleep_mode"].string { resolvedStates[i].state = scenario["sleep_mode"].bool == true ? "on" : "off" }
            if rawModel["config"]["roles"]["weather"].array.compactMap(\.string).contains(id) { resolvedStates[i].state = weather["current"]["condition"].string ?? "unknown"; resolvedStates[i].attributes.merge(weather["current"].object) { _, new in new } }
            if id == model["entities"]?["launch_state"].string { resolvedStates[i].state = launch["state"]?.string ?? "idle"; resolvedStates[i].attributes.merge(launch) { _, new in new } }
        }
        resolvedHA["states"] = FlightDayV3Client.wireStates(resolvedStates)
        let screen = manifest["this_screen"][platform].string ?? "scr_demophone"
        let principal = platform == "tvos" ? "screen" : "user"
        let viewer = rawModel["config"]["screens"].array.first { $0["id"].string == screen }?["wakes_person"].string
            ?? rawModel["config"]["people"].array.first?["id"].string
        let recordedExtensions = resolver.resolve(try read("extensions.json"))
        var replayModel = JSONValue.object(model)
        var empty = replayModel.object; empty["lines"] = []; empty["checks"] = []; replayModel = .object(empty)
        for call in recordedExtensions["calls"].array {
            replayModel = try FlightDayExtensions.apply(call["service"].string ?? "", data: call["data"], to: replayModel, now: clock, provider: call["provider"].string ?? "system")
        }
        let extensionStorage: JSONValue = ["lines": replayModel["lines"], "checks": replayModel["checks"]]
        model = FlightDayExtensions.project(replayModel, now: clock, personID: viewer, screen: principal == "screen").object

        // Non-admin projections never contain hub or notification credentials, including demo credentials.
        if var hub = model["hub"]?.object { hub["token"] = nil; model["hub"] = .object(hub) }
        if principal == "screen", var config = model["config"]?.object {
            config["people"] = .array((config["people"]?.array ?? []).map { p in var row = p.object; row["notify"] = nil; row["legacy_key"] = nil; return .object(row) })
            model["config"] = .object(config)
            model["people"] = .object((model["people"]?.object ?? [:]).mapValues { p in var row = p.object; row["user_id"] = nil; return .object(row) })
            model["issues"] = .array((model["issues"]?.array ?? []).map { ["key": $0["key"], "severity": $0["severity"]] })
        }
        let calendars = resolver.resolve(try read("calendars.json"))
        let hub = resolver.resolve(try read("hub.json"))
        let root: JSONValue = ["manifest": manifest, "ha": .object(resolvedHA), "model": .object(model), "config": resolvedHA["config"] ?? .null,
            "states": resolvedHA["states"] ?? [], "roles_config": resolver.resolve(rawModel["config"]), "rooms": ha["areas"], "calendar_rows": calendars,
            "calendars": .array(calendars.object.keys.sorted().map { ["entity_id": .string($0), "name": .string($0.replacingOccurrences(of: "calendar.", with: "").capitalized)] }),
            "todo": resolver.resolve(try read("todo.json")), "hub": hub, "scenario": resolver.resolve(scenario), "weather": weather,
            "extensions": recordedExtensions, "extension_storage": extensionStorage, "viewer_person": viewer.map(JSONValue.string) ?? .null, "viewer_user_id": viewer.map { rawModel["people"][$0]["user_id"] } ?? .null,
            "commands": resolver.resolve(try read("commands.json")), "simulation": try read("simulation.json"), "this_screen": .string(screen), "principal": .string(principal)]
        return DemoFixture(clock: clock, value: root)
    }
}

private extension JSONValue { var stateString: String? { self["state"].string } }

private enum DemoSolar {
    static func times(on date: Date, latitude: Double, longitude: Double, calendar: Calendar) -> (rise: Date?, set: Date?) {
        let start = calendar.startOfDay(for: date), end = calendar.date(byAdding: .day, value: 1, to: start)!
        let location = GeoPoint(latitude: latitude, longitude: longitude)
        var rise: Date?, set: Date?, previous = start
        var previousHeight = Geo.solarElevation(at: location, date: start)
        var next = start.addingTimeInterval(900)
        while next <= end {
            let height = Geo.solarElevation(at: location, date: next)
            if (height >= 0) != (previousHeight >= 0) {
                var low = previous, high = next
                for _ in 0..<12 {
                    let middle = low.addingTimeInterval(high.timeIntervalSince(low) / 2)
                    if (Geo.solarElevation(at: location, date: middle) >= 0) == (previousHeight >= 0) { low = middle } else { high = middle }
                }
                if height > previousHeight { rise = high } else { set = high }
            }
            previous = next; previousHeight = height; next = next.addingTimeInterval(900)
        }
        return (rise, set)
    }
}
