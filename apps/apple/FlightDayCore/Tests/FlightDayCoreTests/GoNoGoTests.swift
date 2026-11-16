import Foundation
import Testing
@testable import FlightDayCore

@Suite struct GoNoGoTests {
    struct Vector: Sendable, CustomTestStringConvertible {
        let value: JSONValue
        var testDescription: String { value["id"].string ?? "unnamed" }
    }
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let fixture: JSONValue? = {
        guard let pointer = Bundle.module.url(forResource: "GoNoGo", withExtension: "path", subdirectory: "Fixtures"),
              let path = try? String(contentsOf: pointer, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              let data = try? Data(contentsOf: root.appendingPathComponent(path)) else { return nil }
        return try? JSONValue.parse(data)
    }()
    static var vectors: [Vector] { fixture?["cases"].array.map { Vector(value: $0) } ?? [] }
    static let zone = TimeZone(identifier: "America/New_York")!
    static func base() throws -> GoNoGo.Input {
        let fixture = try #require(fixture)
        return try GoNoGo.Input(json: #require(fixture["cases"].array.first)["input"], timeZone: zone)
    }
    static func date(_ value: String) -> Date { ISO.parse(value)! }

    @Test func allTwentyOneCanonicalVectorsArePresent() throws {
        #expect(try #require(Self.fixture)["timezone"].string == Self.zone.identifier)
        #expect(Self.vectors.count == 21)
        #expect(Set(Self.vectors.compactMap { $0.value["id"].string }).count == 21)
    }
    @Test(arguments: GoNoGoTests.vectors)
    func canonicalVerdictAndText(_ vector: Vector) throws {
        let input = try GoNoGo.Input(json: vector.value["input"], timeZone: Self.zone)
        let result = GoNoGo.evaluate(input)
        #expect(result.verdict.rawValue == vector.value["expect"]["verdict"].string)
        #expect(result.text == vector.value["expect"]["text"].string)
    }
    @Test func quietDetailKeepsFullSourceAuditInTheAccessibilityLabel() throws {
        var input = try Self.base(); input.calendarHasSource = true
        let result = GoNoGo.evaluate(input)
        #expect(result.detail.isEmpty)
        #expect(result.accessibilityLabel.contains(result.text))
        #expect(result.accessibilityLabel.contains(result.sourceDetail))
        #expect(result.sourceDetail.contains("Checked:"))
        #expect(result.compact == "Go")
        input.houseCheckOn = false; input.alertsHaveSource = false
        #expect(GoNoGo.evaluate(input).detail.isEmpty)
        #expect(GoNoGo.evaluate(input).sourceDetail.contains("house (off)"))
    }
    @Test func missingCalendarHasOneInvitationAndNeverClaimsAnEmptyCheckedDay() throws {
        var input = try Self.base(); input.calendarRequired = false; input.calendarHasSource = false; input.agendaEvents = []
        let result = GoNoGo.evaluate(input)
        #expect(result.detail == "Connect your calendar to see your day here")
        #expect(!result.text.contains("nothing on the calendar"))
        #expect(!result.detail.contains("Checked:")); #expect(!result.detail.contains("Not checked:"))
        #expect(result.accessibilityLabel.contains("calendar (no source)"))
    }
    @Test func staleCalendarKeepsIncompleteAndOnlyOneQuietLine() throws {
        var input = try Self.base(); input.calendarHasSource = true; input.calendarRequired = true
        input.calendarAsOf = input.now.addingTimeInterval(-31 * 60)
        let result = GoNoGo.evaluate(input)
        #expect(result.verdict == .incomplete)
        #expect(result.detail == "Calendar couldn't be checked this morning")
        #expect(result.compact == "Checks incomplete")
        #expect(result.accessibilityLabel.contains(result.sourceDetail))
        input.weatherAsOf = nil
        #expect(GoNoGo.evaluate(input).detail == "Weather couldn't be checked this morning")
    }

    @Test func windowUsesOriginalWakeAndHomeNoonAndHonorsScreenPolicy() throws {
        var input = try Self.base()
        input.now = input.wake.addingTimeInterval(-601)
        #expect(!GoNoGo.isVisible(input))
        input.now = input.wake.addingTimeInterval(-600)
        #expect(GoNoGo.isVisible(input))
        #expect(!GoNoGo.isVisible(input, enabled: false))
        #expect(!GoNoGo.isVisible(input, quietBedroom: true))
        #expect(!GoNoGo.isVisible(input, ambient: true))
        input.now = Self.date("2026-11-16T11:59:59-05:00")
        #expect(GoNoGo.isVisible(input))
        input.now = Self.date("2026-11-16T12:00:00-05:00")
        #expect(!GoNoGo.isVisible(input))
        input.now = Self.date("2026-11-16T23:00:00-05:00")
        #expect(!GoNoGo.isVisible(input))
    }
    @Test func freshnessBoundariesAndConnectionGraceAreExact() throws {
        var input = try Self.base()
        input.weatherAsOf = input.now.addingTimeInterval(-5400)
        input.forecastAsOf = input.now.addingTimeInterval(-21600)
        input.alertsAsOf = input.now.addingTimeInterval(-1800)
        input.calendarAsOf = input.now.addingTimeInterval(-1800)
        input.disconnectedSeconds = 119.999
        #expect(GoNoGo.evaluate(input).verdict == .go)
        input.disconnectedSeconds = 120
        #expect(GoNoGo.evaluate(input).text == "No-Go: Home Assistant offline · retrying")
        input.disconnectedSeconds = 0
        input.weatherAsOf = input.weatherAsOf!.addingTimeInterval(-1)
        #expect(GoNoGo.evaluate(input).text == "Checks incomplete · weather as of 5:24 AM")
    }
    @Test func allBlockersHaveRequiredOrderAndCountBeforeIncompleteSuffix() throws {
        var input = try Self.base()
        input.disconnectedSeconds = 300
        input.weatherAsOf = nil
        input.alerts = [.init(event: "Severe Thunderstorm Warning", severity: "severe", starts: input.now, ends: input.now.addingTimeInterval(3600))]
        input.checks = [.init(status: "problem", morning: true, title: "Back door open")]
        input.wakeRuleEvents = [.init(summary: "Team sync", start: input.wake.addingTimeInterval(-60), end: input.now.addingTimeInterval(60))]
        #expect(GoNoGo.evaluate(input).text == "No-Go: Home Assistant offline · retrying · +3 more · checks incomplete")
        input.disconnectedSeconds = 0
        #expect(GoNoGo.evaluate(input).text == "No-Go: severe thunderstorm warning until 7:55 AM · +2 more · checks incomplete")
        input.alerts = []
        #expect(GoNoGo.evaluate(input).text == "No-Go: Back door open · +1 more · checks incomplete")
        input.checks = []
        #expect(GoNoGo.evaluate(input).text == "No-Go: Team sync started 6:44 AM · checks incomplete")
    }
    @Test func quietLaunchExcludesOtherPeoplesPrivateCalendars() throws {
        var input = try Self.base()
        input.excludedCalendars = ["private_other"]
        input.wakeRuleEvents = [.init(summary: "Private event", start: input.wake.addingTimeInterval(-60), end: input.now.addingTimeInterval(60), calendar: "private_other")]
        input.agendaEvents = [.init(summary: "Private event", start: input.now.addingTimeInterval(60), end: input.now.addingTimeInterval(120), calendar: "private_other")]
        #expect(GoNoGo.evaluate(input).text == "Go. Dry all day · nothing on the calendar")
        input.excludedCalendars = []
        #expect(GoNoGo.evaluate(input).text == "No-Go: Private event started 6:44 AM")
    }
    @Test func factsIgnoreAllDayAndTomorrowAndUseOnlyPrimaryClock() throws {
        var input = try Self.base()
        input.timeFormat = "both"
        #expect(GoNoGo.evaluate(input).text.hasSuffix("first event 09:30"))
        input.timeFormat = "24h"
        #expect(GoNoGo.evaluate(input).text.hasSuffix("first event 09:30"))
        input.agendaEvents = [.init(summary: "All day", start: input.now, end: input.now.addingTimeInterval(86400), allDay: true), .init(summary: "Tomorrow", start: Self.date("2026-11-17T09:30:00-05:00"), end: Self.date("2026-11-17T10:00:00-05:00"))]
        input.hourly += [.init(time: Self.date("2026-11-17T00:00:00-05:00"), probability: 100)]
        #expect(GoNoGo.evaluate(input).text == "Go. Dry all day · nothing on the calendar")
    }
    @Test func rainProbabilityAmountAndSharedBandsHaveExactThresholds() throws {
        var input = try Self.base()
        let current = input.calendar.dateInterval(of: .hour, for: input.now)!.start
        for (probability, amount, expected) in [(39.0, 0.09, "Dry all day"), (40, 0, "Rain now, light"), (0, 0.1, "Rain now, light"), (0, 4, "Rain now, moderate"), (0, 16, "Rain now, moderate"), (0, 16.01, "Rain now, heavy")] {
            input.hourly = [.init(time: current, probability: probability, precipitationMM: amount)]
            #expect(GoNoGo.evaluate(input).text == "Go. \(expected) · first event 9:30 AM")
        }
    }
    @Test func missingInputsNeverInventGoAndDetailNeverClaimsAbsentAlertChecks() throws {
        var input = try Self.base()
        input.alertsHaveSource = false; input.alertsAsOf = nil
        #expect(GoNoGo.evaluate(input).sourceDetail.contains("Not checked: weather alerts (no source)"))
        input.hourly = []
        #expect(GoNoGo.evaluate(input).text == "Checks incomplete · no forecast")
        input.weatherAsOf = nil
        #expect(GoNoGo.evaluate(input).text == "Checks incomplete · no weather")
        #expect(GoNoGo.evaluate(input).compact == "Checks incomplete")
        #expect(throws: GoNoGo.InputError.self) { try GoNoGo.Input(json: [:], timeZone: Self.zone) }
    }
    @Test func enabledHouseChecksWaitForTheStructuredSource() throws {
        var input = try Self.base()
        input.houseChecksAvailable = false
        #expect(GoNoGo.evaluate(input).text == "Checks incomplete · no house checks")
        input.houseCheckOn = false
        #expect(GoNoGo.evaluate(input).verdict == .go)
    }
    @Test func severeOverlapAndOversleptTimedEventBoundaries() throws {
        var input = try Self.base()
        input.alerts = [.init(event: "Warning", severity: "extreme", starts: input.now.addingTimeInterval(10801), ends: input.now.addingTimeInterval(14400))]
        #expect(GoNoGo.evaluate(input).verdict == .go)
        input.alerts[0].starts = input.now.addingTimeInterval(10800)
        #expect(GoNoGo.evaluate(input).verdict == .noGo)
        input.alerts = []
        input.wakeRuleEvents = [.init(summary: "Event", start: input.wake, end: input.now.addingTimeInterval(60))]
        #expect(GoNoGo.evaluate(input).verdict == .go)
        input.wakeRuleEvents[0].start = input.wake.addingTimeInterval(-60)
        input.wakeRuleEvents[0].end = input.now
        #expect(GoNoGo.evaluate(input).verdict == .go)
        input.wakeRuleEvents[0].end = input.now.addingTimeInterval(60)
        input.wakeRuleEvents[0].allDay = true
        #expect(GoNoGo.evaluate(input).verdict == .go)
    }
}
