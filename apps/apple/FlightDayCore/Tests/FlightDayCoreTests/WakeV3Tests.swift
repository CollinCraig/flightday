import Foundation
import Testing
import FlightDayUI
@testable import FlightDayCore

private final class WakeTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Double = 0
    func read() -> Double { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ by: Double) { lock.lock(); value += by; lock.unlock() }
    func gate() -> WakeCallGate { WakeCallGate(now: { self.read() }, pause: { self.advance($0) }) }
}
private enum WakeV3Fixture {
    static func read(_ name: String, folder: String = "wake-control") throws -> JSONValue {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/" + folder))
        return try JSONValue.parse(Data(contentsOf: url))
    }
    static let screen = HAConnection(baseURL: URL(string: "https://wake-test.invalid")!, token: "test-only", mode: .v3, pairedScreen: true)
}
private actor WakeWireFake: FlightDayWire {
    let principal: String
    var model: JSONValue
    var calls: [JSONValue] = []
    let messages: JSONValue
    let eventName: String?
    private var errorCode: String?
    private let throwsError: Bool
    private var continuations: [AsyncThrowingStream<JSONValue, Error>.Continuation] = []
    init(principal: String = "screen", alarm: Bool = true, eventName: String? = nil, errorCode: String? = nil, throwsError: Bool = false) throws {
        self.principal = principal; self.eventName = eventName; self.errorCode = errorCode; self.throwsError = throwsError
        messages = try WakeV3Fixture.read("v3-messages")
        var value = try WakeV3Fixture.read("model", folder: "ha-v3").object
        var config = value["config"]!.object
        var screen = config["screens"]!.array[0].object; screen["alarm"] = .bool(alarm); screen["area"] = config["roles"]?["bedroom"] ?? "bedroom"
        config["screens"] = [.object(screen)]; value["config"] = .object(config); value["launch"] = messages["launch"]
        model = .object(value)
    }
    func setAlarm(_ enabled: Bool) {
        var value = model.object, config = model["config"].object, screen = model["config"]["screens"].array[0].object
        screen["alarm"] = .bool(enabled); config["screens"] = [.object(screen)]; value["config"] = .object(config); model = .object(value)
    }
    func setError(_ code: String?) { errorCode = code }
    func command(_ value: JSONValue) throws -> JSONValue {
        calls.append(value)
        switch value["type"].string {
        case "flightday/info": return ["contract": 3, "principal": .string(principal), "screen_id": "scr_sample", "min_client": ["apple": "0"]]
        case "flightday/model": return model
        case "get_states": return []
        case "flightday/action":
            if let errorCode {
                if throwsError { throw FlightDayCommandError(messages["errors"][errorCode]["error"]["code"].string ?? errorCode) }
                return ["ok": false, "code": .string(errorCode), "message": "untrusted server wording"]
            }
            return value["action"].string == "wake_delay" ? messages["delay_response"] : messages["cancel_response"]
        default: throw FlightDayCommandError("unexpected_command")
        }
    }
    func subscribe(_ value: JSONValue) -> AsyncThrowingStream<JSONValue, Error> {
        calls.append(value)
        let pair = AsyncThrowingStream<JSONValue, Error>.makeStream(); continuations.append(pair.continuation)
        if value["type"].string == "flightday/subscribe", let eventName {
            var current = model.object; current["launch"] = messages[eventName == "wake_delayed" ? "delayed_launch" : "cancelled_launch"]; model = .object(current)
            let event: JSONValue = ["kind": "event", "event": messages[eventName]]
            pair.continuation.yield(event); pair.continuation.yield(event); pair.continuation.finish()
        }
        return pair.stream
    }
    func close() { continuations.forEach { $0.finish() }; continuations = [] }
}
private actor WakeLegacyFake {
    var calls: [(String, String, JSONValue?)] = []
    let messages: JSONValue
    init() throws { messages = try WakeV3Fixture.read("v3-messages") }
    func send(_ path: String, method: String, body: JSONValue?) throws -> Data {
        calls.append((path, method, body))
        if path.hasPrefix("states/") { return JSONValue.object(["state": messages["launch"]["next_wake"]["at"], "attributes": ["armed": true, "source": "schedule", "state": "countdown", "up_by": "12:00", "label": "11:30 AM"]]).data }
        if path.contains("wake_delay") { return messages["delay_response"].data }
        return JSONValue.object(["ok": true, "cancelled_wake": messages["launch"]["next_wake"]["at"], "ran": [], "warnings": []]).data
    }
}
private actor WakeConcurrencyProbe {
    var active = 0
    var maximum = 0
    var starts: [Double] = []
    func call(_ clock: WakeTestClock) async {
        active += 1; maximum = max(maximum, active); starts.append(clock.read())
        await Task.yield(); active -= 1
    }
}

@Suite struct WakeV3Tests {
    @Test func legacyAdapterUsesResponseScriptsAndSensorThroughFake() async throws {
        let fake = try WakeLegacyFake(), clock = WakeTestClock()
        let service = try HAWakeControlService(info: FlightDayInfo(contract: 2), gate: clock.gate(), send: { try await fake.send($0, method: $1, body: $2) })
        _ = try await service.nextWake(); #expect(try await service.delayBounds() == nil)
        _ = try await service.delay(WakeDelayRequest(target: .minutes(30), by: "Apple TV", dryRun: true))
        _ = try await service.cancel(WakeCancelRequest(by: "Apple TV", dryRun: true))
        _ = try await service.cancel(WakeCancelRequest(by: "Apple TV", dryRun: false))
        let calls = await fake.calls
        #expect(calls[0].0 == "states/sensor.flightday_next_wake")
        #expect(calls[1].0 == "services/script/flightday_wake_delay?return_response")
        #expect(calls[2].0 == "services/script/flightday_wake_cancel?return_response")
        #expect(calls[2].2?["by"].string == "Apple TV")
        #expect(calls[2].2?["dry_run"].bool == true && calls[3].2?["dry_run"].bool == false)
        _ = try await service.delay(WakeDelayRequest(target: .minutes(30), by: "TV", dryRun: false))
        #expect(clock.read() == 10)
    }
    @Test(arguments: ["screen", "user"])
    func v3AdaptersUseOnlyActionsAndModel(_ principal: String) async throws {
        let wire = try WakeWireFake(principal: principal), clock = WakeTestClock()
        var connection = WakeV3Fixture.screen; connection.pairedScreen = principal == "screen"
        let client = FlightDayV3Client(connection, wire: wire, rest: { _, _, _ in Issue.record("Native REST forbidden for v3 wake"); throw FlightDayCommandError("forbidden") }, wakeGate: clock.gate())
        let info = try await client.info()
        let service = try V3WakeControlService(info: info, command: { try await client.command($0) })
        let next = try await service.nextWake()
        let readBounds = try await service.delayBounds(), limits = try #require(readBounds)
        #expect(next.source == "weekly" && next.armed); #expect(limits.upBy != nil)
        let preview = try await service.delay(WakeDelayRequest(target: .minutes(30), by: "Never sent", dryRun: true))
        let confirmedAt = try #require(preview.wakeAt)
        _ = try await service.delay(WakeDelayRequest(target: .at(confirmedAt), by: "Never sent", dryRun: false))
        _ = try await service.cancel(WakeCancelRequest(by: "Never sent", dryRun: true))
        _ = try await service.cancel(WakeCancelRequest(by: "Never sent", dryRun: false))
        let messages = try WakeV3Fixture.read("v3-messages"), calls = await wire.calls
        #expect(calls.contains(messages["delay_request"])); #expect(calls.contains(messages["cancel_request"]))
        for call in calls {
            #expect(call["type"].string?.hasPrefix("flightday/") == true)
            #expect(call["data"]["by"].isNull && call["screen_id"].isNull)
        }
    }
    @Test func nonAlarmScreenCannotSendWakeAction() async throws {
        let wire = try WakeWireFake(alarm: false), client = FlightDayV3Client(WakeV3Fixture.screen, wire: wire)
        let info = try await client.info(), model = try await client.currentModel()
        #expect(!WakeControlAccess.controlsVisible(info: info, model: model))
        await #expect(throws: FlightDayCommandError.self) { try await client.action("wake_delay", data: ["minutes": 30]) }
        await #expect(throws: FlightDayCommandError.self) { try await client.action("wake_cancel", data: ["scope": "today"]) }
        let calls = await wire.calls; #expect(calls.allSatisfy { $0["type"].string != "flightday/action" })
    }
    @Test func screenAlarmPreferenceRederivesOnEveryProjection() throws {
        let base = try WakeV3Fixture.read("model", folder: "ha-v3")
        let info = FlightDayInfo(contract: 3, principal: .screen, screenID: "scr_sample")
        for allowed in [false, true, false] {
            var model = base.object, config = base["config"].object, screen = base["config"]["screens"].array[0].object
            screen["alarm"] = .bool(allowed); config["screens"] = [.object(screen)]; model["config"] = .object(config)
            #expect(WakeControlAccess.controlsVisible(info: info, model: .object(model)) == allowed)
        }
    }
    @Test func fifoGateSerializesAndSpacesLiveWrites() async throws {
        let clock = WakeTestClock(), gate = clock.gate(), probe = WakeConcurrencyProbe()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<6 { group.addTask { try await gate.perform { await probe.call(clock) } } }
            try await group.waitForAll()
        }
        #expect(await probe.maximum == 1)
        let starts = await probe.starts; #expect(starts.count == 6)
        for pair in zip(starts, starts.dropFirst()) { #expect(pair.1 - pair.0 >= 10) }
    }
    @Test func dryRunsSerializeButDoNotConsumeOrWaitForQuota() async throws {
        let clock = WakeTestClock(), gate = clock.gate(), probe = WakeConcurrencyProbe()
        for live in [false, false, true, false, true] {
            try await gate.perform(consumesRateLimit: live) { await probe.call(clock) }
        }
        let starts = await probe.starts
        #expect(starts == [0, 0, 0, 0, 10]); #expect(await probe.maximum == 1)
    }
    @Test(arguments: [false, true])
    func serverRateLimitReservesWindowWithoutRetry(_ thrown: Bool) async throws {
        let clock = WakeTestClock(), gate = clock.gate()
        if thrown {
            do { let _: JSONValue = try await gate.perform(consumesRateLimit: false) { throw FlightDayCommandError("rate_limited") }; Issue.record("Expected refusal") }
            catch let error as FlightDayCommandError { #expect(error.code == "rate_limited") }
        } else {
            let _: JSONValue = try await gate.perform(consumesRateLimit: false, isRateLimited: { $0["code"].string == "rate_limited" }) { ["ok": false, "code": "rate_limited"] }
        }
        // Validation still runs immediately; only a later explicit live write waits.
        try await gate.perform(consumesRateLimit: false) { #expect(clock.read() == 0) }
        try await gate.perform { #expect(clock.read() == 10) }
    }
    @Test(arguments: [false, true])
    func unauthorizedIsSilentAndSuppressesStaleScreenControls(_ thrown: Bool) async throws {
        let wire = try WakeWireFake(errorCode: "unauthorized", throwsError: thrown), clock = WakeTestClock()
        let client = FlightDayV3Client(WakeV3Fixture.screen, wire: wire, wakeGate: clock.gate())
        let info = try await client.info()
        let service = try V3WakeControlService(info: info, command: { try await client.command($0) })
        let reply = try await service.delay(WakeDelayRequest(target: .minutes(30), by: "TV", dryRun: true))
        #expect(reply.code == "unauthorized" && reply.message.isEmpty)
        await #expect(throws: FlightDayCommandError.self) { try await client.action("wake_cancel", data: ["scope": "today", "dry_run": true]) }
        let calls = await wire.calls; #expect(calls.filter { $0["type"].string == "flightday/action" }.count == 1)
        let model = try await client.currentModel()
        #expect(!WakeControlAccess.controlsVisible(info: info, model: model, refused: true))
        // Only a changed policy projection or a new session restores the affordance.
        await wire.setAlarm(false); _ = try await client.command(["type": "flightday/model"])
        await wire.setAlarm(true); await wire.setError(nil); _ = try await client.command(["type": "flightday/model"])
        let restored = try await service.delay(WakeDelayRequest(target: .minutes(30), by: "TV", dryRun: true))
        #expect(restored.ok)
    }
    @Test(arguments: ["unauthorized", "rate_limited"])
    func extraCodesHaveExplicitCopyPolicies(_ code: String) throws {
        let error: JSONValue = ["ok": false, "code": .string(code), "message": "Untrusted server wording"]
        let delay = try WakeDelayReply(json: error), cancel = try WakeCancelReply(v3: error)
        let expected = code == "unauthorized" ? "" : "Please wait a moment before trying again."
        #expect(delay.message == expected && cancel.message == expected)
        #expect(WakeCopy.text("wake.error." + code) == expected)
    }
    @Test func v3BoundsStayOnWakeDateAndExposeUpByWithoutSensors() throws {
        let messages = try WakeV3Fixture.read("v3-messages"), limits = try WakeDelayBounds(launch: messages["launch"])
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        #expect(limits.date(hour: 11, minute: 29, calendar: calendar) == nil)
        #expect(limits.date(hour: 11, minute: 45, calendar: calendar) != nil)
        #expect(limits.date(hour: 23, minute: 1, calendar: calendar) == nil)
        #expect(limits.upBy == messages["launch"]["next_wake"]["delay"]["up_by"].date)
        #expect(!limits.contains(limits.wake.addingTimeInterval(86400), calendar: calendar))
        #expect(throws: (any Error).self) { try WakeDelayBounds(launch: ["next_wake": ["at": "bad"]]) }
        #expect(throws: (any Error).self) { try NextWakeStatus(launch: ["state": "idle"]) }
        #expect(try NextWakeStatus(launch: ["state": "idle", "next_wake": .null]).armed == false)
    }
    @Test(arguments: ["wake_delayed", "wake_cancelled"])
    func eventRefreshesModelAndDeduplicates(_ name: String) async throws {
        let wire = try WakeWireFake(eventName: name), client = FlightDayV3Client(WakeV3Fixture.screen, wire: wire)
        var changes = 0, refreshed = JSONValue.null
        do {
            let stream = try await client.events()
            for try await item in stream {
                if case .launch(let launch) = item { refreshed = launch["next_wake"] }
                if case .wall(let event) = item {
                    switch event.action { case .wakeDelayed, .wakeCancelled: changes += 1; default: break }
                }
            }
        } catch {} // The recorded finite subscription deliberately ends.
        let messages = try WakeV3Fixture.read("v3-messages")
        #expect(changes == 1)
        #expect(refreshed == messages[name == "wake_delayed" ? "delayed_launch" : "cancelled_launch"]["next_wake"])
        let calls = await wire.calls
        #expect(calls.filter { $0["type"].string == "flightday/model" }.count == 2)
        for call in calls { #expect(call["type"].string?.hasPrefix("flightday/") == true || ["get_states", "subscribe_entities"].contains(call["type"].string ?? "")) }
        await client.close()
    }
    @Test @MainActor func runningWakeReturnsToSilentNightAndInactiveWakeStaysPut() throws {
        let messages = try WakeV3Fixture.read("v3-messages"), at = try #require(messages["launch"]["launch_at"].date)
        let event = try #require(FlightDayV3Client.wallEvent(messages["wake_delayed"], model: ["launch": messages["launch"]], base: WakeV3Fixture.screen.baseURL))
        #expect(NightState.alarm(at: at).applying(event) == .night(sound: "Off", soundURL: nil, volume: nil))
        #expect(NightState.awake.applying(event) == .awake)
        let router = Router(); router.alarmAt = at; router.sheet = .sequence; router.apply(event)
        #expect(router.previewNight && router.sheet == nil)
        let home = HomeStore(); home.wallEvent = event
        #expect(home.wakeNightMessage?.hasPrefix("Wake delayed to ") == true)
        #expect(home.audioEvent == nil)
    }
    @Test func v3CancelPayloadAndCodeBasedCopy() throws {
        let messages = try WakeV3Fixture.read("v3-messages"), reply = try WakeCancelReply(v3: messages["cancel_response"])
        #expect(reply.backToSleep); #expect(reply.nextWake == messages["cancelled_launch"]["next_wake"])
        for code in WakeControlCopy.errorCodes {
            let failure = try WakeCancelReply(v3: ["ok": false, "code": .string(code), "message": "Do not display me"])
            #expect(failure.message == WakeCopy.text("wake.error." + code))
        }
    }
    @Test func copyKeysMatchBothBundlesAndApprovedWording() {
        #expect(WakeCopy.text("wake.delay") == "Delay wake")
        #expect(WakeCopy.text("wake.cancel_today") == "Cancel today's wake")
        #expect(WakeCopy.text("wake.delayed", time: "10:45 AM") == "Wake delayed to 10:45 AM")
        #expect(WakeCopy.text("wake.delay_preview", time: "10:45 AM") == "Delay to 10:45 AM?")
        #expect(WakeCopy.text("wake.cancelled") == "Today's wake cancelled")
        for (key, value) in WakeCopy.values { #expect(ThemeCopy.text(key) == value) }
    }
    @Test func canonicalDemoProjectsNextWakeAndDryRunDoesNotMutateIt() async throws {
        let now = try #require(DemoTimeResolver.parse("2026-11-16T05:00"))
        let transport = DemoTransport(selection: .init(scenario: .clear, now: now), platform: "ios")
        let before = try await transport.command(["type": "flightday/model"])
        let bounds = try WakeDelayBounds(launch: before["launch"])
        #expect(bounds.wake > now); #expect(bounds.upBy == nil, "Canonical midnight helper means no up-by deadline")
        let preview = try await transport.command(["type": "flightday/action", "action": "wake_delay", "data": ["minutes": 15, "dry_run": true]])
        #expect(preview["ok"].bool == true)
        let unchanged = try await transport.command(["type": "flightday/model"])
        #expect(unchanged["launch"] == before["launch"])
        _ = try await transport.command(["type": "flightday/action", "action": "wake_delay", "data": ["at": preview["wake_at"], "dry_run": false]])
        let after = try await transport.command(["type": "flightday/model"])
        #expect(after["launch"]["next_wake"]["at"] == preview["wake_at"])
        let cancel = try await transport.command(["type": "flightday/action", "action": "wake_cancel", "data": ["scope": "today", "dry_run": true]])
        #expect(cancel["ok"].bool == true)
        let stillArmed = try await transport.command(["type": "flightday/model"])
        #expect(stillArmed["launch"]["next_wake"] == after["launch"]["next_wake"])
    }
    @Test func v3RejectsUnknownDataAndDoesNotRollOverAClockTime() throws {
        try WakeV3Request.validate("wake_delay", data: ["minutes": 5, "force": false, "dry_run": true])
        let invalid: [JSONValue] = [["minutes": 4], ["minutes": 241], ["minutes": 15, "at": "11:30"], ["minutes": 15, "by": "forged"], ["at": "11:30", "force": "yes"]]
        for data in invalid {
            #expect(throws: FlightDayCommandError.self) { try WakeV3Request.validate("wake_delay", data: data) }
        }
        #expect(throws: FlightDayCommandError.self) { try WakeV3Request.validate("wake_cancel", data: ["scope": "week"]) }
    }
    @Test(arguments: [false, true])
    func rateLimitedResponseIsPlainAndNeverRetriedAutomatically(_ thrown: Bool) async throws {
        let wire = try WakeWireFake(errorCode: "rate_limited", throwsError: thrown), client = FlightDayV3Client(WakeV3Fixture.screen, wire: wire)
        let info = try await client.info()
        let service = try V3WakeControlService(info: info, command: { try await client.command($0) })
        let reply = try await service.delay(WakeDelayRequest(target: .minutes(30), by: "TV", dryRun: true))
        #expect(!reply.ok && reply.code == "rate_limited"); #expect(reply.message == "Please wait a moment before trying again.")
        let calls = await wire.calls; #expect(calls.filter { $0["type"].string == "flightday/action" }.count == 1)
    }
}
