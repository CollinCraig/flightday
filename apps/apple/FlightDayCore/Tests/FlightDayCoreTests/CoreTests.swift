import Foundation
import Testing
@testable import FlightDayCore

private func launch(_ id: String, _ name: String, provider: String, abbrev: String = "", in seconds: TimeInterval, status: String = "Go", now: Date) -> Launch {
    Launch(id: id, name: name, rocket: name.split(separator: "|").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? name,
           mission: "m", provider: provider, abbrev: abbrev, net: now.addingTimeInterval(seconds), status: status)
}

@Suite struct CountdownTests {
    @Test func tMinus() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(Countdown.tMinus(to: now.addingTimeInterval(3 * 3600 + 51 * 60 + 10), now: now) == "T-3:51:10")
        #expect(Countdown.tMinus(to: now.addingTimeInterval(-(13 * 60 + 18)), now: now) == "T+13:18")
        #expect(Countdown.tMinus(to: now.addingTimeInterval(4 * 86400 + 3600 + 42 * 60 + 17), now: now) == "T-4d 1h")
        #expect(Countdown.compact(to: now.addingTimeInterval(4 * 86400 + 3700), now: now) == "T-4d 1h")
        #expect(Countdown.compact(to: now.addingTimeInterval(-5700), now: now) == "T+1:35:00")
    }
}

@Suite struct SelectionTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func bothLiveStarshipLeadsOverSoyuz() {
        // Synthetic case: Starship in flight for hours, Soyuz just launched — Starship must lead.
        let soyuz = launch("a", "Soyuz 2.1b | Kinosputnik", provider: "Roscosmos", abbrev: "RFSA", in: -600, status: "In Flight", now: now)
        let starship = launch("b", "Starship | Flight 15", provider: "SpaceX", abbrev: "SpX", in: -9000, status: "In Flight", now: now)
        let sel = MissionSelection.select(launches: [soyuz, starship], prefs: LaunchPrefs(), now: now)
        #expect(sel.focus?.id == "b")
        #expect(sel.live?.id == "b")
        #expect(sel.secondary.map(\.id) == ["a"])
        #expect(!sel.isPinned)
    }

    @Test func pinWinsOverPriority() {
        let soyuz = launch("a", "Soyuz 2.1b | Kinosputnik", provider: "Roscosmos", in: 3 * 86400, now: now)
        let starship = launch("b", "Starship | Flight 15", provider: "SpaceX", abbrev: "SpX", in: 3600, now: now)
        let sel = MissionSelection.select(launches: [soyuz, starship], prefs: LaunchPrefs(trackedLaunchID: "a"), now: now)
        #expect(sel.focus?.id == "a")
        #expect(sel.isPinned)
        #expect(sel.secondary.map(\.id) == ["b"])
    }

    @Test func endedPinIsIgnoredAndHiddenTiersAreSkipped() {
        let done = launch("a", "Falcon 9 | X", provider: "SpaceX", abbrev: "SpX", in: -7200, status: "Success", now: now)
        let ariane = launch("c", "Ariane 64 | Y", provider: "Arianespace", in: 3600, now: now)
        var prefs = LaunchPrefs(trackedLaunchID: "a")
        #expect(MissionSelection.select(launches: [done, ariane], prefs: prefs, now: now).focus?.id == "c")
        prefs.hidden = [.rest]
        let sel = MissionSelection.select(launches: [done, ariane], prefs: prefs, now: now)
        #expect(sel.focus == nil)
        #expect(sel.headline == nil)
    }

    @Test func significanceSortsInsideATier() {
        var starlink = launch("s", "Falcon 9 Block 5 | Starlink Group 10-4", provider: "SpaceX", abbrev: "SpX", in: 4 * 3600, now: now)
        starlink.webcastURL = URL(string: "https://example.org/w")
        let crew = launch("c", "Falcon 9 Block 5 | Crew-13", provider: "SpaceX", abbrev: "SpX", in: 9 * 3600, now: now)
        #expect(crew.significance > starlink.significance)
        let sel = MissionSelection.select(launches: [starlink, crew], prefs: LaunchPrefs(), now: now)
        #expect(sel.focus?.id == "c")
    }

    @Test func tiers() {
        #expect(launch("x", "Starship | Flight 15", provider: "SpaceX", in: 0, now: now).providerClass == .spacexNasa)
        #expect(launch("x", "SLS Block 1 | Artemis III", provider: "NASA", in: 0, now: now).providerClass == .spacexNasa)
        #expect(launch("x", "New Glenn | EscaPADE", provider: "Blue Origin", in: 0, now: now).providerClass == .blueAmazon)
        #expect(launch("x", "Vulcan VC6L | Amazon Leo (LV-01)", provider: "ULA", in: 0, now: now).providerClass == .blueAmazon)
        var electron = launch("x", "Electron | Z", provider: "Rocket Lab", in: 0, now: now)
        #expect(electron.providerClass == .rest)
        electron.isUS = true
        #expect(electron.providerClass == .otherUSA)
        #expect(LaunchPrefs(order: [.rest]).normalizedOrder.count == ProviderClass.allCases.count)
    }

    @Test func visibleFromHome() throws {
        // Illustrative coordinates on Florida's east coast, ~95 km north of the pad used here.
        let home = GeoPoint(latitude: 29.14, longitude: -81.0)
        var l = launch("x", "Falcon 9 | Y", provider: "SpaceX", in: 3600, now: now)
        #expect(HomeVisibility.assess(l, home: home) == nil)
        l.padLatitude = 28.5618; l.padLongitude = -80.5772
        let v = try #require(HomeVisibility.assess(l, home: home))
        #expect(v.compass == "SSE" || v.compass == "SE")
        #expect(v.distanceKm > 60 && v.distanceKm < 110)
        #expect(v.clearsHorizonAt >= 30 && v.clearsHorizonAt <= 75)
        #expect(HomeVisibility.assess(l, home: GeoPoint(latitude: 47.6, longitude: -122.3)) == nil)
        // Sun is high at local noon in June, far below the horizon at local midnight.
        let noon = ISO.parse("2026-06-21T17:25:00Z")!, midnight = ISO.parse("2026-06-21T05:25:00Z")!
        #expect(Geo.solarElevation(at: home, date: noon) > 70)
        #expect(Geo.solarElevation(at: home, date: midnight) < -30)
    }

    @Test func wallhubPrefsRoundTrip() throws {
        var doc = WallhubClient.Prefs(raw: try JSONValue.parse(Data(#"{"pinned_mission_id":null,"pin_expires_at":null,"priorities":["spacex+nasa","blue-origin+amazon","usa","others"],"hidden_providers":["x"]}"#.utf8)))
        #expect(doc.pinnedLaunchID == nil)
        #expect(doc.tierOrder == [.spacexNasa, .blueAmazon, .otherUSA, .rest])
        doc.setPinned(launchID: "abc")
        doc.setTierOrder([.blueAmazon, .spacexNasa, .otherUSA, .rest])
        #expect(doc.raw["pinned_mission_id"].string == "launch:abc")
        #expect(doc.raw["priorities"][0].string == "blue-origin+amazon")
        #expect(doc.raw["hidden_providers"][0].string == "x")
        var custom = WallhubClient.Prefs(raw: ["priorities": ["spacex:starship", "others"], "pinned_mission_id": "event:12"])
        #expect(custom.tierOrder == nil)
        custom.setTierOrder([.rest, .spacexNasa, .blueAmazon, .otherUSA])
        custom.setPinned(launchID: nil)
        #expect(custom.raw["priorities"][0].string == "spacex:starship")
        #expect(custom.raw["pinned_mission_id"].string == "event:12")
    }
}

@Suite struct ParsingTests {
    @Test func launchLibraryPayload() throws {
        let json = """
        {"results":[{"id":"abc","name":"Starship | Flight 15","status":{"id":1,"name":"Go for Launch","abbrev":"Go"},
        "net":"2026-11-14T00:30:00Z","net_precision":{"id":1},"launch_service_provider":{"name":"SpaceX","abbrev":"SpX","logo":{"thumbnail_url":"https://example.org/l.png"}},
        "rocket":{"configuration":{"name":"Starship","full_name":"Starship V3"}},"mission":{"name":"Flight 15","type":"Test Flight","description":"Fifteenth test flight of the two-stage Starship launch vehicle. Second sentence.","orbit":{"abbrev":"Sub"}},
        "pad":{"name":"OLP-B","location":{"name":"SpaceX Starbase, TX, USA"}},"image":{"image_url":"https://example.org/i.jpg","credit":"SpaceX"},
        "vid_urls":[{"priority":10,"url":"https://youtube.com/b"},{"priority":1,"url":"https://youtube.com/a","live":true}],"webcast_live":false,"probability":null,"program":[{"name":"Starship"}]},
        {"id":"bad"}]}
        """
        let list = try SpaceAPI.parseLaunches(Data(json.utf8))
        #expect(list.count == 1)
        let l = try #require(list.first)
        #expect(l.rocket == "Starship" && l.mission == "Flight 15" && l.status == "Go" && l.precise)
        #expect(l.webcastURL?.absoluteString == "https://youtube.com/a")
        #expect(l.webcastLive)
        #expect(l.about == "Fifteenth test flight of the two-stage Starship launch vehicle.")
        #expect(l.providerClass == .spacexNasa && l.significance == 90)
        // The payload's image has a credit but no licence: no picture (FD rule, LaunchImageLicenceTests).
        #expect(l.imageURL == nil && l.credit == "")
    }

    @Test func homeAssistantEntity() throws {
        let j = try JSONValue.parse(Data(#"{"entity_id":"light.patio","state":"on","attributes":{"friendly_name":"Patio lights 1","brightness":128},"last_changed":"2026-11-13T20:29:01.123456+00:00"}"#.utf8))
        let e = try #require(HAEntity(json: j))
        #expect(e.domain == "light" && e.isOn && e.name == "Patio lights 1")
        #expect(e.lastChanged != nil)
    }

    @Test func usageReport() throws {
        let json = #"{"schema":"omarchy-wall.usage/1","generated_at":"2026-11-13T20:00:00Z","host":"mbp","providers":[{"id":"claude","label":"Claude","models":[{"model":"claude-fable-5-2","tokens_today":{"total":1200},"tokens_week":{"total":9000},"cost_today_usd":1.5}],"limits":{"five_hour":{"used_pct":42.5,"resets_at":null}}}]}"#
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        let r = try dec.decode(UsageReport.self, from: Data(json.utf8))
        #expect(r.allHosts.first?.providers.first?.limits?.fiveHour?.usedPct == 42.5)
        #expect(r.allHosts.first?.providers.first?.tokensToday == 1200)
    }

    @Test func configureLink() {
        let c = ConnectionConfig().applying(configureURL: URL(string: "omarchywall://configure?ha_url=http://192.0.2.41:8123&token=abc&lat=30.1&lon=-97.7")!)
        #expect(c == nil) // Public builds have no configure link (ConnectionLinkSecurityTests).
        #expect(ConnectionConfig().applying(configureURL: URL(string: "https://example.org/configure?token=x")!) == nil)
        #expect(ConnectionConfig().ha == nil)
    }
}

@Suite struct ScreenPrefsTests {
    @Test func onlyChangedFieldsArePatched() {
        let old = ScreenPrefs(name: "Bedroom TV", brightness: 60, nightBehavior: "dim")
        var new = old
        new.nightLook = "clock"
        new.brightness = nil
        let diff = new.changes(from: old)
        #expect(diff == ["nightLook": "clock", "brightness": nil])
        #expect(new.changes(from: new).isEmpty)
        #expect(ScreenPrefs().changes(from: nil)["name"] != nil)
    }

    @Test func nightBehaviourDecidesTheNightLook() {
        // (the look itself lives in the UI module; here: the stored values the UI reads)
        var p = ScreenPrefs(nightLook: "clock")
        #expect(p.nightBehavior == nil && p.nightLook == "clock")
        p.nightBehavior = "stay_on"
        #expect(p.changes(from: ScreenPrefs(nightLook: "clock")) == ["nightBehavior": "stay_on"])
    }

    @Test func hubScreenWithUnknownDefaultsDecodes() throws {
        let p = try JSONDecoder().decode(ScreenPrefs.self, from: Data(#"{"name":"Panel","ambient":"live","brightness":40}"#.utf8))
        #expect(p.areas == ScreenPrefs.allAreas && p.homeTiles == ScreenPrefs.allTiles && p.ambient == "stream" && p.brightness == 40 && p.nightBehavior == nil)
    }

    @Test func tweaksOutrankTiers() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let starlink = launch("s", "Falcon 9 Block 5 | Starlink Group 10-4", provider: "SpaceX", abbrev: "SpX", in: 3600, now: now)
        let electron = launch("e", "Electron | Z", provider: "Rocket Lab", in: 5 * 3600, now: now)
        var prefs = LaunchPrefs()
        #expect(MissionSelection.select(launches: [starlink, electron], prefs: prefs, now: now).focus?.id == "s")
        prefs.demote = ["spacex:starlink"]; prefs.boost = ["rocket lab"]
        #expect(prefs.rank(of: electron) == -1 && prefs.rank(of: starlink) == 100)
    }
}

@Suite struct DueNextTests {
    @Test func dueLinksUseOnlyPublicTodayOrTheItemPage() {
        let page = URL(string: "https://school.example/items/library-books")!
        #expect(Training.dueURL(itemURL: page, installed: true) == Training.continueURL)
        #expect(Training.dueURL(itemURL: nil, installed: true) == Training.continueURL)
        #expect(Training.dueURL(itemURL: page, installed: false) == page)
        #expect(Training.dueURL(itemURL: nil, installed: false) == nil)
        #expect(Training.dueURL(itemURL: Training.continueURL, installed: false) == nil)
    }

    @Test func schoolCalendarTitlesSplitIntoNameAndTag() {
        let day = Calendar.current.startOfDay(for: .now)
        let e = AgendaEvent(id: "1", title: "Library books due [PERSONAL]", start: day, end: day.addingTimeInterval(86400), allDay: true, source: "Home Assistant")
        #expect(e.plainTitle == "Library books due" && e.tag == "PERSONAL" && e.course == e.tag)
        #expect(e.dueLabel() == "today")
        let plain = AgendaEvent(id: "2", title: "Pay water bill", start: day, end: day, source: "Calendar")
        #expect(plain.plainTitle == "Pay water bill" && plain.course == nil)
    }
}

@Suite struct FeaturedTests {
    /// Captured from wallhub's GET /v1/launches/featured on 2026-11-13 (trimmed to the fields the apps read): Starship
    /// Flight 15 selected with reason "live" although its status is already "Deployed", and a Soyuz in flight among the rest.
    static func fixture() throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "featured", withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    @Test func decodesTheEnvelopeAndKeepsTheHubsChoice() throws {
        let f = try Hub.parseFeatured(Self.fixture())
        let sel = try #require(f.selected)
        #expect(f.reason == "live")
        #expect(sel.rocket == "Starship" && sel.name.contains("Flight 15") && sel.status == "Deployed")
        #expect(sel.hubLive && sel.isLive() && !sel.hasEnded())
        #expect(f.secondary.count == 8)
        #expect(f.secondary.first?.rocket == "Falcon 9" || f.secondary.first?.rocket.hasPrefix("Falcon 9") == true)
        #expect(f.ordered.first?.id == sel.id && f.ordered.count == 9)
    }

    @Test func hubSelectionLeadsEvenWhenLocalRulesWouldPickTheSoyuz() throws {
        let f = try Hub.parseFeatured(Self.fixture())
        let all = f.ordered
        // The moment the fixture was captured (the Soyuz two and a half hours into its flight) — never the real clock,
        // or this test starts failing once the captured flights are old.
        let now = try #require(ISO.parse("2026-11-14T03:45:00Z"))
        // The device's own rules, given the same launches, lead with the Soyuz that is in flight…
        var noLive = all
        noLive[0].hubLive = false
        let local = MissionSelection.select(launches: noLive, prefs: LaunchPrefs(), hubExpected: true, now: now)
        #expect(local.focus?.rocket.hasPrefix("Soyuz") == true)
        #expect(local.offline)
        // …but with wallhub reachable its pick stands: Starship leads and is the LIVE banner, the Soyuz is a secondary chip.
        let sel = MissionSelection.select(launches: noLive, prefs: LaunchPrefs(), featured: f, hubExpected: true, now: now)
        #expect(sel.focus?.rocket == "Starship" && sel.live?.rocket == "Starship" && sel.headline?.rocket == "Starship")
        #expect(!sel.offline && !sel.isPinned)
        #expect(sel.secondary.contains { $0.rocket.hasPrefix("Soyuz") })
    }

    @Test func eventSelectedOrEmptyFeedFallsBackCleanly() throws {
        let empty = Hub.parseFeatured(["reason": "none", "selected": nil, "secondary": []])
        #expect(empty.selected == nil && empty.secondary.isEmpty)
        let sel = MissionSelection.select(launches: [], prefs: LaunchPrefs(), featured: empty, hubExpected: true)
        #expect(sel.focus == nil && sel.offline)
    }
}

@Suite struct TimelineTests {
    @Test func durationsAndPublishedTimeline() throws {
        #expect(Launch.Milestone.seconds("PT2M33S") == 153)
        #expect(Launch.Milestone.seconds("-PT45M") == -2700)
        #expect(Launch.Milestone.seconds("P0DT1H0M0S") == 3600)
        #expect(Launch.Milestone.seconds("PT-38M") == -2280)
        #expect(Launch.Milestone.seconds("soon") == nil)
        let json = #"{"results":[{"id":"a","name":"Falcon 9 | X","net":"2026-11-20T00:00:00Z","status":{"abbrev":"Go"},"timeline":[{"type":{"abbrev":"MECO"},"relative_time":"PT2M27S"},{"type":{"abbrev":"Prop load"},"relative_time":"-PT35M"},{"type":{"abbrev":"bad"},"relative_time":"later"}]}]}"#
        let l = try #require(try SpaceAPI.parseLaunches(Data(json.utf8)).first)
        #expect(l.timeline.map(\.label) == ["Prop load", "MECO"] && l.timeline.last?.offset == 147)
    }
}

@Suite struct LookUpTests {
    @Test func lookAnglesFromAKnownGeometry() {
        let home = GeoPoint(latitude: 29.0, longitude: -81.0)
        // Straight overhead: elevation ~90°.
        #expect(Geo.lookAngles(from: home, latitude: 29.0, longitude: -81.0, altitudeKm: 420).elevation > 89)
        // Due north, 10° of latitude away: azimuth ~0°, well above the horizon but not high.
        let north = Geo.lookAngles(from: home, latitude: 39.0, longitude: -81.0, altitudeKm: 420)
        #expect((north.azimuth < 2 || north.azimuth > 358) && north.elevation > 10 && north.elevation < 30)
        // Due east: azimuth ~90°.
        let east = Geo.lookAngles(from: home, latitude: 29.0, longitude: -71.0, altitudeKm: 420)
        #expect(abs(east.azimuth - 90) < 6)
        // The far side of the planet is below the horizon.
        #expect(Geo.lookAngles(from: home, latitude: -29.0, longitude: 99.0, altitudeKm: 420).elevation < 0)
        let l = LookUp(azimuth: 112, elevation: 34.4, rising: true, until: Date(timeIntervalSince1970: 1000), test: false)
        #expect(l.headline == "ISS · rising in the ESE" && l.detail(now: Date(timeIntervalSince1970: 1000 - 170)) == "34° up · 3 min left")
    }
}

@Suite struct SleepTests {
    @Test func summaryUsesLastNightAndAveragesTheWeek() {
        let cal = Calendar.current
        let today7 = cal.date(bySettingHour: 7, minute: 0, second: 0, of: .now)!
        func night(_ daysAgo: Int, minutes: Int) -> SleepNight {
            let wake = cal.date(byAdding: .day, value: -daysAgo, to: today7)!
            return SleepNight(bed: wake.addingTimeInterval(-Double(minutes) * 60), wake: wake, asleepMinutes: minutes, inBedMinutes: minutes, awakeMinutes: 10, remMinutes: 90, coreMinutes: 240, deepMinutes: 60)
        }
        let now = today7.addingTimeInterval(3600)
        let s = SleepSummary.make(id: "p1", name: "Sam", source: "apple-watch", nights: [night(0, minutes: 420), night(1, minutes: 480), night(9, minutes: 600)], now: now)
        #expect(s.lastNight?.asleepMinutes == 420 && s.nights == 2 && s.averageAsleepMinutes == 450)
        #expect(s.lastNight?.hasStages == true && s.lastNight?.durationText == "7 h 00 m")
        // Only a summary is ever encoded: no sample arrays, just these fields.
        let keys = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])?.keys.sorted() ?? []
        #expect(keys == ["averageAsleepMinutes", "id", "lastNight", "name", "nights", "source", "updatedAt"])
        #expect(SleepSummary.make(id: "p", name: "x", source: "iphone", nights: [night(3, minutes: 400)], now: now).lastNight == nil)
        #expect(!SleepPrefs().share && !SleepPrefs().useHealth)
    }
}

@Suite struct BackgroundTests {
    @Test @MainActor func launchDayTakesOver() {
        let l = Launch(id: "z", name: "Starship | F15", rocket: "Starship", mission: "F15", provider: "SpaceX", net: .now.addingTimeInterval(600), imageURL: URL(string: "https://example.org/x.jpg"), credit: "SpaceX · CC BY 4.0")
        let p = BackgroundEngine.pool(for: BackdropContext(focus: l, themeBackdropID: Backdrop.dawn.id))
        // Public track (FD-STORE-7): launches are text only, so a launch never takes over the backdrop.
        #expect(p.reason != "launch day" && !p.items.contains { $0.id.hasPrefix("launch:") })
        #expect(!Backdrop.curated.isEmpty)
        #expect(!BackgroundEngine.pool(for: BackdropContext()).items.isEmpty)
    }
}

@Suite struct GlobeLabelTests {
    private let size = CGSize(width: 400, height: 400)

    @Test func projectionCentresTheFocusAndHidesTheFarSide() {
        let home = GeoPoint(latitude: 29.1, longitude: -81.0)
        let p = GlobeProjection(focus: home, distance: 3.5, size: size)
        let c = p.project(home)!
        #expect(abs(c.x - 200) < 0.5 && abs(c.y - 200) < 0.5)
        // East of the focus lands to the right, north of it lands higher on screen.
        #expect(p.project(GeoPoint(latitude: 29.1, longitude: -60))!.x > 200)
        #expect(p.project(GeoPoint(latitude: 45, longitude: -81))!.y < 200)
        // The antipode is behind the Earth; a spacecraft just past the limb is still hidden at the surface but visible in orbit.
        #expect(p.project(GeoPoint(latitude: -29.1, longitude: 99)) == nil)
        // The limb sits at the globe's apparent radius: asin(1 / 3.5) from the centre of a 34° view.
        let e = GlobeProjection(focus: GeoPoint(latitude: 0, longitude: 10), distance: 3.5, size: size)
        let limb = e.project(GeoPoint(latitude: 0, longitude: 10 + 73))!
        #expect(abs((limb.x - 200) - 200 * tan(asin(1 / 3.5)) / tan(17 * .pi / 180)) < 4)
        #expect(e.project(GeoPoint(latitude: 0, longitude: 10 + 80)) == nil)
        // In orbit the same longitude is still in view (given a view wide enough to hold it).
        let wide = GlobeProjection(focus: GeoPoint(latitude: 0, longitude: 10), distance: 3.5, size: CGSize(width: 600, height: 400))
        #expect(wide.project(GeoPoint(latitude: 0, longitude: 10 + 80), radius: 1.065) != nil)
        #expect(e.project(GeoPoint(latitude: 0, longitude: 10 + 80), radius: 1.065) == nil)
    }

    @Test func labelsAvoidEachOtherAndNeighbouringDots() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let s = CGSize(width: 110, height: 14)
        // Synthetic home and pad are 40 pt apart: the pad label goes right, home's goes left.
        let placed = GlobeLabelLayout.place([
            .init(id: "pad", anchor: CGPoint(x: 220, y: 150), size: CGSize(width: 70, height: 14), priority: 0),
            .init(id: "home", anchor: CGPoint(x: 180, y: 150), size: s, priority: 2),
            .init(id: "iss", anchor: CGPoint(x: 300, y: 152), size: CGSize(width: 24, height: 14), priority: 1),
        ], in: bounds)
        #expect(placed.count == 3)
        #expect(placed["home"]!.maxX < 180)
        let rects = Array(placed.values)
        for (i, a) in rects.enumerated() { for b in rects.dropFirst(i + 1) { #expect(!a.intersects(b)) } }
        for anchor in [CGPoint(x: 220, y: 150), CGPoint(x: 180, y: 150), CGPoint(x: 300, y: 152)] {
            #expect(!rects.contains { $0.contains(anchor) })
        }
        // No room at all: the label is dropped instead of being drawn over something.
        let tight = GlobeLabelLayout.place([.init(id: "a", anchor: CGPoint(x: 20, y: 10), size: CGSize(width: 200, height: 40), priority: 0)],
                                           in: CGRect(x: 0, y: 0, width: 60, height: 30))
        #expect(tight.isEmpty)
    }
}

@Suite struct DeviceIDTests {
    @Test func oneIdPerInstallSurvivesReinstall() {
        var saved: [String] = []
        // First launch ever: a new id, written to both stores.
        let first = ScreenPrefs.resolveDeviceID(keychain: nil, stored: nil, make: { "new-id" }) { saved.append($0) }
        #expect(first == "new-id" && saved == ["new-id"])
        // Reinstall: the app's files are gone, the Keychain is not — same id, files repaired, nothing new made.
        let again = ScreenPrefs.resolveDeviceID(keychain: "new-id", stored: nil, make: { "another" }) { saved.append($0) }
        #expect(again == "new-id" && saved == ["new-id", "new-id"])
        // Upgrade from a build that only kept the id with its files: that id is adopted into the Keychain.
        let adopted = ScreenPrefs.resolveDeviceID(keychain: nil, stored: "old-id", make: { "another" }) { saved.append($0) }
        #expect(adopted == "old-id" && saved.last == "old-id")
        // Both agree: nothing is written.
        let n = saved.count
        #expect(ScreenPrefs.resolveDeviceID(keychain: "x", stored: "x") { saved.append($0) } == "x" && saved.count == n)
    }
}
