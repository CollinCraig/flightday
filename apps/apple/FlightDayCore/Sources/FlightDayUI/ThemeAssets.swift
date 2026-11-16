import Foundation

public struct SpaceAnniversary: Decodable, Sendable, Equatable {
    public let date: String
    public let year: Int
    public let mission: String
    public let event: String
    public let source: String
    public let sourceURL: URL
    enum CodingKeys: String, CodingKey { case date, year, mission, event, source; case sourceURL = "source_url" }
}

public enum FlightDayThemeAssets {
    public static let anniversaries: [String: SpaceAnniversary?] = {
        guard let url = Bundle.module.url(forResource: "on-this-day", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let days = try? JSONDecoder().decode([String: SpaceAnniversary?].self, from: data) else { return [:] }
        return days
    }()
    public static func anniversary(on date: Date, calendar: Calendar = .current) -> SpaceAnniversary? {
        let key = String(format: "%02d-%02d", calendar.component(.month, from: date), calendar.component(.day, from: date))
        return anniversaries[key] ?? nil
    }
    public static var noticeToneURL: URL? { Bundle.module.url(forResource: "quindar", withExtension: "caf") }
    public static func mayPlayNotice(optedIn: Bool, sleepMode: Bool, bedroom: Bool, quietScreen: Bool,
                                     alarm: Bool, foreground: Bool, connected: Bool, hour: Int) -> Bool {
        optedIn && !sleepMode && !bedroom && !quietScreen && !alarm && foreground && connected && (7..<22).contains(hour)
    }
}
