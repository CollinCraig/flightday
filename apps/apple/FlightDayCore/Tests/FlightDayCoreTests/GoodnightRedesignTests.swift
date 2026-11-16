import Foundation
import Testing
@testable import FlightDayCore

private actor GoodnightWireRecorder {
    var sent: [GoodnightCommand] = []
    func send(_ command: GoodnightCommand) { sent.append(command) }
}
private enum GNFixture {
    static var calendar: Calendar { var value = Calendar(identifier: .gregorian); value.timeZone = TimeZone(secondsFromGMT: 0)!; return value }
    static func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    static func snapshot(contract: Int = 3, now: String = "2026-11-15T22:00:00Z", at: String? = "2026-11-16T06:45:00Z", source: String = "weekly", master: Bool = true, sound: String = "Rain", sleeping: Bool = false, connected: Bool = true, noData: Bool = false, skipped: Bool = false) -> GoodnightSnapshot {
        var entities: [String: HAEntity] = [:], mapping: [String: JSONValue] = [:]
        func add(_ key: String, _ state: String, _ attributes: [String: JSONValue] = [:]) {
            let id = contract == 3 ? "fixture." + key : FlightDayKeys.legacy[key]!
            mapping[key] = .string(id); entities[id] = HAEntity(entityID: id, state: state, attributes: attributes)
        }
        if !noData {
            add("alarm_enabled", master ? "on" : "off"); add("sleep_mode", sleeping ? "on" : "off")
            add("sleep_sound", sound, ["options": ["Off", "Rain", "Thunderstorm"]])
            for day in ["mon", "tue", "wed", "thu", "fri", "sat", "sun"] {
                add("alarm_" + day, "on"); add("wake_" + day, day == "sat" || day == "sun" ? "09:20:00" : "06:45:00")
            }
            if source == "override" || source == "delayed", let at { add("wake_override", at, ["has_date": true]) }
            if contract == 2, let at {
                entities["sensor.flightday_next_wake"] = HAEntity(entityID: "sensor.flightday_next_wake", state: at, attributes: ["source": .string(source), "armed": .bool(master), "skipped_today": .bool(skipped)])
            }
        }
        let next: JSONValue = ["at": at.map(JSONValue.string) ?? .null, "source": .string(source), "armed": .bool(master && !noData), "skipped_today": .bool(skipped)]
        let config: JSONValue = ["roles": ["goodnight_off": ["lights": "all", "media": "all"]]]
        return GoodnightSnapshot(contract: contract, connected: connected, entities: entities, model: ["entities": .object(mapping), "launch": ["next_wake": next]], roleConfig: config, now: date(now), calendar: calendar)
    }
    static var packageRoot: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
    static func source(_ file: String) throws -> String { try String(contentsOf: packageRoot.appendingPathComponent(file), encoding: .utf8) }
}

@Suite struct GoodnightRedesignTests {
    // GN-3: every supported next-wake shape, with both wire contracts.
    @Test(arguments: [2, 3]) func nextWakeFixtures(_ contract: Int) throws {
        let cases: [(String, String, String?, String)] = [
            ("weekly", "2026-11-15T22:00:00Z", "2026-11-16T06:45:00Z", "weekly"),
            ("one-time tomorrow", "2026-11-15T22:00:00Z", "2026-11-16T08:10:00Z", "override"),
            ("after midnight", "2026-11-16T00:30:00Z", "2026-11-16T06:45:00Z", "weekly"),
            ("delayed", "2026-11-15T22:00:00Z", "2026-11-16T08:10:00Z", "delayed"),
            ("today skipped", "2026-11-16T00:30:00Z", "2026-11-17T06:45:00Z", "weekly")]
        for (_, now, at, source) in cases {
            let snapshot = GNFixture.snapshot(contract: contract, now: now, at: at, source: source)
            #expect(snapshot.wake == at.map(GNFixture.date)); #expect(snapshot.defaultAlarm)
            #expect(snapshot.changedForDay == ["override", "delayed"].contains(source))
        }
        let off = GNFixture.snapshot(contract: contract, master: false)
        #expect(off.wake == GNFixture.date("2026-11-16T06:45:00Z")); #expect(off.defaultAlarm)
        let empty = GNFixture.snapshot(contract: contract, at: nil, noData: true)
        #expect(empty.wake == nil); #expect(!empty.defaultAlarm)
        #expect(GoodnightDraft(empty).subline(empty) == "Choose a wake time")
        let source = try GNFixture.source("Sources/FlightDayUI/GoodnightFlow.swift") + GNFixture.source("Sources/FlightDayUI/WakeControlView.swift")
        for forbidden in ["hour: 7", "hour: 6, minute: 30", "hour: 8, minute: 30", "07:00", "06:30", "08:30"] { #expect(!source.contains(forbidden)) }
    }
    // GN-5, GN-6: execute the real plan through an isolated wire recorder.
    @Test(arguments: [2, 3]) func unchangedEveningWritesOnlyGoodnight(_ contract: Int) async throws {
        let snapshot = GNFixture.snapshot(contract: contract), recorder = GoodnightWireRecorder()
        let commands = GoodnightPlan.commands(snapshot, GoodnightDraft(snapshot))
        try await GoodnightPlan.execute(commands, contract: contract, pairedScreen: contract == 3, send: { await recorder.send($0) })
        let calls = await recorder.sent
        #expect(calls.count == 1)
        #expect(calls.first?.action == (contract == 3 ? "goodnight" : nil))
        #expect(calls.first?.path == (contract == 2 ? "services/script/goodnight" : nil))
        #expect(calls.first?.data["wake_time"].isNull == true)
    }
    @Test(arguments: [2, 3]) func changesAreDatedAndNeverWeekly(_ contract: Int) async throws {
        let snapshot = GNFixture.snapshot(contract: contract)
        var draft = GoodnightDraft(snapshot); draft.shift(30)
        let commands = GoodnightPlan.commands(snapshot, draft), first = try #require(commands.first)
        #expect(commands.count == 2)
        if contract == 3 { #expect(first.action == "set_override"); #expect(first.data["at"].date == snapshot.wake?.addingTimeInterval(1800)) }
        else { #expect(first.data["entity_id"].string == "input_datetime.launch_override"); #expect(first.data["datetime"].string == "2026-11-16 07:15:00") }
        #expect(!commands.contains { ($0.data["entity_id"].string ?? "").contains("launch_time_") })
        #expect(!commands.contains { ($0.data["key"].string ?? "").hasPrefix("wake_") })
    }
    // GN-7: a remembered master Off does not become tomorrow's choice.
    @Test(arguments: [2, 3]) func alarmOffIsNotRemembered(_ contract: Int) throws {
        let snapshot = GNFixture.snapshot(contract: contract)
        var off = GoodnightDraft(snapshot); off.alarm = false; off.alarmTouched = true
        let first = GoodnightPlan.commands(snapshot, off)
        #expect(first.contains { contract == 3 ? $0.data["key"].string == "alarm_enabled" && $0.data["value"].bool == false : $0.data["alarm"].bool == false })
        let next = GNFixture.snapshot(contract: contract, master: false), draft = GoodnightDraft(next)
        #expect(draft.alarm)
        let calls = GoodnightPlan.commands(next, draft)
        #expect(calls.contains { contract == 3 ? $0.data["key"].string == "alarm_enabled" && $0.data["value"].bool == true : $0.data["alarm"].bool == true })
        #expect(!calls.contains { $0.action == "set_override" || $0.data["entity_id"].string == "input_datetime.launch_override" })
    }
    @Test func offDayCreatesOnlyOneTimeWakeWhenExplicitlyArmed() {
        let original = GNFixture.snapshot(at: nil, noData: true)
        var draft = GoodnightDraft(original); draft.wake = GNFixture.date("2026-11-16T10:10:00Z"); draft.alarm = true; draft.alarmTouched = true
        let calls = GoodnightPlan.commands(original, draft)
        #expect(calls.first?.action == "set_override")
        #expect(calls.filter { $0.action == "set_override" }.count == 1)
    }
    // GN-2, GN-8, GN-9: each fresh open derives household choices; local scope/disclosure reset.
    @Test func soundRestoresLastValidOptionAndOffPersists() {
        let snapshot = GNFixture.snapshot(sound: "Off")
        var draft = GoodnightDraft(snapshot)
        #expect(draft.sound == "Off"); draft.toggleSound(last: "Thunderstorm", options: snapshot.sounds); #expect(draft.sound == "Thunderstorm")
        draft.toggleSound(last: "Thunderstorm", options: snapshot.sounds); #expect(draft.sound == "Off")
        draft.toggleSound(last: "Removed sound", options: snapshot.sounds); #expect(draft.sound == "Rain")
        #expect(GoodnightDraft(snapshot).sound == "Off")
    }
    @Test(arguments: [2, 3]) func scopeAndDisclosureNeverPersist(_ contract: Int) {
        let snapshot = GNFixture.snapshot(contract: contract)
        var draft = GoodnightDraft(snapshot); draft.more = true; draft.scope = "bedroom"
        #expect(!GoodnightDraft(snapshot).more); #expect(GoodnightDraft(snapshot).scope == "house")
        #expect(snapshot.supportsScope == (contract == 3))
        let defaultPlan = GoodnightPlan.commands(snapshot, GoodnightDraft(snapshot))
        #expect(defaultPlan.allSatisfy { $0.data["scope"].isNull })
        let selected = GoodnightPlan.commands(snapshot, draft)
        #expect(selected.last?.data["scope"].string == (contract == 3 ? "bedroom" : nil))
    }
    @Test func quickTimesReadTheScheduleAndMidnightUsesToday() {
        let snapshot = GNFixture.snapshot(now: "2026-11-16T00:30:00Z")
        #expect(snapshot.quickTime(weekend: false)?.wire == "06:45:00")
        #expect(snapshot.quickTime(weekend: true)?.wire == "09:20:00")
        #expect(snapshot.caption == "Wake · Today, Monday")
        #expect(GNFixture.snapshot().caption == "Wake · Tomorrow, Monday")
    }
    @Test func weeklyReversionClearsOnlyTheOverride() {
        let snapshot = GNFixture.snapshot(at: "2026-11-16T08:10:00Z", source: "override")
        var draft = GoodnightDraft(snapshot); draft.wake = snapshot.weeklyWake; draft.useWeekly = true
        let calls = GoodnightPlan.commands(snapshot, draft)
        #expect(calls.first?.action == "set_override"); #expect(calls.first?.data["at"].isNull == true)
        #expect(calls.count == 2)
    }
    @Test func canonicalDemoShowsChangedWakeAndRespectsBedroomScope() async throws {
        let now = GNFixture.date("2026-11-15T22:00:00Z")
        let transport = DemoTransport(selection: .init(scenario: .clear, now: now, space: .snapshot), platform: "ios")
        let beforeModel = try await transport.command(["type": "flightday/model"])
        let before = try await transport.command(["type": "get_states"]).array.compactMap(HAEntity.init(json:))
        let snapshot = GoodnightSnapshot(contract: 3, connected: true, entities: Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) }), model: beforeModel, roleConfig: beforeModel["config"], now: now)
        var draft = GoodnightDraft(snapshot); draft.shift(15); draft.scope = "bedroom"
        try await GoodnightPlan.execute(GoodnightPlan.commands(snapshot, draft), contract: 3, pairedScreen: false) { command in
            _ = try await transport.action(command.action!, data: command.data)
        }
        let changed = try await transport.command(["type": "flightday/model"])
        #expect(changed["launch"]["next_wake"]["at"].date == draft.wake)
        await transport.tick(at: Date.now.addingTimeInterval(4))
        let after = try await transport.command(["type": "get_states"]).array.compactMap(HAEntity.init(json:))
        let states = Dictionary(uniqueKeysWithValues: after.map { ($0.id, $0) })
        let bedroom = beforeModel["config"]["roles"]["bedroom"].string
        for entity in before where entity.domain == "climate" || entity.domain == "light" && beforeModel["entity_info"][entity.id]["area_id"].string != bedroom {
            #expect(states[entity.id]?.state == entity.state)
        }
        let asleep = try await transport.command(["type": "flightday/model"])
        #expect(asleep["launch"]["scope"].string == "bedroom")
    }
    @Test(arguments: ["ios", "ipados", "macos", "watchos", "tvos"])
    func projectedDemoStillProvidesNextWake(_ platform: String) async throws {
        let now = try #require(DemoTimeResolver.parse("2026-11-15T22:00"))
        for scenario in [DemoHouse.Scenario.clear, .night] {
            let transport = DemoTransport(selection: .init(scenario: scenario, now: now, space: .snapshot), platform: platform)
            let client = DemoFlightDayClient(transport: transport), info = try await client.info()
            let model = try await client.command(["type": "flightday/model"])
            let raw = try await client.command(["type": "get_states"]).array.compactMap(HAEntity.init(json:))
            let projected = FlightDayModel(model).clientStates(raw, pairedScreen: info.principal == .screen)
            let snapshot = GoodnightSnapshot(contract: 3, connected: true, entities: Dictionary(projected.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new }), model: model, roleConfig: model["config"], now: now)
            #expect(snapshot.wake != nil, "Next wake missing for \(platform)")
            #expect(snapshot.defaultAlarm, "Alarm unexpectedly off for \(platform)")
            #expect(snapshot.sleeping == (scenario == .night), "Sleep mode missing for \(platform)")
            #expect(!snapshot.sounds.isEmpty, "Sound options missing for \(platform)")
            if info.principal == .screen {
                let ids = Set(projected.map(\.id))
                let allowed = Set(model["entity_info"].object.keys).union(model["entities"].object.values.compactMap(\.string)).union(FlightDayKeys.legacy.values).union(["input_datetime.launch_at", "input_datetime.launch_up_at", "input_datetime.launch_count_at", "input_text.launch_context", "input_boolean.back_to_bed"])
                #expect(ids.isSubset(of: allowed))
                // Settings retention never widens physical tile visibility.
                #expect(FlightDayModel(model).displayEntities(raw, pairedScreen: true).allSatisfy { model["entity_info"][$0.id].isNull == false })
            }
        }
    }
    @Test func unmappedRawStatesNeverRenderAndCannotSpoofSettingAliases() {
        let model = FlightDayModel(["entities": ["sleep_mode": "binary_sensor.mapped_sleep"], "entity_info": ["light.allowed": ["name": "Allowed", "domain": "light", "controllable": true]]])
        let raw = [HAEntity(entityID: "binary_sensor.mapped_sleep", state: "on"),
                   HAEntity(entityID: "input_boolean.sleep_mode", state: "off"),
                   HAEntity(entityID: "sensor.unmapped_private", state: "secret"),
                   HAEntity(entityID: "light.other_room", state: "on"),
                   HAEntity(entityID: "light.allowed", state: "off")]
        let values = model.clientStates(raw, pairedScreen: true)
        let byID = Dictionary(values.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        #expect(byID["sensor.unmapped_private"] == nil)
        #expect(byID["light.other_room"] == nil)
        #expect(byID["binary_sensor.mapped_sleep"]?.state == "on")
        #expect(byID["input_boolean.sleep_mode"]?.state == "on", "Alias must derive from the mapped helper, never raw spoofed state")
        #expect(model.displayEntities(values, pairedScreen: true).map(\.id) == ["light.allowed"])
        #expect(!model.canControlEntity("binary_sensor.mapped_sleep", pairedScreen: true))
        #expect(FlightDayModel(["entities": [:], "entity_info": [:]]).clientStates(raw, pairedScreen: true).isEmpty)
    }
    // GN-10: a single, bundled copy deck supplies every surface.
    @Test func copyDeckMatchesUIAndHasNoThemeWords() throws {
        #expect(GoodnightCopy.values.count >= 65)
        let catalog = try JSONValue.parse(Data(contentsOf: GNFixture.packageRoot.appendingPathComponent("Sources/FlightDayUI/Resources/Localizable.xcstrings")))
        for (key, value) in GoodnightCopy.values {
            #expect(catalog["strings"][key]["localizations"]["en"]["stringUnit"]["value"].string == value)
            for word in ["launch", "liftoff", "crew"] { #expect(!value.lowercased().contains(word)) }
        }
        #expect(GoodnightCopy.text("offline") == "House not connected · only this screen goes dark")
        #expect(GoodnightCopy.text("refused") == "The house did not confirm. Only this screen is in night mode.")
        #expect(WakeCopy.nextLine(EffectiveWake(state: .off, date: nil, overridden: false)) == "Next wake · Off")
    }
    // GN-11: sleep mode always wins; daytime on a living-room screen stays in its theme.
    @Test func nightPolicyAtBoundaries() {
        for hour in [0, 3, 20, 22, 23] {
            let at = GNFixture.date(String(format: "2026-11-16T%02d:00:00Z", hour))
            #expect(GoodnightPolicy.night(sleeping: false, personal: true, bedroom: false, now: at, calendar: GNFixture.calendar))
            #expect(GoodnightPolicy.night(sleeping: false, personal: false, bedroom: true, now: at, calendar: GNFixture.calendar))
            #expect(!GoodnightPolicy.night(sleeping: false, personal: false, bedroom: false, now: at, calendar: GNFixture.calendar))
        }
        let day = GNFixture.date("2026-11-16T12:00:00Z")
        #expect(!GoodnightPolicy.night(sleeping: false, personal: true, bedroom: false, now: day, calendar: GNFixture.calendar))
        #expect(GoodnightPolicy.night(sleeping: true, personal: false, bedroom: false, now: day, calendar: GNFixture.calendar))
    }
    // GN-12, GN-13: reject every climate/native escape at the actual executor seam.
    @Test func screenCannotSendNativeServicesOrClimate() async throws {
        let recorder = GoodnightWireRecorder()
        for command in [GoodnightCommand.service("services/script/goodnight", [:]), .service("services/climate/set_hvac_mode", [:]), .action("comfort_resume"), .action("set", ["key": "temp_night", "value": 70])] {
            do { try await GoodnightPlan.execute([command], contract: 3, pairedScreen: true, send: { await recorder.send($0) }); Issue.record("Unexpected allowed command") } catch {}
        }
        #expect(await recorder.sent.isEmpty)
        let snapshot = GNFixture.snapshot()
        try await GoodnightPlan.execute(GoodnightPlan.commands(snapshot, GoodnightDraft(snapshot)), contract: 3, pairedScreen: true, send: { await recorder.send($0) })
        #expect(await recorder.sent.count == 1)
    }
    @Test func nightUISourceHasNoAudioOrBrightnessOperation() throws {
        let source = try GNFixture.source("Sources/FlightDayUI/GoodnightFlow.swift")
        for api in ["AVAudio", "AVSpeech", "AudioServices", "UIScreen.main.brightness", "WKInterfaceDevice", "playSound(", "UIImpactFeedbackGenerator"] { #expect(!source.contains(api)) }
        #expect(source.contains("isHapticFeedbackEnabled: false"))
        for color in ["c2502e", "9a4428", "3a1811", "7d3522"] { #expect(source.contains(color)) }
        #expect(!source.contains("Image(")); #expect(!source.contains("Material"))
    }
    @Test func climateChoicesAreOutsideConfirmationAndOffLabelsAreExact() {
        #expect(!GoodnightPolicy.goodnightClimateInConfirmation)
        for state in ["manual_off", "fresh_air"] {
            #expect(GoodnightPolicy.needsClimateChoice(state: state) == GoodnightPolicy.goodnightClimateInConfirmation)
            #expect(GoodnightPolicy.needsClimateChoice(state: state, enabled: true))
            #expect(!GoodnightPolicy.needsClimateChoice(state: state, enabled: false))
        }
        #expect(!GoodnightPolicy.needsClimateChoice(state: "auto"))
        #expect(GoodnightCopy.text("stays_off") == "Off · stays off")
        #expect(GoodnightCopy.text("fresh_air") == "Fresh air · stays off")
    }
    // GN-14: native capture verifies D-pad; these guard the safety window and intended order.
    @Test func tvSafetyAndFocusOrder() {
        #expect(!GoodnightPolicy.acceptsSelect(openedAt: 100, now: 100.399))
        #expect(GoodnightPolicy.acceptsSelect(openedAt: 100, now: 100.401))
        #expect(GoodnightPolicy.focusOrder(scopeControl: true) == ["wake", "alarm", "sound", "scope", "primary", "more"])
        #expect(GoodnightPolicy.focusOrder(scopeControl: false) == ["wake", "alarm", "sound", "primary", "more"])
    }
    // GN-15: sleeping has one authoritative route; a free edit cannot submit Goodnight again.
    @Test func asleepCannotWriteThroughFreeTimeEditor() {
        let snapshot = GNFixture.snapshot(sleeping: true)
        var draft = GoodnightDraft(snapshot); draft.shift(-15)
        #expect(GoodnightPlan.commands(snapshot, draft).isEmpty)
        #expect(GoodnightPolicy.focusOrder(scopeControl: true, asleep: true) == ["delay", "sound", "primary", "more"])
    }
    // GN-17: calm fixed-size confirmation; Off and Fresh air never hold it.
    @Test func confirmationIsAtMostFiveLinesAndUnderThreeSeconds() {
        let snapshot = GNFixture.snapshot()
        let lines = GoodnightConfirmation.lines(snapshot: snapshot, draft: GoodnightDraft(snapshot), thermostat: GoodnightCopy.text("stays_off"))
        #expect(lines.count == 5); #expect(lines.last?.1 == "Off · stays off")
        #expect(GoodnightPolicy.confirmationSeconds <= 3)
    }
    @Test(arguments: ["manual_off", "fresh_air"])
    func offAndFreshAirConfirmationNeverHoldOrSendClimate(_ state: String) async throws {
        #expect(!GoodnightPolicy.needsClimateChoice(state: state))
        let snapshot = GNFixture.snapshot(), draft = GoodnightDraft(GNFixture.snapshot())
        let recorder = GoodnightWireRecorder()
        try await GoodnightPlan.execute(GoodnightPlan.commands(snapshot, draft), contract: 3, pairedScreen: true) { await recorder.send($0) }
        let calls = await recorder.sent
        #expect(calls.count == 1); #expect(calls.first?.action == "goodnight")
        let label = GoodnightCopy.text(state == "manual_off" ? "stays_off" : "fresh_air")
        #expect(GoodnightConfirmation.lines(snapshot: snapshot, draft: draft, thermostat: label).count <= 5)
        #expect(GoodnightPolicy.confirmationSeconds < 3)
    }
    // GN-18, GN-19: automation without an explicit time uses the identical non-mutating plan.
    @Test func repeatedAutomationStillRunsOnlyTheHouseRoutine() {
        let snapshot = GNFixture.snapshot(sleeping: true)
        let commands = GoodnightPlan.commands(snapshot, GoodnightDraft(snapshot), repeatWhileAsleep: true)
        #expect(commands.count == 1); #expect(commands.first?.action == "goodnight")
    }
    @Test func offlineDoesNothingToTheHouse() async throws {
        let snapshot = GNFixture.snapshot(connected: false), recorder = GoodnightWireRecorder()
        try await GoodnightPlan.execute(GoodnightPlan.commands(snapshot, GoodnightDraft(snapshot)), contract: 3, pairedScreen: true, send: { await recorder.send($0) })
        #expect(await recorder.sent.isEmpty)
        #expect(GoodnightConfirmation.lines(snapshot: snapshot, draft: GoodnightDraft(snapshot), thermostat: nil).isEmpty)
    }
    // GN-1/4/16: stable destinations checked here; frame and Dynamic Type acceptance is native capture.
    @Test func capabilityDestinationsArePresent() throws {
        let ui = try GNFixture.source("Sources/FlightDayUI/GoodnightFlow.swift")
        let areas = try GNFixture.source("Sources/FlightDayUI/Areas.swift")
        let destinations: [(String, String)] = [
            ("wake", "gn-wake-block"), ("alarm", "gn-alarm"), ("sound toggle", "gn-sound"), ("off policy", "gn-power"), ("scope", "gn-power"),
            ("weekly reset", "gn-weekly"), ("event", "gn-first-event"), ("quick weekday", "gn-weekday"), ("quick weekend", "gn-weekend"),
            ("who", "gn-who"), ("up by", "gn-up-by"), ("delay/cancel", "gn-delay-more"), ("weekly strip", "gn-schedule"), ("bedtime", "gn-schedule"),
            ("volume", "gn-volume"), ("unmute", "gn-unmute"), ("sound notice", "sound_here"), ("thermostat label", "gn-thermostat"),
            ("climate moved to House", "gn-cabin-climate"), ("comfort editor", "gn-comfort"), ("night look", "gn-look"), ("try night", "gn-preview-night"),
            ("try alarm", "gn-preview-alarm"), ("alarm settings", "gn-alarm-settings"), ("wake now", "wake_now"), ("confirmation", "gn-confirmation"),
            ("last night", "gn-last-night"), ("time format", "gn-time-format")]
        for (_, id) in destinations { #expect(ui.contains(id)) }
        for outside in ["BackToBedButton()", "GoodnightLogView", "TrainingView()", "SleepTile()"] { #expect(areas.contains(outside)) }
        #expect(GoodnightPolicy.minimumTarget >= 44)
        #expect(GoodnightPolicy.groups == ["wake", "sound", "house", "screen", "try", "alarm_settings"])
        #expect(ui.contains(".minimumScaleFactor(0.5)"))
        #expect(ui.contains("let sticky = typeSize.isAccessibilitySize"))
    }
}
