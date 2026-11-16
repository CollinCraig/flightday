import Foundation

/// How one screen is set up. Edited from the control center (Settings) on any device.
public struct ScreenPrefs: Codable, Sendable, Equatable {
    /// "Living room Apple TV", "Bedroom iPad"…
    public var name: String
    /// Areas this screen offers, in order. Home is always present.
    public var areas: [String]
    /// Home tiles this screen shows, in order.
    public var homeTiles: [String]
    public var nightLook: String
    public var theme: String
    /// Ambient style: still | animated | wallpaper | stream.
    public var ambient: String
    public var wallpaper = WallpaperPreferences()
    public var pauseOnBattery = true
    /// Screen brightness in percent; nil = leave it to the device.
    public var brightness: Int?
    /// What the screen does at night: dim | off | stay_on; nil = the screen's own default.
    public var nightBehavior: String?
    public var nightBrightness: Int?
    public var wakeRoom: String?
    /// Morning verdict, shared through this screen's opaque prefs object.
    public var showGoNoGo: Bool

    public var wakeScreenID: String {
        if let bound = FlightDayIdentity.screenID { return bound }
        let config = RolesStore.current
        let chosen = config.screen(Self.deviceID) ?? wakeRoom.flatMap { area in config.screens.first { $0.area == area } }
        return chosen?.legacy_id ?? chosen?.id ?? Self.deviceID
    }

    public static let allAreas = ["home", "space", "house", "night", "status"]
    public static let allTiles = ["now", "weather", "today", "due", "sleep", "house", "playing", "alerts", "limits"]
    public static func normalizedTiles(_ list: [String]) -> [String] {
        var result: [String] = []
        let legacy = list.contains { ["launch", "scenes", "orbit", "wire", "manifest"].contains($0) || !allTiles.contains($0) }
        for item in list + (legacy ? allTiles : []) {
            let mapped = item == "launch" ? "now" : item == "scenes" ? "house" : item
            if allTiles.contains(mapped), !result.contains(mapped) { result.append(mapped) }
        }
        result.removeAll { $0 == "now" }
        return ["now"] + result
    }
    public static func tileLabel(_ id: String) -> String {
        switch id {
        case "now": "Clock & next up"
        case "weather": "Weather"
        case "today": "Today"
        case "due": "Due next"
        case "sleep": "Sleep & Wake"
        case "house": "Scenes & lights"
        case "playing": "Now playing"
        case "alerts": "Alerts"
        case "limits": "Plan limits"
        case "orbit": "Orbit globe"
        case "wire": "News wire"
        case "manifest": "Launch manifest"
        default: id.capitalized
        }
    }

    public init(name: String = ScreenPrefs.defaultName, areas: [String] = ScreenPrefs.allAreas, homeTiles: [String] = ScreenPrefs.allTiles,
                nightLook: String = "black", theme: String = "tokyo-night", ambient: String = "still",
                brightness: Int? = nil, nightBehavior: String? = nil, nightBrightness: Int? = nil, showGoNoGo: Bool = true) {
        self.name = name; self.areas = areas; self.homeTiles = Self.normalizedTiles(homeTiles); self.nightLook = nightLook; self.theme = theme
        self.ambient = ambient == "live" ? "stream" : ambient; self.brightness = brightness; self.nightBehavior = nightBehavior; self.nightBrightness = nightBrightness; self.showGoNoGo = showGoNoGo
    }

    /// Only the fields that differ from `old`, as a merge-patch object (a cleared optional becomes null).
    /// Sending just the difference means settings another client added to this screen are never wiped.
    public func changes(from old: ScreenPrefs?) -> [String: JSONValue] {
        func obj(_ p: ScreenPrefs?) -> [String: JSONValue] {
            guard let p, let d = try? JSONEncoder().encode(p), let v = try? JSONValue.parse(d) else { return [:] }
            return v.object.filter { $0.key != "wakeRoom" }
        }
        let a = obj(old), b = obj(self)
        var out: [String: JSONValue] = [:]
        for (k, v) in b where a[k] != v { out[k] = v }
        for k in a.keys where b[k] == nil { out[k] = .null }
        return out
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? Self.defaultName
        areas = try c.decodeIfPresent([String].self, forKey: .areas) ?? Self.allAreas
        homeTiles = Self.normalizedTiles(try c.decodeIfPresent([String].self, forKey: .homeTiles) ?? Self.allTiles)
        nightLook = try c.decodeIfPresent(String.self, forKey: .nightLook) ?? "black"
        theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? "tokyo-night"
        if let legacy = try? c.decode(String.self, forKey: .ambient) {
            ambient = legacy == "live" ? "stream" : legacy
        } else if let value = try c.decodeIfPresent(AmbientWire.self, forKey: .ambient) {
            ambient = value.mode == "live" ? "stream" : value.mode
            wallpaper = value.wallpaper ?? WallpaperPreferences()
            pauseOnBattery = value.pause_on_battery ?? true
        } else { ambient = "still" }
        brightness = try c.decodeIfPresent(Int.self, forKey: .brightness)
        nightBehavior = try c.decodeIfPresent(String.self, forKey: .nightBehavior)
        nightBrightness = try c.decodeIfPresent(Int.self, forKey: .nightBrightness)
        wakeRoom = try c.decodeIfPresent(String.self, forKey: .wakeRoom)
        showGoNoGo = try c.decodeIfPresent(Bool.self, forKey: .showGoNoGo) ?? true
    }

    private enum CodingKeys: String, CodingKey {
        case name, areas, homeTiles, nightLook, theme, ambient, brightness, nightBehavior, nightBrightness, wakeRoom, showGoNoGo
    }
    private struct AmbientWire: Codable {
        var mode: String
        var wallpaper: WallpaperPreferences?
        var pause_on_battery: Bool?
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name); try c.encode(areas, forKey: .areas)
        try c.encode(homeTiles, forKey: .homeTiles); try c.encode(nightLook, forKey: .nightLook)
        try c.encode(theme, forKey: .theme)
        try c.encode(AmbientWire(mode: ambient == "live" ? "stream" : ambient, wallpaper: wallpaper, pause_on_battery: pauseOnBattery), forKey: .ambient)
        try c.encodeIfPresent(brightness, forKey: .brightness); try c.encodeIfPresent(nightBehavior, forKey: .nightBehavior)
        try c.encodeIfPresent(nightBrightness, forKey: .nightBrightness); try c.encodeIfPresent(wakeRoom, forKey: .wakeRoom)
        try c.encode(showGoNoGo, forKey: .showGoNoGo)
    }

    /// A stable id for this install (not tied to the person or the hardware serial).
    /// This install's id in wallhub's `screens`. It lives in the Keychain (this device only, not synced), so deleting and
    /// reinstalling the app — or a TestFlight update that resets its files — comes back as the same screen instead of
    /// adding another one. An id already in use from before this change is adopted rather than replaced.
    public static let deviceID: String = resolveDeviceID(keychain: Keychain.deviceString("screen.id"), stored: SharedContainer.defaults.string(forKey: "screen.id")) { id in
        Keychain.setDeviceString(id, for: "screen.id")
        SharedContainer.defaults.set(id, forKey: "screen.id")
    }

    /// Keychain first, then the id saved with the app's files, then a new one; `save` is called whenever the two stores
    /// are not already in agreement.
    static func resolveDeviceID(keychain: String?, stored: String?, make: () -> String = { UUID().uuidString.lowercased() }, save: (String) -> Void) -> String {
        let id = keychain ?? stored ?? make()
        if keychain != id || stored != id { save(id) }
        return id
    }

    /// Simulators are not screens in the house: they never add themselves to the shared list.
    public static var registersWithHub: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }

    public static var defaultName: String {
        #if os(tvOS)
        "Apple TV"
        #elseif os(watchOS)
        "Apple Watch"
        #elseif os(macOS)
        "Mac"
        #else
        "iPhone / iPad"
        #endif
    }

    public static func load() -> ScreenPrefs {
        var p = SharedContainer.load(ScreenPrefs.self, key: "screen.prefs") ?? ScreenPrefs()
        // Earlier builds kept theme and night look as separate keys.
        if SharedContainer.defaults.data(forKey: "screen.prefs") == nil {
            p.theme = SharedContainer.defaults.string(forKey: "theme") ?? p.theme
            p.nightLook = SharedContainer.defaults.string(forKey: "night.look") ?? p.nightLook
        }
        return p
    }

    public func save() {
        SharedContainer.save(self, key: "screen.prefs")
        SharedContainer.defaults.set(theme, forKey: "theme")
        SharedContainer.defaults.set(nightLook, forKey: "night.look")
    }

    /// Areas in order, always starting with Home.
    public var visibleAreas: [String] { ["home"] + areas.filter { $0 != "home" && Self.allAreas.contains($0) } }

    public mutating func toggleArea(_ id: String) {
        guard id != "home" else { return }
        if areas.contains(id) { areas.removeAll { $0 == id } } else { areas = Self.allAreas.filter { areas.contains($0) || $0 == id } }
    }
    public mutating func toggleTile(_ id: String) {
        guard id != "now" else { return }
        if homeTiles.contains(id) { homeTiles.removeAll { $0 == id } } else { homeTiles.append(id) }
    }
    public mutating func moveTile(_ id: String, by delta: Int) {
        guard let i = homeTiles.firstIndex(of: id), homeTiles.indices.contains(i + delta) else { return }
        homeTiles.swapAt(i, i + delta)
    }
}
