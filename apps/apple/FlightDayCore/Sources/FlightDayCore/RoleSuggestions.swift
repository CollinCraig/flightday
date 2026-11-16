import Foundation

public struct RoleSuggestion: Sendable, Equatable {
    public struct Candidate: Sendable, Equatable {
        public var value: JSONValue
        public var score: Int
        public var reasons: [JSONValue]
        public var summary: String
    }
    public var pick: JSONValue
    public var confidence: String
    public var ask: Bool
    public var candidates: [Candidate]
}

/// ROLES section 6, Tier 1. Pure suggestions, never device writes or automatic config changes.
public enum RoleSuggestions {
    public struct Result: Sendable {
        public var config: Roles
        public var roles: [String: RoleSuggestion]
        public var peopleAsk: Bool
        public var defaults: JSONValue
        public var source: LocalRolesSource
    }
    public static func roomKind(_ name: String) -> String {
        let rules = [("bathroom", #"bath|toilet|\bwc\b|restroom|shower"#), ("guest", "guest|spare"), ("kids", "kid|child|nursery|baby"), ("bedroom", "bed|master|primary|sleep"), ("kitchen", "kitchen"), ("dining", "dining"), ("living", #"living|lounge|family room|\bden\b|sitting"#), ("office", "office|study|desk|workroom"), ("hallway", "hall|entry|foyer|stair|landing|corridor"), ("garage", "garage"), ("outdoor", "porch|patio|yard|garden|deck|balcony|outdoor|outside|terrace|driveway|pool")]
        return rules.first { matches(name, $0.1) }?.0 ?? "other"
    }
    private static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    public static func make(states: [HAEntity], registry r: RoleRegistry, hidden: Set<String> = [], locationName: String = "House", services: JSONValue = .null, haConfig: JSONValue = .null) -> Result {
        let eligible = states.filter { r.eligible($0.entityID, hidden: hidden) }.sorted { $0.entityID < $1.entityID }
        let areas = r.areas.keys.sorted()
        func name(_ e: HAEntity) -> String { e["friendly_name"].string?.lowercased() ?? "" }
        func platform(_ e: HAEntity) -> String { r.platform(e.entityID) }
        func model(_ e: HAEntity) -> String { r.device(of: e.entityID)?["model"].string ?? "" }
        func kind(_ area: String?) -> String { area.flatMap { r.areas[$0]?["name"].string }.map(roomKind) ?? "other" }
        func domain(_ value: String) -> [HAEntity] { eligible.filter { $0.domain == value }.sorted { a, b in
            let av = a.state == "unavailable", bv = b.state == "unavailable"
            return av == bv ? a.entityID < b.entityID : !av
        } }
        func bit(_ e: HAEntity, _ flag: Int) -> Bool { ((e["supported_features"].int ?? 0) & flag) != 0 }
        func reason(_ code: String, _ key: String? = nil, _ value: String? = nil) -> JSONValue {
            var params: [String: JSONValue] = [:]
            if let key, let value { params[key] = .string(value) }
            return ["code": .string(code), "params": .object(params)]
        }
        func hinted(_ id: String, _ role: String) -> Bool { r.entities[id]?["labels"].array.compactMap(\.string).contains("flightday_" + role) == true }
        func candidate(_ value: String, _ score: Int, _ suppliedReasons: [JSONValue] = [], role: String = "") -> RoleSuggestion.Candidate {
            let hasHint = hinted(value, role)
            let reasons = suppliedReasons + (hasHint ? [reason("label_hint", "label", "flightday_" + role)] : [])
            var positives: [String] = []
            for v in reasons {
                let text: String?
                switch v["code"].string {
                case "in_area": text = v["params"]["area"].string.map { "In " + (r.areas[$0]?["name"].string ?? $0) }
                case "integration": text = v["params"]["name"].string
                case "label_hint": text = "Chosen in Home Assistant"
                case "can_set_volume": text = "can set volume"
                case "heats_and_cools": text = "heats and cools"
                case "heats_only": text = "heats"
                case "cools_only": text = "cools"
                case "hourly_forecast": text = "hourly forecast"
                case "only_one_found": text = "only one found"
                case "named_for_person": text = v["params"]["name"].string.map { "Named for " + $0 }
                case "shared_calendar": text = "shared calendar"
                case "has_due_dates": text = "has due dates"
                case "looks_like_coursework": text = "coursework"
                case "has_map": text = "has map"
                case "battery_camera": text = "battery camera"
                case "last_event_image": text = "last event image"
                case "doorbell_event": text = "doorbell event"
                case "same_device": text = "same device"
                case "streamer_found": text = "streamer found"
                case "picture_off": text = "picture off"
                case "user_account": text = "user account"
                default: text = nil
                }
                if let text { positives.append(text) }
            }
            return .init(value: .string(value), score: score + (hasHint ? 100 : 0), reasons: reasons, summary: positives.prefix(3).joined(separator: " · "))
        }
        func sorted(_ rows: [RoleSuggestion.Candidate]) -> [RoleSuggestion.Candidate] {
            rows.sorted { $0.score == $1.score ? ($0.value.string ?? "") < ($1.value.string ?? "") : $0.score > $1.score }
        }
        func single(_ rows: [RoleSuggestion.Candidate]) -> RoleSuggestion {
            let rows = sorted(rows)
            guard let top = rows.first, top.score >= 30 else { return .init(pick: .null, confidence: "none", ask: false, candidates: Array(rows.prefix(5))) }
            let high = top.score >= 60 && (rows.count == 1 || top.score - rows[1].score >= 20)
            return .init(pick: top.value, confidence: high ? "high" : "low", ask: !high, candidates: Array(rows.prefix(5)))
        }
        func fixed(_ pick: JSONValue, _ confidence: String = "high", candidates: [RoleSuggestion.Candidate] = []) -> RoleSuggestion {
            .init(pick: pick, confidence: confidence, ask: confidence == "low", candidates: Array(candidates.prefix(5)))
        }
        func derived(_ id: String?, role: String, domain wanted: String = "sensor", deviceClass: String? = nil) -> RoleSuggestion {
            let hints = eligible.filter { $0.domain == wanted && hinted($0.entityID, role) && (deviceClass == nil || $0["device_class"].string == deviceClass) }.map { candidate($0.entityID, unavailable($0), role: role) }
            let picked = sorted(hints).first?.value.string ?? id
            return fixed(picked.map(JSONValue.string) ?? .null, picked == nil ? "none" : "high", candidates: sorted(hints))
        }
        func ids(_ list: [HAEntity]) -> JSONValue { .array(list.map { .string($0.entityID) }) }
        func unavailable(_ e: HAEntity) -> Int { e.state == "unavailable" ? -10 : 0 }
        func paired(_ owner: String?, _ category: String?, _ pattern: String? = nil, domain wanted: String = "sensor") -> String? {
            guard let owner else { return nil }
            return eligible.first { e in e.domain == wanted && r.sameDevice(owner, e.entityID) && (category == nil || e["device_class"].string == category) && (pattern == nil || matches(name(e), pattern!)) }?.entityID
        }
        var output: [String: RoleSuggestion] = [:]
        let livingAreas = areas.filter { !["bathroom", "hallway", "garage", "outdoor"].contains(kind($0)) }
        let bed = single(areas.compactMap { area in
            guard kind(area) == "bedroom" || (livingAreas.count == 1 && livingAreas.contains(area)) else { return nil }
            var score = kind(area) == "bedroom" ? 60 : 0
            if matches(r.areas[area]?["name"].string ?? "", "primary|master|main") { score += 10 }
            if eligible.contains(where: { r.area(of: $0.entityID) == area && ["light", "media_player"].contains($0.domain) }) { score += 10 }
            if livingAreas.count == 1 && livingAreas.contains(area) { score += 40 }
            return candidate(area, score, [reason("in_area", "area", area)])
        })
        output["bedroom"] = bed
        let bedroom = bed.pick.string
        let speakerPlatforms: Set<String> = ["sonos", "linkplay", "squeezebox", "music_assistant", "heos", "bluesound", "yamaha_musiccast", "bose"]
        let tvPlatforms: Set<String> = ["braviatv", "webostv", "samsungtv", "androidtv", "androidtv_remote", "roku", "vizio", "philips_js"]
        output["sleep_speaker"] = single(domain("media_player").filter { bit($0, 4) && bit($0, 512) }.map { e in
            var score = 20 + unavailable(e), reasons = [reason("can_set_volume")]
            if let bedroom, r.area(of: e.entityID) == bedroom { score += 40; reasons.insert(reason("in_area", "area", bedroom), at: 0) }
            let p = platform(e), m = model(e)
            if speakerPlatforms.contains(p) || (p == "cast" && matches(m, "nest audio|nest mini|home mini|google home|nest hub|speaker")) || (p == "apple_tv" && matches(m, "homepod")) { score += 20; reasons.insert(reason("integration", "name", p), at: min(1, reasons.count)) }
            if matches(name(e), "bed") { score += 15 }
            if !hinted(e.entityID, "sleep_speaker"), e["device_class"].string == "tv" { score -= 40; reasons.append(reason("is_a_tv")) }
            if !hinted(e.entityID, "sleep_speaker") && (tvPlatforms.contains(p) || (p == "apple_tv" && matches(m, "apple tv")) || (p == "cast" && matches(m, "chromecast|google tv"))) { score -= 30; reasons.append(reason("is_a_tv")) }
            if !hinted(e.entityID, "sleep_speaker") && (["group", "universal"].contains(p) || matches(name(e), "group|everywhere|all speakers|whole house")) { score -= 30; reasons.append(reason("looks_like_group")) }
            if p == "spotify" && !hinted(e.entityID, "sleep_speaker") { score -= 20 }
            if e.state == "unavailable" { reasons.append(reason("unavailable")) }
            return candidate(e.entityID, score, reasons, role: "sleep_speaker")
        })
        output["alarm_speaker"] = fixed(.null)
        output["sleep_sound_on"] = fixed(output["sleep_speaker"]!.pick.isNull ? "screens" : "speaker")
        let wake = eligible.filter { e in
            guard ["light", "switch"].contains(e.domain) else { return false }
            return hinted(e.entityID, "wake_lights") || (bedroom != nil && r.area(of: e.entityID) == bedroom && (e.domain == "light" || matches(name(e), #"\blamp\b|\blights?\b"#)))
        }.map { candidate($0.entityID, ($0.domain == "light" ? 60 : 50) + unavailable($0), role: "wake_lights") }.filter { $0.score >= 40 }
        output["wake_lights"] = fixed(.array(sorted(wake).map(\.value)), wake.isEmpty ? "none" : bedroom == nil ? "high" : bed.confidence, candidates: sorted(wake))
        let ring = sorted(eligible.filter { ["light", "switch"].contains($0.domain) && hinted($0.entityID, "ring_lights") }.map { candidate($0.entityID, unavailable($0), role: "ring_lights") })
        output["ring_lights"] = fixed(.array(ring.map(\.value)), candidates: ring)
        let off = sorted(domain("switch").filter { hinted($0.entityID, "goodnight_off") || matches(name($0), #"\b(lamp|lights?|string|led)\b"#) }.map { candidate($0.entityID, unavailable($0), role: "goodnight_off") })
        output["goodnight_off"] = fixed(["lights": "all", "switches": .array(off.map(\.value)), "media": "all", "except": []], candidates: off)
        output["thermostat"] = single(domain("climate").filter { bit($0, 1) || bit($0, 2) }.map { e in
            var score = 30 + unavailable(e), reasons: [JSONValue] = []
            let modes = e["hvac_modes"].array.compactMap(\.string), heat = modes.contains("heat"), cool = modes.contains("cool")
            if heat { score += 20 }; if cool { score += 20 }
            if heat || cool { reasons.append(reason(heat && cool ? "heats_and_cools" : heat ? "heats_only" : "cools_only")) }
            if ["hallway", "living"].contains(kind(r.area(of: e.entityID))) { score += 10 }
            if !hinted(e.entityID, "thermostat"), matches(name(e), #"portable|space heater|\btrv\b|radiator|valve|window|pool|spa|water heater"#) { score -= 40 }
            return candidate(e.entityID, score, reasons, role: "thermostat")
        })
        let thermostat = output["thermostat"]!.pick.string
        output["thermostat_sensor"] = derived(paired(thermostat, "temperature"), role: "thermostat_sensor", deviceClass: "temperature")
        let indoor = domain("sensor").sorted { a, b in
            let av = (hinted(a.entityID, "indoor_temperature") ? 100 : 0) + unavailable(a), bv = (hinted(b.entityID, "indoor_temperature") ? 100 : 0) + unavailable(b)
            return av == bv ? a.entityID < b.entityID : av > bv
        }.filter { e in e["device_class"].string == "temperature" && r.area(of: e.entityID) != nil && (hinted(e.entityID, "indoor_temperature") || (kind(r.area(of: e.entityID)) != "outdoor" && !states.filter({ $0.domain == "climate" && r.platform($0.entityID) != "flightday" }).contains(where: { r.sameDevice($0.entityID, e.entityID) }) && !matches(name(e), "cpu|processor|battery|outdoor|outside|soil|water|pool|fridge|freezer|oven|probe|dew"))) }.map { e -> JSONValue in
            ["temperature": .string(e.entityID), "humidity": (paired(e.entityID, "humidity") ?? domain("sensor").first { $0["device_class"].string == "humidity" && r.area(of: $0.entityID) == r.area(of: e.entityID) && $0.entityID == e.entityID.replacingOccurrences(of: "temperature", with: "humidity") }?.entityID).map(JSONValue.string) ?? .null, "area": .string(r.area(of: e.entityID)!), "weight": 1]
        }
        output["indoor_temperature"] = fixed(.array(indoor), indoor.isEmpty ? "none" : "low")
        let weatherOrder = ["weatherkit", "accuweather", "pirateweather", "openweathermap", "tomorrowio", "met", "nws", "metoffice"]
        let weather = domain("weather").map { e in candidate(e.entityID, 40 + (bit(e, 2) ? 20 : 0) + (bit(e, 1) ? 10 : 0) - (e.state == "unavailable" ? 30 : 0), bit(e, 2) ? [reason("hourly_forecast")] : [], role: "weather") }.filter { $0.score >= 40 }.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            let ap = r.platform(a.value.string!), bp = r.platform(b.value.string!)
            let ai = weatherOrder.firstIndex(of: ap) ?? weatherOrder.count, bi = weatherOrder.firstIndex(of: bp) ?? weatherOrder.count
            if ai != bi { return ai < bi }; if ap != bp { return ap < bp }; return a.value.string! < b.value.string!
        }
        output["weather"] = fixed(.array(weather.map(\.value) + ["open_meteo"]), candidates: weather)
        output["weather_feels_like"] = derived(weather.compactMap { paired($0.value.string, nil, "realfeel|feels like|apparent") }.first, role: "weather_feels_like")
        let due = eligible.sorted { a, b in
            let av = unavailable(a) + (hinted(a.entityID, "due") ? 100 : 0), bv = unavailable(b) + (hinted(b.entityID, "due") ? 100 : 0); return av == bv ? a.entityID < b.entityID : av > bv
        }.filter { ($0.domain == "calendar" && (hinted($0.entityID, "due") || matches(name($0), "due|assign|homework|course|canvas|instructure"))) || ($0.domain == "todo" && (bit($0, 16) || bit($0, 32))) }
        output["due"] = fixed(ids(due), due.isEmpty ? "none" : "low", candidates: due.map { candidate($0.entityID, 0, [reason($0.domain == "todo" ? "has_due_dates" : "looks_like_coursework")], role: "due") })
        let agenda = domain("calendar").sorted { a, b in
            let av = unavailable(a) + (hinted(a.entityID, "agenda_calendars") ? 100 : 0), bv = unavailable(b) + (hinted(b.entityID, "agenda_calendars") ? 100 : 0)
            return av == bv ? a.entityID < b.entityID : av > bv
        }.filter { e in hinted(e.entityID, "agenda_calendars") || (!due.contains { $0.entityID == e.entityID } && platform(e) != "holiday" && !matches(name(e), "holiday|birthday|moon|sports|fixtures|weather|tv")) }
        output["agenda_calendars"] = fixed(ids(agenda))
        var people: [Roles.Person] = [], slugs = Set<String>(), firstNames: [String] = []
        for e in domain("person").sorted(by: { $0.entityID < $1.entityID }) {
            let first = e["friendly_name"].string?.split(separator: " ").first.map(String.init) ?? "Person"
            let raw = first.lowercased().replacingOccurrences(of: "[^a-z0-9]", with: "_", options: .regularExpression)
            let base = raw.first?.isLetter == true ? String(raw.prefix(28)) : "person"
            var id = base, n = 2; while slugs.contains(id) { id = base + "_\(n)"; n += 1 }; slugs.insert(id); firstNames.append(first.lowercased())
            let phone = e["device_trackers"].array.compactMap(\.string).first { r.platform($0) == "mobile_app" }
            let deviceName = phone.flatMap { r.device(of: $0) }.flatMap { $0["name_by_user"].string ?? $0["name"].string }
            let reducedName = deviceName.map { $0.lowercased().replacingOccurrences(of: "[^a-z0-9]", with: "", options: .regularExpression) }
            let notifyServices = Array(Set(services["notify"].array.compactMap(\.string) + Array(services["notify"].object.keys))).sorted()
            let notify = notifyServices.first { key in
                guard let reducedName, key.hasPrefix("mobile_app_") else { return false }
                return String(key.dropFirst("mobile_app_".count)).replacingOccurrences(of: "_", with: "") == reducedName
            }.map { "notify." + $0 }
            people.append(.init(id: id, person: e.entityID, notify: notify, wakes: !e["user_id"].isNull, legacy_key: nil, private_sources: [], builder_desk: false))
        }
        let agendaIDs = Set(agenda.map(\.entityID))
        let wakeCalendars = domain("calendar").filter { e in hinted(e.entityID, "wake_rule_calendars") || (agendaIDs.contains(e.entityID) && (firstNames.contains { name(e).contains($0) } || matches(name(e), "family|home|shared|household"))) }.sorted { a, b in
            let av = unavailable(a) + (hinted(a.entityID, "wake_rule_calendars") ? 100 : 0), bv = unavailable(b) + (hinted(b.entityID, "wake_rule_calendars") ? 100 : 0)
            return av == bv ? a.entityID < b.entityID : av > bv
        }
        output["wake_rule_calendars"] = fixed(ids(wakeCalendars), wakeCalendars.isEmpty ? "none" : "high")
        output["wake_rule_due"] = fixed(.bool(due.contains { $0.domain == "calendar" }))
        output["vacuum"] = single(domain("vacuum").map { candidate($0.entityID, 60 + unavailable($0), role: "vacuum") })
        let vacuum = output["vacuum"]!.pick.string
        output["vacuum_map"] = derived(paired(vacuum, nil, "map", domain: "image"), role: "vacuum_map", domain: "image")
        let cameras = domain("camera").sorted { a, b in
            let av = unavailable(a) + (hinted(a.entityID, "cameras") ? 100 : 0), bv = unavailable(b) + (hinted(b.entityID, "cameras") ? 100 : 0)
            return av == bv ? a.entityID < b.entityID : av > bv
        }.map { e -> JSONValue in
            let rules = [("front", "front|door|porch|entry|doorbell"), ("drive", "drive|garage|car"), ("yard", "back|yard|garden|patio|side"), ("indoor", "living|kitchen|nursery|baby|indoor|room|hall|office|bedroom|den")]
            let slot = rules.first { matches(name(e), $0.1) }?.0 ?? "other"
            let battery = ["eufy_security", "ring", "blink", "aarlo"].contains(platform(e)) || eligible.contains { $0.domain == "sensor" && $0["device_class"].string == "battery" && r.sameDevice(e.entityID, $0.entityID) }
            return ["entity": .string(e.entityID), "slot": .string(slot), "last_event": paired(e.entityID, nil, "event|snapshot", domain: "image").map(JSONValue.string) ?? .null, "battery": .bool(battery)]
        }
        output["cameras"] = fixed(.array(cameras), cameras.isEmpty ? "none" : "low")
        output["doorbell"] = single(eligible.compactMap { e in
            let score: Int
            if e.domain == "event" && e["device_class"].string == "doorbell" { score = 70 }
            else if e.domain == "binary_sensor" && matches(name(e), "ding|doorbell") { score = 50 }
            else if e.domain == "camera" && matches(name(e), "doorbell") { score = 40 }
            else if ["event", "binary_sensor", "camera"].contains(e.domain) && hinted(e.entityID, "doorbell") { score = 0 }
            else { return nil }
            return candidate(e.entityID, score + unavailable(e), e.domain == "event" ? [reason("doorbell_event")] : [], role: "doorbell")
        })
        output["security"] = single(domain("alarm_control_panel").map { candidate($0.entityID, 60 + unavailable($0), role: "security") })
        let ip: Set<String> = ["braviatv", "webostv", "samsungtv", "vizio", "philips_js"]
        let tvs = domain("media_player").filter { hinted($0.entityID, "tvs") || $0["device_class"].string == "tv" || ip.contains(platform($0)) || ["androidtv_remote", "androidtv"].contains(platform($0)) }
        var pickedTVs: [JSONValue] = []
        let groups = Dictionary(grouping: tvs) { r.area(of: $0.entityID) ?? $0.entityID }
        for area in groups.keys.sorted(by: { a, b in
            let aa = groups[a]!.first.flatMap { r.area(of: $0.entityID) }, ba = groups[b]!.first.flatMap { r.area(of: $0.entityID) }
            if (aa == nil) != (ba == nil) { return aa != nil }; return a < b
        }) {
            let hints = groups[area]!.filter { hinted($0.entityID, "tvs") }.sorted { $0.entityID < $1.entityID }
            let selected = hints.isEmpty ? [groups[area]!.sorted { a, b in ip.contains(platform(a)) == ip.contains(platform(b)) ? a.entityID < b.entityID : ip.contains(platform(a)) }.first!] : hints
            for tv in selected {
            let a = r.area(of: tv.entityID)
            let remote = domain("remote").first { r.sameDevice(tv.entityID, $0.entityID) } ?? domain("remote").first { a != nil && r.area(of: $0.entityID) == a }
            let streamer = domain("media_player").first { e in e.entityID != tv.entityID && (a.map { r.area(of: e.entityID) == $0 } ?? r.sameDevice(tv.entityID, e.entityID)) && ((platform(e) == "apple_tv" && matches(model(e), "apple tv")) || (["cast", "androidtv"].contains(platform(e)) && matches(model(e), "chromecast|google tv|shield|fire tv"))) }
            var extras: [JSONValue] = []
            if platform(tv) == "braviatv" { extras.append("bravia_picture_off") }
            if remote.map({ platform($0) == "androidtv_remote" }) == true { extras.append("bring_to_front") }
            pickedTVs.append(["media_player": .string(tv.entityID), "remote": remote.map { .string($0.entityID) } ?? .null, "streamer": streamer.map { .string($0.entityID) } ?? .null, "area": a.map(JSONValue.string) ?? .null, "extras": .array(extras)])
        }
        }
        output["tvs"] = fixed(.array(pickedTVs), pickedTVs.isEmpty ? "none" : pickedTVs.contains { $0["area"].isNull } ? "low" : "high")
        output["ai"] = fixed(.null, domain("ai_task").isEmpty ? "none" : "low")
        output["hidden"] = fixed([])
        var config = Roles.empty
        config.home.name = locationName
        config.people = people
        config.rooms = areas.map { .init(area: $0, kind: kind($0)) }
        config.roles = try! JSONDecoder().decode(Roles.Bindings.self, from: JSONValue.object(output.mapValues(\.pick)).data)
        config.modules.launch_alarm = true; config.modules.goodnight = true; config.modules.space = true; config.modules.countdowns = true
        config.modules.weather = true; config.modules.room_sensors = !indoor.isEmpty
        config.modules.cameras = !cameras.isEmpty; config.modules.vacuum = vacuum != nil
        let lists = ["lights": eligible.filter { ["light", "switch"].contains($0.domain) && ($0.domain == "light" || $0["device_class"].string == "outlet") }.map(\.entityID), "scenes": domain("scene").map(\.entityID), "speakers": domain("media_player").filter { bit($0, 4) && bit($0, 512) && $0["device_class"].string != "tv" }.map(\.entityID)]
        let twelveCountries: Set<String> = ["US", "CA", "AU", "NZ", "PH", "IN", "PK", "EG", "SA"]
        let imperial = ["imperial", "us_customary"].contains(haConfig["unit_system"].string ?? "") || haConfig["unit_system"]["temperature"].string == "°F"
        let defaults: JSONValue = ["time_format": .string(twelveCountries.contains(haConfig["country"].string ?? "") ? "12h" : "24h"), "units": .string(imperial ? "imperial" : "metric")]
        return Result(config: config, roles: output, peopleAsk: people.count >= 2, defaults: defaults, source: LocalRolesSource(config: config, lists: lists))
    }
}
