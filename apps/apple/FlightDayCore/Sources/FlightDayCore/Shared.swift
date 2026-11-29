import Foundation
import Security

/// Storage shared between an app and its extensions (widgets, Top Shelf, complications).
/// The App Group id comes from the bundle's Info.plist (`FlightDayAppGroup`) so nothing is hard-wired; when it is
/// missing (ad-hoc builds) everything falls back to the process's own container and still works, just unshared.
public enum SharedContainer {
    public static let groupID: String? = {
        guard let g = Bundle.main.object(forInfoDictionaryKey: "FlightDayAppGroup") as? String, !g.isEmpty, !g.contains("$(") else { return nil }
        return g
    }()

    public static let baseURL: URL = {
        let fm = FileManager.default
        var base: URL?
        if let groupID { base = fm.containerURL(forSecurityApplicationGroupIdentifier: groupID)?.appendingPathComponent("Library/Caches", isDirectory: true) }
        let url = (base ?? fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]).appendingPathComponent("OmarchyWall", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    public nonisolated(unsafe) static let defaults: UserDefaults = groupID.flatMap { UserDefaults(suiteName: $0) } ?? .standard

    public static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let d = defaults.data(forKey: DemoHouse.cachePrefix + key) else { return nil }
        return try? JSONDecoder().decode(type, from: d)
    }
    public static func save<T: Encodable>(_ value: T, key: String) {
        if let d = try? JSONEncoder().encode(value) { defaults.set(d, forKey: DemoHouse.cachePrefix + key) }
    }
}

/// Legacy items can synchronize. Current screen/person connections use the device-only helpers below.
/// Nothing ever falls back to a plain file.
public enum Keychain {
    static let service = "com.collincraig.omarchywall"

    static let accessGroup: String? = {
        guard let g = Bundle.main.object(forInfoDictionaryKey: "FlightDayKeychainGroup") as? String, !g.isEmpty, !g.contains("$("), !g.hasPrefix(".") else { return nil }
        return g
    }()

    private static func base(_ key: String, modern: Bool) -> [CFString: Any] {
        var q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key]
        if modern {
            q[kSecUseDataProtectionKeychain] = true
            q[kSecAttrSynchronizable] = kSecAttrSynchronizableAny
            if let accessGroup { q[kSecAttrAccessGroup] = accessGroup }
        }
        return q
    }

    @discardableResult
    public static func set(_ data: Data?, for key: String) -> Bool {
        for modern in [true, false] {
            SecItemDelete(base(key, modern: modern) as CFDictionary)
        }
        guard let data else { return true }
        // Preferred: data-protection keychain, shared access group, iCloud-synced.
        var q = base(key, modern: true)
        q[kSecAttrSynchronizable] = true
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        q[kSecValueData] = data
        if SecItemAdd(q as CFDictionary, nil) == errSecSuccess { return true }
        // Same, without the access group (group entitlement missing).
        q[kSecAttrAccessGroup] = nil
        if SecItemAdd(q as CFDictionary, nil) == errSecSuccess { return true }
        // Last resort (unsigned macOS builds): the login keychain, not synced.
        var legacy = base(key, modern: false)
        legacy[kSecValueData] = data
        return SecItemAdd(legacy as CFDictionary, nil) == errSecSuccess
    }

    // MARK: This device only (never synced)

    static func localBase(_ key: String, group: Bool) -> [CFString: Any] {
        var q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service + ".device", kSecAttrAccount: key,
                                  kSecUseDataProtectionKeychain: true, kSecAttrSynchronizable: false]
        if group, let accessGroup { q[kSecAttrAccessGroup] = accessGroup }
        return q
    }

    static func deviceWriteQuery(_ key: String, group: Bool) -> [CFString: Any] {
        var query = localBase(key, group: group)
        query[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return query
    }
    /// A value that belongs to this one device: kept out of iCloud Keychain, and — unlike the app's files — still there
    /// after the app is deleted and installed again.
    public static func deviceString(_ key: String) -> String? {
        for group in [true, false] {
            var q = localBase(key, group: group)
            q[kSecReturnData] = true
            q[kSecMatchLimit] = kSecMatchLimitOne
            var out: CFTypeRef?
            if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data, let s = String(data: d, encoding: .utf8), !s.isEmpty { return s }
        }
        return nil
    }

    @discardableResult
    public static func setDeviceString(_ value: String, for key: String) -> Bool {
        for group in [true, false] {
            SecItemDelete(localBase(key, group: group) as CFDictionary)
            var q = deviceWriteQuery(key, group: group)
            q[kSecValueData] = Data(value.utf8)
            if SecItemAdd(q as CFDictionary, nil) == errSecSuccess { return true }
        }
        return false
    }

    /// Presence is checked separately from decoding so locked or corrupt device items fail closed.
    public static func hasDeviceItem(_ key: String) -> Bool {
        for group in [true, false] {
            var query = localBase(key, group: group); query[kSecMatchLimit] = kSecMatchLimitOne
            let status = SecItemCopyMatching(query as CFDictionary, nil)
            if status == errSecSuccess || status == errSecInteractionNotAllowed || status == errSecAuthFailed { return true }
        }
        return false
    }
    /// Replace an existing device item in place; a failed write retains the old bytes.
    public static func updateDeviceString(_ value: String, for key: String) -> Bool {
        for group in [true, false] {
            let status = SecItemUpdate(localBase(key, group: group) as CFDictionary, [kSecValueData: Data(value.utf8)] as CFDictionary)
            if status == errSecSuccess { return true }
            if status == errSecInteractionNotAllowed || status == errSecAuthFailed { return false }
        }
        return false
    }
    public static func removeDeviceItem(_ key: String) {
        for group in [true, false] { SecItemDelete(localBase(key, group: group) as CFDictionary) }
    }
    public static func createDeviceString(_ value: String, for key: String) -> Bool {
        guard !hasDeviceItem(key) else { return false }
        for group in [true, false] {
            var query = deviceWriteQuery(key, group: group)
            query[kSecValueData] = Data(value.utf8)
            let status = SecItemAdd(query as CFDictionary, nil)
            if status == errSecSuccess { return true }
            if status == errSecDuplicateItem { return false }
        }
        return false
    }

    /// Fail closed on locked, corrupt, inaccessible, and legacy connection items.
    public static var hasLegacyConnection: Bool { !legacyAllowsFirstRun }
    private static var legacyAllowsFirstRun: Bool {
        for modern in [true, false] {
            var query = base("connection.v1", modern: modern)
            query[kSecMatchLimit] = kSecMatchLimitOne
            let status = SecItemCopyMatching(query as CFDictionary, nil)
            if status != errSecItemNotFound { return false }
            if modern, accessGroup != nil {
                query[kSecAttrAccessGroup] = nil
                if SecItemCopyMatching(query as CFDictionary, nil) != errSecItemNotFound { return false }
            }
        }
        return true
    }
    static func legacyConnectionDeletionQueries() -> [[CFString: Any]] {
        var queries: [[CFString: Any]] = []
        for modern in [true, false] {
            var query = base("connection.v1", modern: modern); queries.append(query)
            if modern, accessGroup != nil { query[kSecAttrAccessGroup] = nil; queries.append(query) }
        }
        return queries
    }
    static func eraseLegacyConnection() -> Bool {
        for query in legacyConnectionDeletionQueries() {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { return false }
        }
        return !hasLegacyConnection
    }
    public static var allowsFirstRun: Bool { !hasDeviceItem(ConnectionConfig.deviceKeychainKey) && legacyAllowsFirstRun }
    /// Atomic create only: unlike normal Settings saves, first run can never delete an existing item.
    public static func createFirstConnection(_ data: Data) -> Bool {
        guard allowsFirstRun, !DemoHouse.enabled, ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1" else { return false }
        guard let value = String(data: data, encoding: .utf8) else { return false }
        return createDeviceString(value, for: ConnectionConfig.deviceKeychainKey)
    }

    public static func get(_ key: String) -> Data? {
        for modern in [true, false] {
            var q = base(key, modern: modern)
            q[kSecReturnData] = true
            q[kSecMatchLimit] = kSecMatchLimitOne
            var out: CFTypeRef?
            if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data { return d }
            if modern, accessGroup != nil {
                q[kSecAttrAccessGroup] = nil
                if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data { return d }
            }
        }
        return nil
    }
}

/// Everything a device needs to reach its configured services. Stored as one Keychain item so URL and token travel together.
public struct ConnectionConfig: Codable, Sendable, Equatable {
    public var haURL: String
    public var haToken: String
    public var oauthRefreshToken: String? = nil
    public var usageURL: String
    public var wallhubURL: String
    /// Bearer token for `PUT /v1/prefs` on wallhub (reads need none).
    public var wallhubToken: String
    public var homeLatitude: Double?
    public var homeLongitude: Double?
    public var nasaKey: String
    public var haMode: HAConnection.Mode
    public var pairedScreen: Bool

    public static let defaultHAURL = ""

    public init(haURL: String = ConnectionConfig.defaultHAURL, haToken: String = "", usageURL: String = "", wallhubURL: String = Hub.defaultURL, wallhubToken: String = "",
                homeLatitude: Double? = nil, homeLongitude: Double? = nil, nasaKey: String = "", haMode: HAConnection.Mode = .automatic, pairedScreen: Bool = false) {
        self.haURL = haURL; self.haToken = haToken; self.usageURL = usageURL; self.wallhubURL = wallhubURL; self.wallhubToken = wallhubToken
        self.homeLatitude = homeLatitude; self.homeLongitude = homeLongitude; self.nasaKey = nasaKey
        self.haMode = haMode; self.pairedScreen = pairedScreen
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        haURL = try c.decodeIfPresent(String.self, forKey: .haURL) ?? Self.defaultHAURL
        haToken = try c.decodeIfPresent(String.self, forKey: .haToken) ?? ""
        oauthRefreshToken = try c.decodeIfPresent(String.self, forKey: .oauthRefreshToken)
        usageURL = try c.decodeIfPresent(String.self, forKey: .usageURL) ?? ""
        wallhubURL = try c.decodeIfPresent(String.self, forKey: .wallhubURL) ?? Hub.defaultURL
        wallhubToken = try c.decodeIfPresent(String.self, forKey: .wallhubToken) ?? ""
        homeLatitude = try c.decodeIfPresent(Double.self, forKey: .homeLatitude)
        homeLongitude = try c.decodeIfPresent(Double.self, forKey: .homeLongitude)
        nasaKey = try c.decodeIfPresent(String.self, forKey: .nasaKey) ?? ""
        // A connection saved by the pre-v3 app is an explicit legacy house connection. New setup defaults to discovery.
        haMode = try c.decodeIfPresent(HAConnection.Mode.self, forKey: .haMode) ?? .automatic
        pairedScreen = try c.decodeIfPresent(Bool.self, forKey: .pairedScreen) ?? false
    }

    static let keychainKey = "connection.v1" // read-only legacy fallback; retired locally only at final
    static let deviceKeychainKey = "flightday.connection.v2"
    static func stored(localPresent: Bool, local: Data?, legacy: Data?) -> ConnectionConfig? {
        let bytes = localPresent ? local : legacy
        return bytes.flatMap { try? JSONDecoder().decode(ConnectionConfig.self, from: $0) }
    }

    private static func persisted() -> ConnectionConfig {
        #if os(tvOS)
        if TelevisionConnectionStore.recovery != nil {
            return ConnectionConfig(haURL: TelevisionConnectionStore.recoveryURL ?? "", haToken: "", wallhubURL: "", haMode: .v3, pairedScreen: true)
        }
        if TelevisionConnectionStore.hasConnection {
            let stored = TelevisionConnectionStore.load() ?? ConnectionConfig(haURL: "", haToken: "", wallhubURL: "")
            return KeychainTelevisionRotationVault.confirmedConfiguration(over: stored)
        }
        #endif
        let localPresent = Keychain.hasDeviceItem(deviceKeychainKey)
        let local = Keychain.deviceString(deviceKeychainKey).flatMap { $0.data(using: .utf8) }
        let stored = Self.stored(localPresent: localPresent, local: local, legacy: localPresent ? nil : Keychain.get(keychainKey)) ?? ConnectionConfig(haURL: "", haToken: "")
        #if os(tvOS)
        return KeychainTelevisionRotationVault.confirmedConfiguration(over: stored)
        #else
        return stored
        #endif
    }
    public static func load() -> ConnectionConfig {
        if DemoHouse.enabled { return DemoHouse.config }
        if PlatformSetupPolicy.recorded { return ConnectionConfig(haURL: "", haToken: "", wallhubURL: "") }
        let value = persisted(), env = ProcessInfo.processInfo.environment
        return env["OMARCHY_CAPTURE_READ_ONLY"] == "1" ? value.applyingEnvironment(env) : value
    }

    @discardableResult
    public func save() -> Bool {
        guard !DemoHouse.enabled, haURL != DemoHouse.connection.baseURL.absoluteString, ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] != "1" else { return false }
        guard let d = try? JSONEncoder().encode(self), let text = String(data: d, encoding: .utf8) else { return false }
        Hub.configure(wallhubURL)
        #if os(tvOS)
        if pairedScreen || TelevisionConnectionStore.hasConnection { return pairedScreen ? TelevisionConnectionStore.saveRotated(self) : TelevisionConnectionStore.replace(self) }
        return Keychain.hasDeviceItem(Self.deviceKeychainKey) ? Keychain.updateDeviceString(text, for: Self.deviceKeychainKey) : Keychain.createDeviceString(text, for: Self.deviceKeychainKey)
        #else
        return Keychain.hasDeviceItem(Self.deviceKeychainKey) ? Keychain.updateDeviceString(text, for: Self.deviceKeychainKey) : Keychain.createDeviceString(text, for: Self.deviceKeychainKey)
        #endif
    }

    public var ha: HAConnection? {
        let trimmed = haURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !haToken.isEmpty, let u = URL(string: trimmed), u.scheme?.hasPrefix("http") == true, u.host != nil else { return nil }
        return HAConnection(baseURL: u, token: haToken.trimmingCharacters(in: .whitespacesAndNewlines), mode: haMode, pairedScreen: pairedScreen, oauthRefreshToken: oauthRefreshToken)
    }
    public var home: GeoPoint? {
        guard let homeLatitude, let homeLongitude else { return nil }
        return GeoPoint(latitude: homeLatitude, longitude: homeLongitude)
    }

    /// Provisioning without touching source: values passed in the launch environment are written to the Keychain once.
    /// `xcrun simctl launch --setenv` / `devicectl … --environment-variables` / an Xcode scheme can all supply them.
    @discardableResult
    public static func provisionFromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard !DemoHouse.enabled, !PlatformSetupPolicy.recorded, env["OMARCHY_CAPTURE_READ_ONLY"] != "1" else { return false }
        let before = persisted(), value = before.applyingEnvironment(env)
        guard value != before else { return false }
        return value.save()
    }

    /// Capture overrides are transient; normal provisioning explicitly saves this same transformation.
    public func applyingEnvironment(_ env: [String: String]) -> ConnectionConfig {
        var c = self
        if let v = env["OMARCHY_HA_URL"], !v.isEmpty { c.haURL = v }
        if let v = env["OMARCHY_HA_TOKEN"], !v.isEmpty { c.haToken = v }
        if let v = env["OMARCHY_USAGE_URL"], !v.isEmpty { c.usageURL = v }
        if let v = env["OMARCHY_WALLHUB_URL"], !v.isEmpty { c.wallhubURL = v }
        if let v = env["OMARCHY_WALLHUB_TOKEN"], !v.isEmpty { c.wallhubToken = v }
        if let v = env["OMARCHY_NASA_KEY"], !v.isEmpty { c.nasaKey = v }
        if let la = env["OMARCHY_HOME_LAT"].flatMap(Double.init), let lo = env["OMARCHY_HOME_LON"].flatMap(Double.init) {
            c.homeLatitude = la; c.homeLongitude = lo
        }
        return c
    }

    /// Parses `omarchywall://configure?ha_url=…&token=…&usage_url=…&lat=…&lon=…`. The caller must confirm with the user before saving.
    /// Public builds have no configure link: this returns nil for every URL, so a link can never change the saved connection.
    public func applying(configureURL url: URL) -> ConnectionConfig? {
        return nil
    }

    /// A configure link as the House confirm screen shows it. Public builds return nil, so no link is ever waiting.
    /// The link is refused when it changes nothing, or when an address it sets cannot be written out in full.
    public func connectionLink(_ url: URL) -> ConnectionLinkProposal? {
        return nil
    }
}

/// A `omarchywall://configure` link waiting for an answer on the House confirm screen. Public builds never create one.
public struct ConnectionLinkProposal: Identifiable, Equatable, Sendable {
    public enum Choice: Sendable { case cancel, apply }
    /// One address the link sets, written out in full (scheme, host and port) so the confirm screen hides nothing.
    public struct Address: Equatable, Sendable {
        public let service: String
        public let url: String
        public let changed: Bool
        /// The link moves this service to another host and brings no token of its own, so the saved token would be sent there.
        public let reusesSavedToken: Bool
        public let bringsToken: Bool
    }
    public let id: UUID
    public let current: ConnectionConfig
    public let proposed: ConnectionConfig
    public let addresses: [Address]
    public let otherChanges: [String]
    /// Cancel is the safe answer. It is the screen's default action, and dismissing the screen also means Cancel.
    public static let defaultChoice = Choice.cancel

    public init(current: ConnectionConfig, proposed: ConnectionConfig, addresses: [Address], otherChanges: [String]) {
        id = UUID(); self.current = current; self.proposed = proposed; self.addresses = addresses; self.otherChanges = otherChanges
    }

    public var sendsSavedTokenToNewHost: Bool { addresses.contains(where: \.reusesSavedToken) }

    /// What to save for an answer: nothing on Cancel, and nothing when the saved settings changed after the link arrived.
    public func resolve(_ choice: Choice, current now: ConnectionConfig) -> ConnectionConfig? {
        guard choice == .apply, now == current else { return nil }
        return proposed
    }

    /// `scheme://host:port`, with the default port written out. nil for anything but a plain http(s) address.
    public static func origin(_ raw: String) -> String? { parts(raw).map { "\($0.scheme)://\($0.host):\($0.port)" } }
    /// The origin plus any path. User info, query and fragment are refused rather than shown.
    public static func fullAddress(_ raw: String) -> String? { parts(raw).map { "\($0.scheme)://\($0.host):\($0.port)\($0.path)" } }
    private static func parts(_ raw: String) -> (scheme: String, host: String, port: Int, path: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let c = URLComponents(string: trimmed), let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              var host = c.host?.lowercased(), !host.isEmpty,
              host.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-.:[]".unicodeScalars.contains($0)) })
        else { return nil }
        if host.contains(":") && !host.hasPrefix("[") { host = "[\(host)]" }
        return (scheme, host, c.port ?? (scheme == "https" ? 443 : 80), c.percentEncodedPath)
    }
}

public struct HAConnection: Sendable, Equatable {
    public enum Mode: String, Codable, Sendable { case automatic, v3, legacyV2 }
    public var baseURL: URL
    public var token: String
    public var mode: Mode
    public var pairedScreen: Bool
    public var oauthRefreshToken: String?
    public init(baseURL: URL, token: String, mode: Mode = .automatic, pairedScreen: Bool = false, oauthRefreshToken: String? = nil) {
        self.baseURL = baseURL; self.token = token; self.mode = mode; self.pairedScreen = pairedScreen; self.oauthRefreshToken = oauthRefreshToken
    }
}
