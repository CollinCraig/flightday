import Foundation
import Testing
import FlightDayUI

@Suite struct ThemeLexiconTests {
    @Test func allCopyKeysResolveFromTheCatalog() {
        let expected = [
            "integrations.house_check.name": "Systems check", "checks.severity.attention": "Caution",
            "checks.severity.problem": "Warning", "checks.empty": "Nothing needs you",
            "briefing.checks_count": "Systems check · {n} need you", "house.climate.heading": "Cabin climate",
            "status.sleep.title": "Flight Log", "about.whats_new.page_title": "Mission Log",
            "onboarding.progress": "Pre-launch checklist · Step {i} of {n}",
            "connection.mode.standalone": "Solo flight", "s8.title_standalone": "Done. Next liftoff {day} {time} · Solo flight",
            "notices.title": "Comms", "alarm.scrub.subtitle": "Alarm off today",
            "settings.sounds.notice": "Notice sound", "briefing.on_this_day": "On this day in {year}: {event}"
        ]
        for (key, value) in expected { #expect(ThemeCopy.text(key) == value) }
        #expect(ThemeCopy.text("checks.severity.attention.a11y") == "Needs attention")
        #expect(ThemeCopy.text("alarm.scrub.subtitle.a11y") == "Turn off today's alarm")
        #expect(ThemeCopy.format("onboarding.progress", ["i": "3", "n": "8"]) == "Pre-launch checklist · Step 3 of 8")
    }

    @Test func bundledDatasetMatchesCanonicalAndEveryNonNullRecordHasASource() throws {
        let days = FlightDayThemeAssets.anniversaries
        #expect(days.count == 365)
        #expect(days.keys.contains("02-29") == false)
        let filled = days.values.compactMap { $0 }
        #expect(filled.count == 72)
        for entry in filled {
            #expect(entry.sourceURL.scheme == "https")
            #expect(entry.sourceURL.host == "nssdc.gsfc.nasa.gov")
            #expect(!entry.event.isEmpty && !entry.mission.isEmpty && !entry.source.isEmpty)
        }
        let apple = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [apple.appendingPathComponent("../omarchy-wall/fixtures/on-this-day.json"), apple.appendingPathComponent("../../fixtures/on-this-day.json")]
        let canonical = try #require(candidates.first { FileManager.default.fileExists(atPath: $0.path) })
        let data = try Data(contentsOf: canonical)
        let expected = try JSONDecoder().decode([String: SpaceAnniversary?].self, from: data)
        #expect(days == expected)
    }

    @Test func anniversariesUseLocalCalendarDatesAndOmitNullAndLeapDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: -5 * 3600))
        let formatter = ISO8601DateFormatter()
        let day = try #require(formatter.date(from: "2026-11-15T02:00:00Z"))
        #expect(FlightDayThemeAssets.anniversary(on: day, calendar: calendar)?.mission == "Apollo 12")
        let empty = try #require(formatter.date(from: "2026-02-01T12:00:00Z"))
        #expect(FlightDayThemeAssets.anniversary(on: empty, calendar: calendar) == nil)
        let leap = try #require(formatter.date(from: "2028-02-29T12:00:00Z"))
        #expect(FlightDayThemeAssets.anniversary(on: leap, calendar: calendar) == nil)
    }

    @Test func toneIsBundled() throws {
        let url = try #require(FlightDayThemeAssets.noticeToneURL)
        let bytes = try Data(contentsOf: url)
        #expect(bytes.starts(with: Data("caff".utf8)))
        #expect(bytes.count > 24_000)
    }

    @Test func noticeRequiresOptInAndEveryQuietGateToBeClear() {
        func allowed(optedIn: Bool = true, sleep: Bool = false, bedroom: Bool = false, quiet: Bool = false,
                     alarm: Bool = false, foreground: Bool = true, connected: Bool = true, hour: Int = 9) -> Bool {
            FlightDayThemeAssets.mayPlayNotice(optedIn: optedIn, sleepMode: sleep, bedroom: bedroom,
                quietScreen: quiet, alarm: alarm, foreground: foreground, connected: connected, hour: hour)
        }
        #expect(allowed())
        #expect(!allowed(optedIn: false))
        #expect(!allowed(sleep: true))
        #expect(!allowed(bedroom: true))
        #expect(!allowed(quiet: true))
        #expect(!allowed(alarm: true))
        #expect(!allowed(foreground: false))
        #expect(!allowed(connected: false))
        for hour in [0, 6, 22, 23] { #expect(!allowed(hour: hour)) }
        #expect(allowed(hour: 7) && allowed(hour: 21))
    }
}
