#if canImport(WatchConnectivity)
import Foundation
import WatchConnectivity
import FlightDayCore

/// iPhone → Watch: sends the connection settings (as an encrypted application context) and the tracked mission, so the Watch
/// works even when iCloud Keychain has not synced yet. The Watch stores them in its own Keychain.
final class WatchSync: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchSync()
    private var onReceive: (@Sendable ([String: Any]) -> Void)?

    @MainActor func start(model: AppModel) {
        guard WCSession.isSupported() else { return }
        #if os(watchOS)
        onReceive = { ctx in
            let demoEnabled = ctx["demoEnabled"] as? Bool
            let demo = ctx["demo"] as? Data
            let data = ctx["config"] as? Data
            let prefs = ctx["prefs"] as? Data
            let agenda = ctx["agenda"] as? Data
            Task { @MainActor in
                if let demo, let selection = try? JSONDecoder().decode(DemoHouse.Selection.self, from: demo) {
                    model.setDemo(true, selection: selection)
                } else if let enabled = demoEnabled, !enabled, model.isDemo { model.setDemo(false) }
                if let data, let c = try? JSONDecoder().decode(ConnectionConfig.self, from: data), c != model.config { model.update(config: c) }
                if let prefs, let p = try? JSONDecoder().decode(LaunchPrefs.self, from: prefs), p.updatedAt > model.space.prefs.updatedAt { model.space.prefs = p }
                if let agenda, let events = try? JSONDecoder().decode([AgendaEvent].self, from: agenda) { model.agenda.receiveFromPhone(events) }
            }
        }
        #endif
        WCSession.default.delegate = self
        WCSession.default.activate()
        #if os(iOS)
        model.onDemoChanged = { [weak self] in self?.push(config: model.config) }
        model.agenda.onEventsChanged = { [weak self] in self?.push(config: model.config) }
        push(config: model.config)
        #endif
    }

    @MainActor func push(config: ConnectionConfig) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        #if os(iOS)
        guard WCSession.default.isPaired, WCSession.default.isWatchAppInstalled else { return }
        #endif
        var ctx: [String: Any] = ["demoEnabled": DemoHouse.enabled]
        if DemoHouse.enabled { ctx["demo"] = try? JSONEncoder().encode(DemoHouse.selection) }
        else if let d = try? JSONEncoder().encode(config) { ctx["config"] = d }
        if let d = try? JSONEncoder().encode(SpaceStore.storedPrefs()) { ctx["prefs"] = d }
        if let data = try? JSONEncoder().encode(AppModel.shared.agenda.events) { ctx["agenda"] = data }
        try? WCSession.default.updateApplicationContext(ctx)
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        #if os(iOS)
        Task { @MainActor in self.push(config: AppModel.shared.config) }
        #else
        if !session.receivedApplicationContext.isEmpty { deliver(session.receivedApplicationContext) }
        #endif
    }
    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) { deliver(applicationContext) }

    private func deliver(_ ctx: [String: Any]) {
        var safe: [String: Any] = [:]
        if let enabled = ctx["demoEnabled"] as? Bool { safe["demoEnabled"] = enabled }
        if let d = ctx["demo"] as? Data { safe["demo"] = d }
        if let d = ctx["config"] as? Data { safe["config"] = d }
        if let d = ctx["prefs"] as? Data { safe["prefs"] = d }
        if let d = ctx["agenda"] as? Data { safe["agenda"] = d }
        nonisolated(unsafe) let payload = safe
        onReceive?(payload)
    }

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    #endif
}
#endif
