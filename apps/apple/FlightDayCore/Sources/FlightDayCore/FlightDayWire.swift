import Foundation

public struct FlightDayCommandError: Error, LocalizedError, Sendable, Equatable {
    public let code: String
    public let pointer: String?
    public let reason: String?
    public init(_ code: String, pointer: String? = nil, reason: String? = nil) { self.code = code; self.pointer = pointer; self.reason = reason }
    public var errorDescription: String? {
        switch code {
        case "unauthorized": "This screen was removed from Flight Day or no longer has access."
        case "policy_denied": reason == "scene_opaque" ? "Run this scene from Home Assistant" : "View only on this screen"
        case "update_required": "Update Flight Day."
        default: "Flight Day: " + code.replacingOccurrences(of: "_", with: " ")
        }
    }
}

/// Injectable wire: recorded fixtures use this same interface without opening a socket.
public protocol FlightDayWire: Sendable {
    func command(_ payload: JSONValue) async throws -> JSONValue
    func subscribe(_ payload: JSONValue) async throws -> AsyncThrowingStream<JSONValue, Error>
    func close() async
}

/// One authenticated HA socket, multiplexing results and subscription events by request id.
public actor FlightDaySocket: FlightDayWire {
    private let connection: HAConnection
    private var socket: URLSessionWebSocketTask?
    private var connecting: Task<URLSessionWebSocketTask, Error>?
    private var receiver: Task<Void, Never>?
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var subscriptions: [Int: AsyncThrowingStream<JSONValue, Error>.Continuation] = [:]
    public init(_ connection: HAConnection) { self.connection = connection }

    private static func read(_ socket: URLSessionWebSocketTask) async throws -> JSONValue {
        switch try await socket.receive() {
        case .string(let value): return try JSONValue.parse(Data(value.utf8))
        case .data(let value): return try JSONValue.parse(value)
        @unknown default: throw HAError.protocolError("Unsupported socket message")
        }
    }
    private func connect() async throws {
        guard !DemoHouse.enabled, connection.baseURL.host != "demo.invalid" else { throw HAError.protocolError("Demo has no network transport") }
        if socket != nil { return }
        let task: Task<URLSessionWebSocketTask, Error>
        if let existing = connecting { task = existing }
        else {
            let connection = self.connection
            task = Task {
                var components = URLComponents(url: connection.baseURL.appendingPathComponent("api/websocket"), resolvingAgainstBaseURL: false)!
                components.scheme = connection.baseURL.scheme == "https" ? "wss" : "ws"
                guard let url = components.url else { throw HAError.notConfigured }
                let socket = URLSession.shared.webSocketTask(with: url)
                socket.maximumMessageSize = 32 * 1024 * 1024; socket.resume()
                do {
                    var message = try await Self.read(socket)
                    if message["type"].string == "auth_required" {
                        let accessToken = try await OnboardingOAuth.accessToken(connection)
                        let auth: JSONValue = ["type": "auth", "access_token": .string(accessToken)]
                        try await socket.send(.string(String(decoding: auth.data, as: UTF8.self)))
                        message = try await Self.read(socket)
                    }
                    guard message["type"].string == "auth_ok" else { throw HAError.unauthorized }
                    try Task.checkCancellation()
                    return socket
                } catch { socket.cancel(with: .goingAway, reason: nil); throw error }
            }
            connecting = task
        }
        do {
            let opened = try await task.value
            // A second caller may have awaited the same handshake.
            if socket == nil {
                socket = opened
                receiver = Task { [weak self] in await self?.receive(opened) }
            }
            connecting = nil
        } catch { connecting = nil; throw error }
    }
    private func receive(_ opened: URLSessionWebSocketTask) async {
        do {
            while !Task.isCancelled {
                let message = try await Self.read(opened)
                guard socket === opened else { return }
                guard let id = message["id"].int else { continue }
                if message["type"].string == "event" { subscriptions[id]?.yield(message["event"]); continue }
                guard message["type"].string == "result", let waiter = pending.removeValue(forKey: id) else { continue }
                if message["success"].bool == true { waiter.resume(returning: message["result"]) }
                else { waiter.resume(throwing: FlightDayCommandError(message["error"]["code"].string ?? "invalid", pointer: message["error"]["pointer"].string, reason: message["error"]["reason"].string)) }
            }
        } catch { if socket === opened { fail(error) } }
    }
    private func fail(_ error: Error) {
        let waiters = pending; pending = [:]
        let streams = subscriptions; subscriptions = [:]
        waiters.values.forEach { $0.resume(throwing: error) }
        streams.values.forEach { $0.finish(throwing: error) }
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
    }
    private func transmit(_ value: JSONValue, id: Int) async {
        do {
            guard let socket else { throw HAError.unreachable("Socket closed") }
            try await socket.send(.string(String(decoding: value.data, as: UTF8.self)))
        } catch { pending.removeValue(forKey: id)?.resume(throwing: error) }
    }
    private func timeout(_ id: Int) { pending.removeValue(forKey: id)?.resume(throwing: HAError.unreachable("Command timed out")) }
    private func request(_ payload: JSONValue, id: Int) async throws -> JSONValue {
        var value = payload.object; value["id"] = .number(Double(id))
        let outbound = JSONValue.object(value)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            Task { await self.transmit(outbound, id: id) }
            Task { try? await Task.sleep(for: .seconds(15)); self.timeout(id) }
        }
    }
    /// Returns only after the actual HA handshake receives auth_ok; it sends no application command.
    public func authenticate() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.connect() }
            group.addTask {
                try await Task.sleep(for: .seconds(15))
                try Task.checkCancellation()
                await self.close()
                throw HAError.unreachable("Authentication timed out")
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }
    public func command(_ payload: JSONValue) async throws -> JSONValue {
        try await connect(); nextID += 1
        return try await request(payload, id: nextID)
    }
    public func subscribe(_ payload: JSONValue) async throws -> AsyncThrowingStream<JSONValue, Error> {
        try await connect(); nextID += 1; let id = nextID
        let pair = AsyncThrowingStream<JSONValue, Error>.makeStream()
        subscriptions[id] = pair.continuation
        pair.continuation.onTermination = { _ in Task { await self.unsubscribe(id) } }
        do { _ = try await request(payload, id: id); return pair.stream }
        catch { subscriptions.removeValue(forKey: id)?.finish(throwing: error); throw error }
    }
    private func unsubscribe(_ id: Int) async {
        guard subscriptions.removeValue(forKey: id) != nil, socket != nil else { return }
        _ = try? await command(["type": "unsubscribe_events", "subscription": .number(Double(id))])
    }
    public func close() {
        connecting?.cancel(); connecting = nil; receiver?.cancel(); receiver = nil
        fail(CancellationError())
    }
}
