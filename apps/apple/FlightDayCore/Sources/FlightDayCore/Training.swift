import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Calendar-only countdown and a fixed public-app route. No study data is requested or shared.
public enum Training {
    public static let continueURL = URL(string: "morrowdock-public://play/today")!
    @MainActor public static var isInstalled: Bool {
        #if os(iOS)
        UIApplication.shared.canOpenURL(continueURL)
        #elseif os(macOS)
        NSWorkspace.shared.urlForApplication(toOpen: continueURL) != nil
        #else
        false
        #endif
    }
    public static func daysUntilTest(now: Date = .now, calendar: Calendar = ClockPreferences.shared.calendar) -> Int? {
        RolesStore.current.countdowns.compactMap { $0.days(now: now, calendar: calendar) }.first
    }

    /// Due next uses the fixed public route or the school calendar item's own web page.
    public static func dueURL(itemURL: URL?, installed: Bool) -> URL? {
        if installed { return continueURL }
        guard let itemURL, ["http", "https"].contains(itemURL.scheme?.lowercased() ?? "") else { return nil }
        return itemURL
    }

    public static func allows(_ url: URL) -> Bool { url.absoluteString == continueURL.absoluteString }
}

extension Roles.Countdown {
    public func days(now: Date, calendar: Calendar = ClockPreferences.shared.calendar) -> Int? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = calendar; f.timeZone = calendar.timeZone; f.dateFormat = "yyyy-MM-dd"; f.isLenient = false
        guard let target = f.date(from: date), let n = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: target)).day, n > 0 else { return nil }
        return n
    }
    public func line(now: Date, calendar: Calendar = ClockPreferences.shared.calendar) -> String? {
        days(now: now, calendar: calendar).map { title + " in \($0) " + ($0 == 1 ? "day" : "days") }
    }
}
