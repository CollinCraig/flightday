#if os(iOS) || os(macOS) || os(tvOS)
import Foundation
import Network
import Observation

@MainActor @Observable final class OnboardingDiscovery {
    struct Home: Identifiable { var id: String { url.absoluteString }; var name: String; var version: String; var url: URL; var supported: Bool { version.compare("2026.1", options: .numeric) != .orderedAscending } }
    var homes: [Home] = []
    var empty = false
    private var browser: NWBrowser?
    private var connections: [NWConnection] = []
    private var timeout: Task<Void, Never>?
    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_home-assistant._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            for result in results { Task { @MainActor in self?.resolve(result) } }
        }
        self.browser = browser; browser.start(queue: .main)
        Task { await probe(URL(string: "http://homeassistant.local:8123")!) }
        timeout = Task { try? await Task.sleep(for: .seconds(8)); if !Task.isCancelled { empty = homes.isEmpty } }
    }
    private func resolve(_ result: NWBrowser.Result) {
        let txt: [String: String]
        if case .bonjour(let record) = result.metadata { txt = record.dictionary } else { txt = [:] }
        let connection = NWConnection(to: result.endpoint, using: .tcp)
        connections.append(connection)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard case .ready = state, let endpoint = connection?.currentPath?.remoteEndpoint,
                  case let .hostPort(host, port) = endpoint else { return }
            let hostname = "\(host)".replacingOccurrences(of: "%", with: "%25")
            let literal = hostname.contains(":") ? "[\(hostname)]" : hostname
            guard let url = URL(string: "http://\(literal):\(port.rawValue)") else { return }
            Task { @MainActor in
                if let name = txt["location_name"], let version = txt["version"], let self {
                    let home = Home(name: name, version: version, url: url)
                    self.homes.removeAll { $0.id == home.id }; self.homes.append(home)
                    self.homes.sort { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
                } else { await self?.probe(url) }
                connection?.cancel()
            }
        }
        connection.start(queue: .main)
    }
    func probe(_ url: URL) async {
        do {
            var request = URLRequest(url: url.appendingPathComponent("manifest.json")); request.timeoutInterval = 6
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = object["name"] as? String else { return }
            // The manifest validates HA; version comes from unauthenticated /api/discovery_info.
            let (info, _) = try await URLSession.shared.data(from: url.appendingPathComponent("api/discovery_info"))
            let value = try JSONSerialization.jsonObject(with: info) as? [String: Any] ?? [:]
            let home = Home(name: value["location_name"] as? String ?? name, version: value["version"] as? String ?? "0", url: url)
            homes.removeAll { $0.id == home.id }; homes.append(home)
            homes.sort { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
        } catch { }
    }
    func stop() { browser?.cancel(); browser = nil; connections.forEach { $0.cancel() }; connections = []; timeout?.cancel() }
}
#endif
