import SwiftUI
import FlightDayCore

/// Missing roles are invitations in Settings, never failures on the dashboard.
public struct AddIntegrationOffer: View {
    @Environment(Router.self) private var router
    private let title: String
    public init(_ title: String) { self.title = title }
    public var body: some View {
        Button { router.sheet = .settings } label: { Label(title, systemImage: "plus.circle").ofont(.secondary) }
            .buttonStyle(OButtonStyle(padded: true))
    }
}

public struct OptionalIntegrationOffers: View {
    @Environment(AppModel.self) private var model
    public init() {}
    private var offers: [String] {
        let config = RolesStore.current, roles = config.roles
        var result: [String] = []
        if roles.sleep_speaker == nil && roles.alarm_speaker == nil { result.append("Add a speaker") }
        if roles.thermostat == nil { result.append("Add a thermostat") }
        if roles.vacuum == nil { result.append("Add a vacuum") }
        if roles.cameras.isEmpty { result.append("Add cameras") }
        if roles.indoor_temperature.isEmpty { result.append("Add room readings") }
        if roles.tvs.isEmpty { result.append("Add a TV") }
        if !config.modules.house_check { result.append("Systems check · What needs attention at home") }
        if roles.ai == nil { result.append("Add AI") }
        return result
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(offers, id: \.self) { title in
                #if os(tvOS) || os(watchOS)
                Label(title + " from your phone", systemImage: "plus.circle").ofont(.secondary)
                #else
                if model.home.pairedScreen {
                    Label(title + " from your phone", systemImage: "plus.circle").ofont(.secondary)
                } else if let base = URL(string: model.config.haURL), ["https", "http"].contains(base.scheme ?? "") {
                    Link(destination: base.appendingPathComponent("config/integrations/dashboard")) {
                        Label(title, systemImage: "plus.circle").ofont(.secondary)
                    }.buttonStyle(OButtonStyle(padded: true))
                } else {
                    Label(title + " with Home Assistant", systemImage: "plus.circle").ofont(.secondary)
                }
                #endif
            }
        }
    }
}
