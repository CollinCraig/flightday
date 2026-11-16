import Foundation
import Testing
import FlightDayUI

@Suite @MainActor struct OnboardingCopyTests {
    @Test func crewDeckMatchesBindingCopyWithoutChangingPermissionLanguage() {
        let expected = [
            "s7.crew": "Crew", "s7.crew_hint": "Who wakes with the alarm",
            "crew.title": "Crew", "crew.everyone": "Everyone", "crew.member": "crew member", "crew.members": "crew members",
            "crew.add": "Add a crew member in Home Assistant → People", "crew.wakes": "Joins Everyone launches",
            "crew.phone": "{name}'s phone wakes them on quiet launches", "crew.private": "Only in {name}'s briefing",
            "crew.quiet_fallback": "Quiet launch · needs {name}'s phone · full launch instead",
            "s4.non_admin": "Ask a Home Assistant admin to add Flight Day"
        ]
        for (key, value) in expected { #expect(OnboardingCopy.text(key) == value) }
    }
    @Test func deckContainsOnlyStringLiterals() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = package.appendingPathComponent("Sources/FlightDayUI/Onboarding/OnboardingCopy.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let begin = try #require(source.range(of: "private static let deck: [String: String] = ["))
        let end = try #require(source.range(of: "\n    ]", range: begin.upperBound..<source.endIndex))
        let entries = source[begin.upperBound..<end.lowerBound].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let literal = try NSRegularExpression(pattern: #"^"(?:[^"\\]|\\.)+":\s*"(?:[^"\\]|\\.)*",?$"#)
        #expect(!entries.isEmpty)
        for entry in entries {
            #expect(literal.firstMatch(in: entry, range: NSRange(entry.startIndex..., in: entry)) != nil, "Deck entries must be literal key/value strings")
            #expect(!entry.contains("\\("), "Deck entries must not interpolate actor or runtime values")
        }
    }
}
