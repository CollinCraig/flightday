import Foundation
import Testing
@testable import FlightDayCore

@Suite struct BriefingWeatherTests {
    let now = Date(timeIntervalSince1970: 1794751200)
    func facts() -> BriefingWeather.Facts { .init(source: "Apple Weather", at: now, date: BriefingWeather.day(now), condition: "Sunny", highC: 24, lowC: 15) }
    func text(_ f: BriefingWeather.Facts, _ unit: String = "°C") -> String { BriefingWeather.phrases(f, unit: unit, now: now).map(\.text).joined(separator: " ") }
    @Test func thresholdsAndPriority() {
        for (value, expected) in [(49.999, false), (50.0, true), (100.0, true), (100.001, false)] {
            var f = facts(); f.rainChance = value; #expect(text(f).contains("umbrella") == expected)
        }
        for (value, word) in [(6.999,"coat"),(7.0,"coat"),(7.001,"jacket"),(16.0,"jacket"),(16.001,"high")] {
            var f = facts(); f.highC = value; #expect(text(f).contains(word)); #expect(text(f,"°F").contains(word))
        }
        for (value, expected) in [(29.999,false),(30.0,true),(30.001,true)] { var f = facts(); f.windKmh = value; #expect(text(f).contains("Windy") == expected) }
        for (value, expected) in [(5.999,false),(6.0,true),(30.0,true),(30.001,false)] { var f = facts(); f.uv = value; #expect(text(f).contains("UV") == expected) }
        for (value, expected) in [(0.0,true),(19.999,true),(20.0,false),(-1.0,false)] { var f = facts(); f.rainChance = value; #expect(text(f).contains("No rain coat") == expected) }
        var f = facts(); f.rainChance = 70; f.windKmh = 60; f.uv = 9
        #expect(text(f).contains("umbrella")); #expect(!text(f).contains("Windy")); #expect(!text(f).contains("UV"))
    }
    @Test func comparisonAndUnits() {
        let yesterday = ClockPreferences.shared.calendar.date(byAdding: .day, value: -1, to: now)!
        for unit in ["°F", "°C"] { for difference in [4.999, 5.0, 5.001] { for sign in [-1.0,1.0] {
            var f = facts(); f.yesterday = .init(date: BriefingWeather.day(yesterday), highC: 24 + sign * difference * (unit == "°C" ? 1 : 5/9))
            #expect(text(f,unit).contains("than yesterday") == (difference >= 5))
        } } }
        var f = facts(); f.yesterday = .init(date: "2000-01-01", highC: 100); #expect(!text(f).contains("yesterday"))
    }
    @Test func absentFieldsAndAgeCannotInventClauses() {
        let empty = BriefingWeather.Facts(source: "Open-Meteo", at: now, date: BriefingWeather.day(now))
        #expect(BriefingWeather.phrases(empty, unit: "°F", now: now).isEmpty)
        for mask in 0..<64 {
            var f = empty
            if mask & 1 != 0 { f.condition = "Sunny" }; if mask & 2 != 0 { f.highC = 5 }; if mask & 4 != 0 { f.lowC = 1 }
            if mask & 8 != 0 { f.rainChance = 70 }; if mask & 16 != 0 { f.windKmh = 40 }; if mask & 32 != 0 { f.uv = 9 }
            let lines = BriefingWeather.phrases(f, unit: "°C", now: now); #expect(lines.count <= 2)
            for line in lines { for field in line.fields {
                switch field { case "condition": #expect(f.condition != nil); case "highC": #expect(f.highC != nil); case "lowC": #expect(f.lowC != nil); case "rainChance": #expect(f.rainChance != nil); case "windKmh": #expect(f.windKmh != nil); case "uv": #expect(f.uv != nil); default: Issue.record("Unexpected field") }
                #expect(line.source == "Open-Meteo")
            } }
        }
        var f = facts(); f.at = now.addingTimeInterval(-21600); #expect(BriefingWeather.phrases(f, unit: "°C", now: now).isEmpty)
        f = facts(); f.at = now.addingTimeInterval(301); #expect(BriefingWeather.phrases(f, unit: "°C", now: now).isEmpty)
    }
    @Test func timingAndPersistence() {
        var f = facts(); f.rainChance = 50; f.hours = [.init(time: now.addingTimeInterval(3600), chance: 50)]
        #expect(text(f).contains("after")); f.rainChance = nil; #expect(!text(f).contains("after"))
        let defaults = UserDefaults(suiteName: "briefing-weather-tests")!; defer { defaults.removePersistentDomain(forName: "briefing-weather-tests") }
        let yesterday = ClockPreferences.shared.calendar.date(byAdding: .day, value: -1, to: now)!
        var old = facts(); old.at = yesterday; old.date = BriefingWeather.day(yesterday); old.highC = 32
        _ = BriefingWeather.remember(old, key: "test", now: yesterday, defaults: defaults)
        let remembered = BriefingWeather.remember(facts(), key: "test", now: now, defaults: defaults)
        #expect(text(remembered).contains("8° colder")); defaults.set(Data("bad".utf8), forKey: "test")
        #expect(BriefingWeather.remember(facts(), key: "test", now: now, defaults: defaults).yesterday == nil)
    }
}

@Suite struct BriefingWeatherDemoTests {
    @Test func bundledDemoGoldenAndSource() throws {
        let fixture = try DemoHouse.fixture(), value = fixture["weather"], now = DemoHouse.now
        let f = try #require(BriefingWeather.facts(value["daily"][0], source: "Sample data", unit: "°F", at: now, hours: value["hourly"].array, now: now))
        let lines = BriefingWeather.phrases(f, unit: "°F", now: now)
        #expect(!lines.isEmpty); #expect(lines.allSatisfy { $0.source == "Sample data" })
        #expect(lines[0].fields.contains("highC"))
        #expect(!lines[0].text.contains("unknown"))
    }
    @Test func dryAppleExpiresAndDoesNotInventRain() throws {
        let now = Date(timeIntervalSince1970: 1794751200)
        let dry = RainNowcast(fetchedAt: now, source: "Apple Weather", resolutionMinutes: 1,
            points: [.init(start: now, end: now.addingTimeInterval(3600), wet: false)], expiresAt: now.addingTimeInterval(300), authoritativeDry: true)
        #expect(dry.summary(now: now) == "No rain in the next hour")
        #expect(dry.summary(now: now.addingTimeInterval(300)) == nil)
        let unknown = RainNowcast(fetchedAt: now, source: "Open-Meteo", resolutionMinutes: 15, points: [.init(start: now, end: now.addingTimeInterval(900), wet: false)])
        #expect(unknown.summary(now: now) == nil)
    }
}
