import Foundation
import Testing
@testable import FlightDayCore

@Suite struct PersonalFeaturesTests {
    private func makeConfig() -> Roles {
        var value = Roles.empty
        value.modules.builder_desk = true
        value.people = [
            .init(id: "alex", person: "person.test_alex", notify: nil, wakes: true, legacy_key: nil, private_sources: ["calendar.test_work"], builder_desk: true),
            .init(id: "blair", person: "person.test_blair", notify: nil, wakes: true, legacy_key: nil, private_sources: ["todo.test_personal"], builder_desk: false),
            .init(id: "dana", person: "person.test_dana", notify: nil, wakes: false, legacy_key: nil, private_sources: [], builder_desk: false)
        ]
        return value
    }
    @Test func peopleAndEveryoneComeFromTheModelWithoutFixedCrewCases() throws {
        let config = makeConfig()
        let model: JSONValue = ["config": try JSONValue.parse(JSONEncoder().encode(config)), "entities": [:], "lists": [:], "people": ["alex": ["name": "Avery"], "blair": ["name": "Blair"], "dana": ["name": "Dana"]]]
        let source = try V3RolesSource(model: model)
        RolesStore.$scopedSource.withValue(source) {
            #expect(WakeCrew.allCases.map(\.rawValue) == ["everyone", "alex", "blair", "dana"])
            #expect(WakeCrew.allCases.map(\.label) == ["Everyone", "Avery", "Blair", "Dana"])
            #expect(WakeCrew(rawValue: "unknown_person") == nil)
        }
    }
    @Test func quietAudienceFiltersAgendaAndDueAndOwnsBuilderDesk() {
        let config = makeConfig(), start = Date(timeIntervalSince1970: 1_800_000_000)
        let events = [
            AgendaEvent(id: "work", title: "Work", start: start, end: start, calendar: "calendar.test_work", source: "Test"),
            AgendaEvent(id: "personal", title: "Errand", start: start, end: start, calendar: "todo.test_personal", source: "Test"),
            AgendaEvent(id: "shared", title: "Dinner", start: start, end: start, calendar: "calendar.test_shared", source: "Test")
        ]
        let quiet = PersonalContext(config: config, crew: ["blair"], quiet: true)
        #expect(quiet.visible(events).map(\.id) == ["personal", "shared"])
        #expect(!quiet.showsBuilderDesk)
        #expect(quiet.allows(person: "blair", sharedScreen: false))
        #expect(!quiet.allows(person: "alex", sharedScreen: false))
        #expect(!quiet.allows(person: "blair", sharedScreen: true))
        #expect(quiet.allows(person: nil, sharedScreen: true))
        let owner = PersonalContext(config: config, crew: ["alex"], quiet: true)
        #if FLIGHTDAY_HOUSE
        #expect(owner.showsBuilderDesk)
        #else
        #expect(!owner.showsBuilderDesk)
        #endif
        #expect(owner.visible(events).map(\.id) == ["work", "shared"])
        let full = PersonalContext(config: config, crew: ["alex", "blair"])
        #expect(!full.quiet && full.visible(events) == events)
        #if FLIGHTDAY_HOUSE
        #expect(full.showsBuilderDesk)
        #else
        #expect(!full.showsBuilderDesk)
        #endif
        var off = config; off.modules.builder_desk = false
        #expect(!PersonalContext(config: off, crew: ["alex"], quiet: false).showsBuilderDesk)
    }
    @Test func genericLeadingTagsAndExistingTrailingTagsStayReadable() {
        #expect(TaggedTitle("[HOME] Renew passport").tag == "HOME")
        #expect(TaggedTitle("[HOME] Renew passport").title == "Renew passport")
        #expect(TaggedTitle("Library books due [PERSONAL]").tag == "PERSONAL")
        #expect(TaggedTitle("Library books due [PERSONAL]").title == "Library books due")
        #expect(TaggedTitle("[] Keep the title").tag == nil)
        #expect(TaggedTitle("Ordinary title").title == "Ordinary title")
    }
    @Test func verdictPreferenceDefaultsOnAndPatchesWithoutOtherFields() throws {
        let old = try JSONDecoder().decode(ScreenPrefs.self, from: Data("{}".utf8))
        #expect(old.showGoNoGo)
        var changed = old; changed.showGoNoGo = false
        #expect(changed.changes(from: old) == ["showGoNoGo": false])
        #expect(try JSONDecoder().decode(ScreenPrefs.self, from: JSONEncoder().encode(changed)).showGoNoGo == false)
    }
}
