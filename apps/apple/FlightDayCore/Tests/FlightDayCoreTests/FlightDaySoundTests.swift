import Foundation
import Testing
@testable import FlightDayUI
#if os(iOS) || os(watchOS) || os(macOS)
import UserNotifications
#endif

@Suite struct FlightDaySoundTests {
    @Test func openingCueAtTZeroOnlyOnce() {
        var cue = AlarmOpeningCue()
        let result1 = cue.take(seconds: -8.5, allowed: true)
        #expect(!result1)
        let result2 = cue.take(seconds: -0.25, allowed: true)
        #expect(!result2)
        let result3 = cue.take(seconds: 0, allowed: true)
        #expect(result3)
        let result4 = cue.take(seconds: 0.25, allowed: true)
        #expect(!result4)
        let result5 = cue.take(seconds: 4, allowed: true)
        #expect(!result5)
    }
    @Test func quietScreenAndLateBriefingNeverCue() {
        var quiet = AlarmOpeningCue(), late = AlarmOpeningCue()
        let result6 = quiet.take(seconds: 0, allowed: false)
        #expect(!result6)
        let result7 = late.take(seconds: 20, allowed: true)
        #expect(!result7)
    }
    #if os(iOS) || os(watchOS) || os(macOS)
    #if !os(watchOS)
    @Test func notificationContentCarriesNamedSound() throws {
        let bundle = FlightDaySound.resourceBundle
        let content = FlightDaySound.notificationContent(bundle: bundle)
        let sound = try #require(content.sound)
        let data = try NSKeyedArchiver.archivedData(withRootObject: sound, requiringSecureCoding: true)
        #expect(data.range(of: Data(FlightDaySound.filename.utf8)) != nil)
    }
    #endif
    @Test func missingSoundFallsBackToDefault() throws {
        let content = FlightDaySound.notificationContent(bundle: .main)
        let sound = try #require(content.sound)
        let data = try NSKeyedArchiver.archivedData(withRootObject: sound, requiringSecureCoding: true)
        #expect(data.range(of: Data(FlightDaySound.filename.utf8)) == nil)
    }
    #endif
}
