import SwiftUI
import FlightDayCore

/// People remain people[] on the wire. Crew is people-facing copy, never an authorization role.
public struct CrewSettings: View {
    @Environment(AppModel.self) private var model
    public init() {}
    private func copy(_ key: String, name: String? = nil) -> String {
        OnboardingCopy.text("crew." + key).replacingOccurrences(of: "{name}", with: name ?? "")
    }
    private var mayEdit: Bool { model.home.canManageIntegrations && !model.home.sleepMode }
    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let people = RolesStore.current.people
            Text("\(people.count) " + copy(people.count == 1 ? "member" : "members")).font(.caption)
            ForEach(people, id: \.id) { person in
                let name = model.home.flightDayModel["people"][person.id]["name"].string ?? model.home.entities[person.person]?.name ?? copy("member").capitalized
                VStack(alignment: .leading, spacing: 5) {
                    Text(name).font(.headline)
                    if mayEdit {
                        Toggle(copy("wakes"), isOn: Binding(get: { RolesStore.current.people.first { $0.id == person.id }?.wakes ?? false }, set: { value in Task { await model.home.setCrewMemberWakes(person.id, wakes: value) } }))
                            .disabled(model.home.integrationPending)
                    } else { Text(copy("wakes") + " · " + (person.wakes ? "On" : "Off")).font(.subheadline) }
                    let ready = model.home.flightDayModel["people"][person.id]["phone_ready"].bool
                    if ready == true { Text(copy("phone", name: name)).font(.caption) }
                    else if ready == false { Text(copy("quiet_fallback", name: name)).font(.caption) }
                    if person.id == model.home.currentPersonID, !person.private_sources.isEmpty { Text(copy("private", name: name)).font(.caption) }
                }.accessibilityElement(children: .contain)
            }
            if !mayEdit { Text("Ask a Home Assistant admin to change this").font(.caption) }
            #if os(iOS) || os(macOS)
            if !model.isDemo, !model.home.pairedScreen, let base = model.config.ha?.baseURL {
                Link(copy("add"), destination: base.appendingPathComponent("config/person"))
            } else { Text(copy("add")).font(.caption) }
            #else
            Text(copy("add")).font(.caption)
            #endif
        }.accessibilityIdentifier("crew-settings")
    }
}
