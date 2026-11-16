import Foundation

/// Additive v3 model fields for FE-A11. Unknown integrations/status values remain visible and inspectable.
public struct FlightDayModel: Sendable {
    public let raw: JSONValue
    public init(_ raw: JSONValue) { self.raw = raw }
    /// Caller-projected controls. Empty or missing metadata never expands a screen delivery.
    public var hasEntityInfo: Bool { if case .object = raw["entity_info"] { return true }; return false }
    public var entityInfo: [String: EntityInfo] { raw["entity_info"].object.compactMapValues(EntityInfo.init) }
    public struct EntityInfo: Sendable, Equatable {
        public let name: String?
        public let domain: String?
        public let areaID: String?
        /// Integration domain, also the adapter key. Never inferred from a product name.
        public let platform: String?
        public let controllable: Bool
        public let reason: String?
        public let sceneOpaque: Bool?
        init?(_ value: JSONValue) {
            guard case .bool(let controllable) = value["controllable"] else { return nil }
            self.controllable = controllable
            name = value["name"].string; domain = value["domain"].string
            areaID = value["area_id"].string; platform = value["platform"].string
            reason = value["reason"].string; sceneOpaque = value["scene"]["opaque"].bool
        }
    }
    public func canControlEntity(_ id: String, pairedScreen: Bool) -> Bool {
        guard pairedScreen else { return true }
        return entityInfo[id]?.controllable == true
    }
    public func controlExplanation(_ id: String) -> String {
        entityInfo[id]?.reason == "scene_opaque" ? "Run this scene from Home Assistant" : "View only on this screen"
    }
    /// Registry-shaped adapter for existing area/platform consumers, with no HA registry request.
    public var entityRegistry: RoleRegistry {
        let rows: [JSONValue] = entityInfo.sorted { $0.key < $1.key }.map { entry in
            let id = entry.key, info = entry.value
            return ["entity_id": .string(id), "name": info.name.map(JSONValue.string) ?? .null,
                    "area_id": info.areaID.map(JSONValue.string) ?? .null,
                    "platform": info.platform.map(JSONValue.string) ?? .null]
        }
        let areas: [JSONValue] = Set(entityInfo.values.compactMap(\.areaID)).sorted().map { id in
            ["area_id": .string(id), "name": raw["rooms"][id]["name"].string.map(JSONValue.string) ?? .string(id)]
        }
        return RoleRegistry(entities: rows, devices: [], areas: areas)
    }
    /// Never turn an unprojected raw HA state into a paired-screen device tile.
    public func displayEntities(_ values: [HAEntity], pairedScreen: Bool) -> [HAEntity] {
        values.compactMap { original in
            let info = entityInfo[original.id]
            if pairedScreen && info == nil { return nil }
            var value = original
            if let name = info?.name { value.attributes["friendly_name"] = .string(name) }
            return value
        }
    }
    /// Physical tiles still use displayEntities. Integration-owned settings are explicitly
    /// caller-projected in model.entities and must reach the alarm/Goodnight stores too.
    public func clientStates(_ values: [HAEntity], pairedScreen: Bool) -> [HAEntity] {
        let settings = Set(raw["entities"].object.values.compactMap(\.string))
        var selected = Dictionary(displayEntities(values, pairedScreen: pairedScreen).map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        for value in values where settings.contains(value.id) { selected[value.id] = value }
        return FlightDayKeys.projected(Array(selected.values), model: raw)
    }
    public var integrations: [Integration] { raw["integrations"].array.compactMap(Integration.init) }
    public var lines: [Line] { raw["lines"].array.compactMap(Line.init) }
    public var checks: [Check] { raw["checks"].array.compactMap(Check.init) }
    public struct Integration: Identifiable, Sendable, Equatable {
        public enum Status: String, Sendable { case on, off, needsSetup = "needs_setup", unavailable, error, unknown }
        public let id: String
        public let name: String
        public let kind: String
        public let provider: String
        public let enabled: Bool
        public let status: Status
        public let summary: String
        public let reason: JSONValue
        public let uses: [String]
        public let docs: URL?
        public let lastPostAt: Date?
        public let version: String?
        init?(_ value: JSONValue) {
            guard let id = value["id"].string, let name = value["name"].string else { return nil }
            self.id = id; self.name = name; kind = value["kind"].string ?? "unknown"; provider = value["provider"].string ?? ""
            enabled = value["enabled"].bool ?? false; status = Status(rawValue: value["status"].string ?? "") ?? .unknown
            summary = value["summary"].string ?? ""; reason = value["reason"]; uses = value["uses"].array.compactMap(\.string)
            lastPostAt = value["last_post_at"].date; version = value["version"].string
            docs = value["docs"].url.flatMap { $0.scheme == "https" ? $0 : nil }
        }
    }
    public struct Line: Identifiable, Sendable, Equatable {
        public let source: String
        public let key: String
        public var id: String { source + "/" + key }
        public let text: String
        public let show: [String]
        public let highPriority: Bool
        public let until: Date
        public let postedAt: Date?
        public let person: String?
        public let icon: String?
        init?(_ value: JSONValue) {
            guard let source = value["source"].string, let key = value["key"].string,
                  let text = value["text"].string, let until = value["until"].date else { return nil }
            self.source = source; self.key = key; self.text = Self.plain(text, limit: 80); self.until = until
            show = value["show"].array.compactMap(\.string); highPriority = value["priority"].string == "high"
            postedAt = value["posted_at"].date; person = value["person"].string; icon = value["icon"].string
        }
        static func plain(_ text: String, limit: Int) -> String { String(String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }).trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit)) }
    }
    public struct Check: Identifiable, Sendable, Equatable {
        public let source: String
        public let key: String
        public var id: String { source + "/" + key }
        public let status: String
        public let title: String
        public let detail: String
        public let since: Date?
        public let morning: Bool
        public let action: JSONValue
        public let person: String?
        public let icon: String?
        public var allowedAction: FlightDayCheckAction? { status == "attention" || status == "problem" ? FlightDayCheckAction(action) : nil }
        init?(_ value: JSONValue) {
            guard let source = value["source"].string, let key = value["key"].string, let title = value["title"].string else { return nil }
            self.source = source; self.key = key; self.title = Line.plain(title, limit: 60)
            status = value["status"].string ?? "unknown"; detail = Line.plain(value["detail"].string ?? "", limit: 120)
            since = value["since"].date; morning = value["morning"].bool == true && status == "problem"
            // Actions remain data. FE-A11 routes explicit taps through the client policy, never auto-executes them.
            action = value["action"]; person = value["person"].string; icon = value["icon"].string
        }
    }
    public func visibleLines(on surface: String, now: Date, people: Set<String>? = nil) -> [Line] {
        let disabled = Set(integrations.filter { !$0.enabled }.map(\.id))
        return lines.filter { line in
            !disabled.contains(line.source) && line.until > now && line.show.contains(surface)
            && (line.person == nil || people?.contains(line.person!) == true)
        }.sorted { a, b in a.highPriority != b.highPriority ? a.highPriority : a.id < b.id }
    }
    /// Private checks require an authenticated person, never the briefing crew or a paired screen.
    public func visibleChecks(personID: String?, pairedScreen: Bool) -> [Check] {
        let disabled = Set(integrations.filter { !$0.enabled }.map(\.id))
        return checks.filter { check in
            check.status != "ok" && !disabled.contains(check.source)
                && (check.person == nil || (!pairedScreen && personID != nil && check.person == personID))
        }.sorted { a, b in
            let rank: [String: Int] = ["problem": 0, "attention": 1]
            let left = rank[a.status] ?? 2, right = rank[b.status] ?? 2
            return left != right ? left < right : a.id < b.id
        }
    }
    public func personID(haUserID: String?, pairedScreen: Bool) -> String? {
        guard !pairedScreen, let haUserID else { return nil }
        return raw["people"].object.keys.sorted().first { raw["people"][$0]["user_id"].string == haUserID }
    }

}
