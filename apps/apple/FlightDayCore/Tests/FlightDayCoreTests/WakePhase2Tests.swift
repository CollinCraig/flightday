import Foundation
import Testing
@testable import FlightDayCore

private actor WakePhase2Spy: WakeControlService {
    nonisolated let cancelSupportsDryRun: Bool
    let wake: NextWakeStatus
    var delayCalls: [WakeDelayRequest] = []
    var cancelCalls: [WakeCancelRequest] = []
    var delayReplies: [WakeDelayReply]
    var cancelReplies: [WakeCancelReply]
    var nextCalls = 0
    init(wake: NextWakeStatus, supportsDryRun: Bool = true, replies: [WakeDelayReply] = [], cancelReplies: [WakeCancelReply] = []) { self.wake = wake; cancelSupportsDryRun = supportsDryRun; delayReplies = replies; self.cancelReplies = cancelReplies }
    func nextWake() async throws -> NextWakeStatus { nextCalls += 1; return wake }
    func delay(_ request: WakeDelayRequest) async throws -> WakeDelayReply { delayCalls.append(request); return delayReplies.removeFirst() }
    func cancel(_ request: WakeCancelRequest) async throws -> WakeCancelReply {
        cancelCalls.append(request)
        if !cancelReplies.isEmpty { return cancelReplies.removeFirst() }
        return try WakeCancelReply(json: ["ok": true, "cancelled_wake": .string(ISO8601DateFormatter().string(from: wake.at!)), "ran": [], "warnings": []])
    }
    func history(since: Date, until: Date) async throws -> [WakeRun] { [] }
}
private actor WakeCooldownHold {
    private var started = false
    private var released = false
    private var sleeper: CheckedContinuation<Void, Never>?
    func pause() async {
        started = true
        if released { return }
        await withCheckedContinuation { sleeper = $0 }
    }
    func waitUntilStarted() async -> Bool {
        for _ in 0..<100 {
            if started { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
    func release() { released = true; sleeper?.resume(); sleeper = nil }
}
@Suite @MainActor struct WakePhase2Tests {
    func wake(at: Date = .now, armed: Bool = true, source: String = "override") throws -> NextWakeStatus {
        try NextWakeStatus(json: ["state": .string(ISO8601DateFormatter().string(from: at)), "attributes": ["armed": .bool(armed), "source": .string(source), "state": "armed", "up_by": "12:00", "label": "11:30 AM"]])
    }
    func success(at: Date = .now.addingTimeInterval(3600)) throws -> WakeDelayReply {
        try WakeDelayReply(json: ["ok": true, "wake_at": .string(ISO8601DateFormatter().string(from: at)), "previous": .null, "state_before": "armed", "ran": [], "warnings": []])
    }
    @Test(arguments: ["30 minutes", "half an hour", "half hour", "30"])
    func parsesMinutes(_ text: String) throws { #expect(try WakeIntentParsing.target(text) == .minutes(30)) }
    @Test func parsesTimesAndRejectsAmbiguity() throws {
        #expect(try WakeIntentParsing.target("11:30") == .at("11:30"))
        #expect(try WakeIntentParsing.target("11:30 PM") == .at("23:30"))
        #expect(throws: (any Error).self) { try WakeIntentParsing.target("30 minutes at 11:30") }
        #expect(throws: (any Error).self) { try WakeIntentParsing.target("25:30") }
    }
    @Test func nextSensorAndSpokenOverride() throws {
        #expect(try wake().spoken.contains("changed for this day only"))
        #expect(try wake(armed: false).spoken == "Your wake is off.")
        #expect(throws: (any Error).self) { try NextWakeStatus(json: ["state": "unavailable", "attributes": ["armed": true, "source": "override", "state": "armed"]]) }
    }
    @Test func cancelBodyCarriesExplicitDryRun() throws {
        let request = try WakeCancelRequest(by: "Apple TV", dryRun: true)
        #expect(request.body.object.keys.sorted() == ["by", "dry_run", "scope"])
        #expect(request.body["scope"].string == "today")
        #expect(request.body["dry_run"] == .bool(true))
    }
    @Test func cancelDryRunThenExplicitConfirmation() async throws {
        let at = Date.now, spy = WakePhase2Spy(wake: try wake(at: at))
        let flow = WakeCancelFlow(service: spy, by: "iPhone")
        await flow.confirm(); #expect(await spy.cancelCalls.isEmpty)
        await flow.preview(now: at); #expect(flow.prompt?.hasPrefix("Cancel today's") == true)
        let previews = await spy.cancelCalls; #expect(previews.count == 1); #expect(previews.first?.dryRun == true)
        #expect(await spy.nextCalls == 0)
        await flow.confirm(); #expect(flow.result?.ok == true)
        let calls = await spy.cancelCalls; #expect(calls.map(\.dryRun) == [true, false])
        await flow.confirm(); #expect(await spy.cancelCalls.count == 2)
    }
    @Test func olderAdapterKeepsReadOnlyPreviewFallback() async throws {
        let at = Date.now, spy = WakePhase2Spy(wake: try wake(at: at), supportsDryRun: false)
        let flow = WakeCancelFlow(service: spy, by: "Watch")
        await flow.preview(now: at); await flow.confirm()
        let calls = await spy.cancelCalls; #expect(calls.map(\.dryRun) == [nil]); #expect(await spy.nextCalls == 1)
    }
    @Test func cancelDoesNotPretendTomorrowIsToday() async throws {
        let now = Date.now, later = now.addingTimeInterval(2*86400), spy = WakePhase2Spy(wake: try wake(at: later))
        let flow = WakeCancelFlow(service: spy, by: "Apple TV")
        await flow.preview(now: now); await flow.confirm(); #expect(flow.prompt == nil); let calls = await spy.cancelCalls; #expect(calls.count == 1); #expect(calls.first?.dryRun == true)
    }
    @Test func cancelRecordedResponseIsDistinctFromDelay() throws {
        let url = try #require(Bundle.module.url(forResource: "cancel-v1", withExtension: "json", subdirectory: "Fixtures/wake-control"))
        let recorded = try JSONValue.parse(Data(contentsOf: url))
        #expect(try WakeCancelRequest(by: "Apple TV", dryRun: true).body == recorded["preview"]["request"])
        #expect(try WakeCancelRequest(by: "Apple TV", dryRun: false).body == recorded["confirm"]["request"])
        let raw = recorded["confirm"]["response"]
        #expect(throws: (any Error).self) { try WakeDelayReply(json: raw) }
        let reply = try WakeCancelReply(json: raw)
        #expect(reply.cancelledAt == recorded["preview"]["response"]["cancelled_wake"].date)
        #expect(WakeSpeech.cancelResult(reply).contains("Back to sleep"))
        #expect(WakeSpeech.cancelResult(reply).contains("Heating hold couldn't be restored; left as is"))
        let wrapped = try WakeCancelReply(json: ["service_response": raw])
        #expect(wrapped == reply)
        #expect(try WakeCancelReply(v3: raw) == reply)
        #expect(throws: (any Error).self) { try WakeCancelReply(json: ["ok": true, "ran": [], "warnings": []]) }
        #expect(throws: (any Error).self) { try WakeCancelReply(json: ["ok": true, "cancelled_wake": .null, "ran": [1], "warnings": []]) }
    }
    @Test func voiceDryRunThenConfirmationThenMutation() async throws {
        let at = Date.now.addingTimeInterval(3600), reply = try success(at: at)
        let spy = WakePhase2Spy(wake: try wake(), replies: [reply, reply])
        var prompts: [String] = []
        _ = try await WakeVoiceFlow.delay(target: .minutes(30), service: spy, by: "iPhone") { text in
            prompts.append(text); #expect(await spy.delayCalls.count == 1)
        }
        #expect(prompts == [WakeSpeech.preview(reply)])
        let calls = await spy.delayCalls; #expect(calls.map(\.dryRun) == [true, false]); #expect(calls.map(\.force) == [false, false])
    }
    @Test func forceIsNeverSentUntilExplicitYes() async throws {
        let denied = try WakeDelayReply(json: ["ok": false, "code": "after_up_by", "message": "after up by"]), reply = try success()
        let spy = WakePhase2Spy(wake: try wake(), replies: [denied, reply, reply])
        var prompts: [String] = []
        _ = try await WakeVoiceFlow.delay(target: .at("11:30"), service: spy, by: "Watch") { prompts.append($0) }
        #expect(prompts.count == 2); #expect(prompts.first?.contains("after your must-be-up") == true)
        let calls = await spy.delayCalls; #expect(calls.map(\.force) == [false, true, true])
    }
    @Test func declinedConfirmationNeverMutates() async throws {
        let reply = try success(), spy = WakePhase2Spy(wake: try wake(), replies: [reply])
        do { _ = try await WakeVoiceFlow.delay(target: .minutes(30), service: spy, by: "iPhone") { _ in throw CancellationError() } }
        catch is CancellationError {}
        let calls = await spy.delayCalls; #expect(calls.count == 1); #expect(calls[0].dryRun)
    }
    @Test(arguments: ["invalid_args", "no_wake", "too_soon", "too_far", "after_up_by", "busy"])
    func everyCodeHasSpokenCopy(_ code: String) throws {
        let reply = try WakeDelayReply(json: ["ok": false, "code": .string(code), "message": "server"])
        #expect(WakeSpeech.result(reply) == reply.message)
        #expect(WakeSpeech.result(reply) != "server")
        let cancel = try WakeCancelReply(json: ["ok": false, "code": .string(code)])
        #expect(WakeSpeech.cancelResult(cancel) == reply.message)
    }
    @Test func voiceCancelDryRunThenConfirmationThenMutation() async throws {
        let spy = WakePhase2Spy(wake: try wake())
        var prompts: [String] = []
        let spoken = try await WakeVoiceFlow.cancel(service: spy, by: "Watch") { text in
            prompts.append(text)
            let calls = await spy.cancelCalls; #expect(calls.count == 1); #expect(calls.first?.dryRun == true)
        }
        #expect(prompts.count == 1); #expect(prompts.first?.hasPrefix("Cancel today's") == true)
        #expect(spoken == "Today's wake cancelled.")
        let calls = await spy.cancelCalls; #expect(calls.map(\.dryRun) == [true, false])
    }
    @Test func declinedCancelNeverMutates() async throws {
        let spy = WakePhase2Spy(wake: try wake())
        do { _ = try await WakeVoiceFlow.cancel(service: spy, by: "iPhone") { _ in throw CancellationError() } }
        catch is CancellationError {}
        let calls = await spy.cancelCalls; #expect(calls.count == 1); #expect(calls.first?.dryRun == true)
    }
    @Test func rejectedCancelDryRunBlocksConfirmation() async throws {
        let refusal = try WakeCancelReply(json: ["ok": false, "code": "no_wake"])
        let spy = WakePhase2Spy(wake: try wake(), cancelReplies: [refusal])
        let flow = WakeCancelFlow(service: spy, by: "Apple TV")
        await flow.preview(); await flow.confirm()
        #expect(flow.message == "No wake set."); #expect(flow.prompt == nil); #expect(flow.result == nil)
        let calls = await spy.cancelCalls; #expect(calls.count == 1); #expect(calls.first?.dryRun == true)
    }
    @Test func cancelBusyRetriesOnlyOnce() async throws {
        let busy = try WakeCancelReply(json: ["ok": false, "code": "busy"])
        let spy = WakePhase2Spy(wake: try wake(), cancelReplies: [busy, busy])
        let flow = WakeCancelFlow(service: spy, by: "Siri", pause: {})
        await flow.preview(); await flow.confirm()
        #expect(flow.prompt == nil); #expect(flow.message == busy.message)
        let calls = await spy.cancelCalls; #expect(calls.count == 2)
        #expect(calls.map(\.dryRun) == [true, true])
    }
    @Test func demoCancelDryRunLeavesWakeAndHistoryUntouched() async throws {
        let at = Date.now, service = FakeWakeControlService(wake: at, state: "ringing")
        #expect(service.cancelSupportsDryRun)
        let preview = try await service.cancel(WakeCancelRequest(by: "Apple TV", dryRun: true))
        #expect(preview.ok); #expect(try await service.nextWake().armed)
        #expect(try await service.history(since: at.addingTimeInterval(-60), until: .now).isEmpty)
        let result = try await service.cancel(WakeCancelRequest(by: "Apple TV", dryRun: false))
        #expect(result.ok && result.backToSleep)
        #expect(try await service.nextWake().armed == false)
        #expect(try await service.history(since: at.addingTimeInterval(-60), until: .now).count == 1)
    }
    @Test func unauthorizedFlowHasNoErrorOrConfirmation() async throws {
        let delayRefusal = try WakeDelayReply(json: ["ok": false, "code": "unauthorized", "message": "Do not show"])
        let cancelRefusal = try WakeCancelReply(json: ["ok": false, "code": "unauthorized"])
        let spy = WakePhase2Spy(wake: try wake(), replies: [delayRefusal], cancelReplies: [cancelRefusal])
        let delay = WakeDelayFlow(service: spy, by: "TV"), cancel = WakeCancelFlow(service: spy, by: "TV")
        await delay.select(.minutes(30)); await cancel.preview()
        #expect(delay.unauthorized && delay.message == nil && delay.preview == nil)
        #expect(cancel.unauthorized && cancel.message == nil && cancel.prompt == nil)
        #expect(WakeSpeech.failure(code: "unauthorized", message: nil, fallback: "error").isEmpty)
        let home = HomeStore(); home.suppressWakeControls(); #expect(home.wakeControlsRefused && !home.wakeControlsAvailable)
    }
    @Test(arguments: ["delay", "cancel"])
    func rateLimitKeepsControlsDisabledUntilWindowWithoutRetry(_ kind: String) async throws {
        let hold = WakeCooldownHold()
        let delayReply = try WakeDelayReply(json: ["ok": false, "code": "rate_limited", "message": "ignored"])
        let cancelReply = try WakeCancelReply(json: ["ok": false, "code": "rate_limited"])
        let spy = WakePhase2Spy(wake: try wake(), replies: [delayReply], cancelReplies: [cancelReply])
        if kind == "delay" {
            let flow = WakeDelayFlow(service: spy, by: "TV", cooldown: { await hold.pause() })
            let task = Task { await flow.select(.minutes(30)) }
            let started = await hold.waitUntilStarted(); #expect(started); #expect(flow.working && flow.message == nil)
            await flow.select(.minutes(15)); #expect(await spy.delayCalls.count == 1)
            await hold.release(); await task.value
            #expect(!flow.working && flow.message == nil && flow.lastFailureCode == "rate_limited")
        } else {
            let flow = WakeCancelFlow(service: spy, by: "TV", cooldown: { await hold.pause() })
            let task = Task { await flow.preview() }
            let started = await hold.waitUntilStarted(); #expect(started); #expect(flow.working && flow.message == nil)
            await flow.preview(); #expect(await spy.cancelCalls.count == 1)
            await hold.release(); await task.value
            #expect(!flow.working && flow.message == nil && flow.lastFailureCode == "rate_limited")
        }
        #expect(WakeSpeech.failure(code: "rate_limited", message: nil, fallback: "error") == "Please wait a moment before trying again.")
    }
    @Test func tvFocusOrderIncludesExactTimeAndDeliberateForce() {
        #expect(WakeTVFocus.order(picking: false, forcing: false, confirming: false) == [.delay15, .delay30, .delay60, .pick, .cancel, .done])
        #expect(WakeTVFocus.order(picking: true, forcing: true, confirming: true) == [.delay15, .delay30, .delay60, .pick, .hour, .minute, .preview, .cancel, .force, .confirm, .done])
    }
    @Test func personV2AdapterEnablesCancelDryRunButV3UsesActionAdapter() throws {
        let endpoint = try #require(URL(string: "https://example.invalid"))
        let client = HAClient(HAConnection(baseURL: endpoint, token: "test-only", mode: .legacyV2))
        let adapter = try HAWakeControlService(client: client, info: FlightDayInfo(contract: 2, principal: .user))
        #expect(adapter.cancelSupportsDryRun)
        #expect(throws: (any Error).self) { try HAWakeControlService(client: client, info: FlightDayInfo(contract: 3, principal: .user)) }
    }
    @Test func screenTokenCannotEmitWakeServices() async throws {
        #expect(WakeControlAccess.controlsVisible(info: FlightDayInfo(contract: 3, principal: .screen)) == false)
        #expect(WakeControlAccess.controlsVisible(info: FlightDayInfo(contract: 2, principal: .screen)) == false)
        #expect(WakeControlAccess.controlsVisible(info: FlightDayInfo(contract: 2, principal: .user)))
        #expect(WakeControlAccess.controlsVisible(info: FlightDayInfo(contract: 3, principal: .user)))
        let endpoint = try #require(URL(string: "https://example.invalid"))
        let screenClient = HAClient(HAConnection(baseURL: endpoint, token: "test-only", mode: .v3, pairedScreen: true))
        #expect(throws: (any Error).self) { try HAWakeControlService(client: screenClient, info: FlightDayInfo(contract: 3, principal: .screen)) }
        // Even incorrect person metadata cannot turn a paired-screen credential into a service adapter.
        #expect(throws: (any Error).self) { try HAWakeControlService(client: screenClient, info: FlightDayInfo(contract: 2, principal: .user)) }
        // The v2 native-service adapter is unreachable for screen tokens; v3 action-only coverage is in WakeV3Tests.
    }
}
