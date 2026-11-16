#if canImport(WatchConnectivity) && (os(iOS) || os(watchOS))
import Foundation
import WatchConnectivity
import FlightDayCore

private final class WakeRelayReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    init(_ continuation: CheckedContinuation<Data, Error>) { self.continuation = continuation }
    func complete(_ result: Result<Data, Error>) {
        lock.lock(); let c = continuation; continuation = nil; lock.unlock()
        c?.resume(with: result)
    }
}
private final class WakePhoneReply: @unchecked Sendable {
    let handler: ([String: Any]) -> Void
    init(_ handler: @escaping ([String: Any]) -> Void) { self.handler = handler }
}
private enum WakeRelayCoding {
    static func encode<T: Encodable>(_ value: T) throws -> Data { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return try e.encode(value) }
    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return try d.decode(type, from: data) }
}
extension WatchSync {
    /// Direct, bounded Watch → paired iPhone exchange. Never queues a delayed destructive operation.
    func exchangeWake(_ request: Data) async throws -> Data {
        guard WCSession.isSupported(), request.count < 8192 else { throw HAError.protocolError("iPhone wake relay unavailable") }
        let session = WCSession.default
        if session.delegate == nil { session.delegate = self; session.activate() }
        guard (session.delegate as AnyObject?) === self else { throw HAError.protocolError("iPhone wake relay unavailable") }
        for _ in 0..<30 {
            if session.activationState == .activated { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard session.activationState == .activated, session.isReachable else { throw HAError.protocolError("Open Flight Day on your iPhone to use wake controls from this Watch") }
        return try await withCheckedThrowingContinuation { continuation in
            let waiter = WakeRelayReply(continuation)
            DispatchQueue.global().asyncAfter(deadline: .now() + 12) { waiter.complete(.failure(HAError.protocolError("iPhone wake request timed out. Check the wake before retrying."))) }
            session.sendMessage(["wake_request": request], replyHandler: { reply in
                if let data = reply["wake_response"] as? Data { waiter.complete(.success(data)) }
                else { waiter.complete(.failure(HAError.protocolError("iPhone wake request unavailable"))) }
            }, errorHandler: { _ in waiter.complete(.failure(HAError.protocolError("iPhone wake request unavailable. Check the wake before retrying."))) })
        }
    }
    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        #if os(iOS)
        guard let data = message["wake_request"] as? Data, data.count < 8192 else { replyHandler(["error": "Unsupported wake request"]); return }
        let reply = WakePhoneReply(replyHandler)
        Task {
            do {
                guard !DemoHouse.enabled, let connection = ConnectionConfig.load().ha else { throw HAError.notConfigured }
                let client = HAClient(connection), info = try await client.clientInfo()
                let service: any WakeControlService = info.contract == 3 ? try V3WakeControlService(connection: client.connection, info: info) : try HAWakeControlService(client: client, info: info)
                let request = try JSONValue.parse(data)
                let response: Data
                switch request["op"].string {
                case "next":
                    let value = try await service.nextWake(); response = try WakeRelayCoding.encode(value)
                case "delay":
                    let body = request["body"]
                    guard body["minutes"].isNull != body["at"].isNull,
                          case .bool(let force) = body["force"], case .bool(let dryRun) = body["dry_run"] else { throw HAError.protocolError("Invalid wake request") }
                    let target: WakeDelayTarget
                    if case .number(let n) = body["minutes"], n.isFinite, (5...240).contains(n), n.rounded() == n { target = .minutes(Int(n)) }
                    else if let at = body["at"].string { target = .at(at) }
                    else { throw HAError.protocolError("Invalid wake request") }
                    let command = try WakeDelayRequest(target: target, by: "Watch", force: force, dryRun: dryRun)
                    let value = try await service.delay(command); response = try WakeRelayCoding.encode(value)
                case "cancel":
                    guard request["body"]["scope"].string == "today", case .bool(let dryRun) = request["body"]["dry_run"] else { throw HAError.protocolError("Invalid cancel request") }
                    let value = try await service.cancel(WakeCancelRequest(by: "Watch", dryRun: dryRun)); response = try WakeRelayCoding.encode(value)
                default: throw HAError.protocolError("Unsupported wake request")
                }
                reply.handler(["wake_response": response])
            } catch { reply.handler(["error": "Wake request unavailable. Check the wake before retrying."]) }
        }
        #else
        replyHandler(["error": "Unsupported wake request"])
        #endif
    }
}
#if os(watchOS)
struct WatchWakeRelayService: WakeControlService {
    let cancelSupportsDryRun = true
    private func exchange(_ op: String, body: JSONValue = [:]) async throws -> Data {
        try await WatchSync.shared.exchangeWake(JSONValue.object(["op": .string(op), "body": body]).data)
    }
    func delay(_ request: WakeDelayRequest) async throws -> WakeDelayReply {
        let data = try await exchange("delay", body: request.body); return try WakeRelayCoding.decode(WakeDelayReply.self, data)
    }
    func nextWake() async throws -> NextWakeStatus {
        let data = try await exchange("next"); return try WakeRelayCoding.decode(NextWakeStatus.self, data)
    }
    func cancel(_ request: WakeCancelRequest) async throws -> WakeCancelReply {
        let data = try await exchange("cancel", body: request.body); return try WakeRelayCoding.decode(WakeCancelReply.self, data)
    }
    func history(since: Date, until: Date) async throws -> [WakeRun] { throw HAError.protocolError("Log unavailable") }
}
#endif
#endif
