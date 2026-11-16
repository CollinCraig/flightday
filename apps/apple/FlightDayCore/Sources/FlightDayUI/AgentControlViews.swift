import SwiftUI
import FlightDayCore

// No pairing or interactive agent view is compiled for a TV or Watch.
#if os(iOS) || os(macOS)
// Shares the same palette, border and surface treatment as the app's other cards.
private struct AgentCardContainer: ViewModifier {
    @Environment(\.theme) private var theme
    func body(content: Content) -> some View {
        content.padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tileBackground()
            .foregroundStyle(theme.fg2)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
    }
}

public struct AgentStatusCard: View {
    public let model: AgentControlModel
    public init(model: AgentControlModel) { self.model = model }
    public var body: some View {
        if model.visible && model.policy.canConfirm {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(model.pending, id: \.self) { card in
                        if let end = AgentControlDate.read(card["expiresAt"]), end > context.date {
                            AgentConfirmCard(model: model, card: card, end: end)
                        }
                    }
                    if let message = model.message {
                        Text(verbatim: message).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("agents.status")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct AgentConfirmCard: View {
    let model: AgentControlModel
    let card: JSONValue
    let end: Date
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.calm) private var calm

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Agent control").font(.caption.weight(.semibold)).foregroundStyle(theme.mut)
            Text(verbatim: card["headline"].string ?? "Agent request")
                .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            if let reason = card["reasonQuoted"].string, !reason.isEmpty {
                Text(verbatim: "Agent says: “\(String(reason.prefix(120)))”")
                    .font(.subheadline).foregroundStyle(theme.mut)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Expires \(AgentControlDate.display(end))")
                .font(.caption).foregroundStyle(theme.mut)
                .fixedSize(horizontal: false, vertical: true)
            if typeSize.isAccessibilitySize {
                VStack(spacing: 10) { allow; deny }
            } else {
                HStack(spacing: 10) { allow; deny }
            }
        }
        .modifier(AgentCardContainer())
        .opacity(model.policy.quiet ? 0.85 : 1)
        .disabled(model.busy)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agents.confirm.card." + (card["requestId"].string ?? "unavailable"))
        .transaction { transaction in
            if calm || model.policy.quiet {
                transaction.animation = nil; transaction.disablesAnimations = true
            }
        }
    }
    private var allow: some View {
        Button { Task { await model.decide(card, allow: true) } } label: {
            Text("Allow").font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 24)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(OButtonStyle(prominent: !model.policy.quiet, padded: true))
        .accessibilityIdentifier("agents.confirm.allow")
    }
    private var deny: some View {
        Button { Task { await model.decide(card, allow: false) } } label: {
            Text("Don't allow").font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 24)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(OButtonStyle(padded: true))
        .accessibilityIdentifier("agents.confirm.deny")
    }
}
public struct AgentConfirmBanner: View {
    public let model: AgentControlModel
    public var openStatus: () -> Void
    public init(model: AgentControlModel, openStatus: @escaping () -> Void) { self.model = model; self.openStatus = openStatus }
    public var body: some View {
        if model.visible && model.policy.canConfirm && model.pendingCount > 0 {
            Button(action: openStatus) {
                Text("\(model.pendingCount) agent requests waiting · Review in Status")
                    .font(.callout).padding()
            }.buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityIdentifier("agents.banner")
        }
    }
}

public struct AgentSettingsView: View {
    public let model: AgentControlModel
    @State private var revoke = false
    public init(model: AgentControlModel) { self.model = model }
    public var body: some View {
        if model.showsSettingsEntry {
            ScrollViewReader { proxy in
            Form {
                Section("Agent control") {
                    Text(model.statusLabel)
                    Toggle("Agent control", isOn: Binding(get: { model.registry["status"].string != "off" }, set: { v in Task { await model.setAll(v) } }))
                    Text("Agents can ask; house rules decide").font(.caption)
                }
                ForEach(model.agents, id: \.self) { agent in
                    if let id = agent["id"].string {
                        Section(agent["name"].string ?? id) {
                            Toggle("Enabled", isOn: binding(agent, id, "enabled"))
                            Toggle("Ask first for everything", isOn: binding(agent, id, "askFirst"))
                                .disabled((AgentControlDate.read(agent["askFirstUntil"]) ?? .distantPast) > Date())
                            if let end = AgentControlDate.read(agent["askFirstUntil"]), end > Date() {
                                Text("Asks first for every action until \(AgentControlDate.display(end)).")
                            }
                            if let until = AgentControlDate.read(agent["grantExpiresAt"]) {
                                Text("Paired until \(AgentControlDate.display(until))")
                            } else { Text("Waiting for the agent's first request") }
                            if let warning = agent["warning"]["text"].string { Text(verbatim: warning).foregroundStyle(.orange) }
                            Button("Pair \(agent["name"].string ?? id) again") { Task { await model.openPairing(agent: id) } }
                            if (AgentControlDate.read(agent["pausedUntil"]) ?? .distantPast) > Date() {
                                Button("Resume") { Task { await model.updateAgent(id, field: "resume", value: true) } }
                            } else {
                                Button("Pause for one hour") { Task { await model.updateAgent(id, field: "pause", value: true) } }
                            }
                        }
                    }
                }
                Section {
                    Button("Pair an agent") { Task { await model.openPairing() } }.accessibilityIdentifier("agents.pair.open")
                    if let end = model.windowEnd {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text("Pairing open · \(max(0, Int(end.timeIntervalSince(context.date)))) seconds left")
                        }
                        Button("Stop") { Task { await model.closePairing() } }
                    }
                    ForEach(model.pairing) { card in
                        AgentPairingCard(model: model, card: card)
                            .id("agent-pair-" + card.id)
                            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                            .listRowBackground(Color.clear)
                    }
                }
                Section {
                    Button("Turn off all agents", role: .destructive) { Task { await model.setAll(false) } }
                    Button("Revoke all agent access", role: .destructive) { revoke = true }
                }
                Section("Activity · last 30 days") { AgentActivityView(model: model) }
                if let message = model.message { Text(verbatim: message) }
            }.navigationTitle("Agents").disabled(model.busy)
                .task(id: model.windowEnd) { await model.pollWindow() }
                .confirmationDialog("Revoke all Flight Day agent access? Pairing will be required again.", isPresented: $revoke) {
                    Button("Revoke all agent access", role: .destructive) { Task { await model.revokeAll() } }
                }.accessibilityIdentifier("agents.settings")
                .onChange(of: model.pairing.first?.id) { _, id in
                    if let id { proxy.scrollTo("agent-pair-" + id, anchor: .top) }
                }
            }
        }
    }
    private func binding(_ agent: JSONValue, _ id: String, _ field: String) -> Binding<Bool> {
        Binding(get: { agent[field].bool ?? false }, set: { value in Task { await model.updateAgent(id, field: field, value: value) } })
    }
}

struct AgentPairingCard: View {
    let model: AgentControlModel
    let card: AgentPairCard
    @State private var name = ""
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.calm) private var calm

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Approve this agent?").font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            if let displayName = card.clientDisplayName {
                Text(verbatim: displayName)
                    .font(.footnote).foregroundStyle(theme.mut)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("agents.pair.client-name")
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("It can:").font(.subheadline.weight(.semibold))
                ForEach(card.scopes, id: \.self) { scope in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").accessibilityHidden(true)
                        Text(verbatim: scopeCopy(scope))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline)
                    .accessibilityElement(children: .combine)
                }
            }
            Text(verbatim: card.fingerprint.verbatim)
                .font(.system(.title2, design: .monospaced).weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
                .background(theme.bg4, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityLabel(Text(verbatim: card.fingerprint.voiceOverLabel))
                .accessibilityValue(Text(verbatim: (AgentCaptureGate.enabled || AgentProductionCapture.enabled) ? card.fingerprint.verbatim : ""))
                .accessibilityIdentifier("agents.pair.fingerprint")
            Text("Only approve if Dot's page shows these same four words.")
                .font(.footnote).foregroundStyle(theme.mut)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Name").font(.subheadline.weight(.semibold))
                TextField("Agent name", text: $name)
                    .font(.body).foregroundStyle(theme.fg2)
                    .textFieldStyle(.plain)
                    .padding(12).frame(minHeight: 44)
                    .background(theme.bg2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(theme.mut.opacity(0.5), lineWidth: 1))
                    .accessibilityLabel("Name")
                    .accessibilityIdentifier("agents.pair.name")
            }
            if !card.canApprove {
                Text("This sign-in asks for something Flight Day doesn't allow. Deny it.")
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            if typeSize.isAccessibilitySize {
                VStack(spacing: 10) { if card.canApprove { approve }; deny }
            } else {
                HStack(spacing: 10) { if card.canApprove { approve }; deny }
            }
        }
        .modifier(AgentCardContainer())
        .disabled(model.busy)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agents.pair.card")
        .transaction { transaction in
            if calm || model.policy.quiet {
                transaction.animation = nil; transaction.disablesAnimations = true
            }
        }
        .onAppear {
            name = model.pairingDefaultName.isEmpty
                ? (card.clientID.lowercased().contains("chatgpt") ? "Dot" : "") : model.pairingDefaultName
        }
    }
    private var approve: some View {
        Button { Task { await model.pair(card, approve: true, name: name) } } label: {
            Text("Approve").font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 24)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(OButtonStyle(prominent: true, padded: true))
        .disabled(!AgentControlModel.validName(name) || card.expiresAt <= Date())
        .accessibilityIdentifier("agents.pair.approve")
    }
    private var deny: some View {
        Button { Task { await model.pair(card, approve: false, name: name) } } label: {
            Text("Deny").font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 24)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(OButtonStyle(padded: true))
        .accessibilityIdentifier("agents.pair.deny")
    }
    private func scopeCopy(_ scope: String) -> String {
        switch scope {
        case "flightday:actions:request": "Ask for house actions (house rules still decide)"
        case "flightday:results:read": "Read its own results"
        case "flightday:state:read": "Read house status (no cameras, security or people)"
        default: "Unrecognized permission: \(scope)"
        }
    }
}
public struct AgentActivityView: View {
    public let model: AgentControlModel
    public init(model: AgentControlModel) { self.model = model }
    public var body: some View {
        if model.visible && model.policy.canConfirm {
            ForEach(days, id: \.self) { day in
                Text(day.formatted(date: .abbreviated, time: .omitted)).font(.headline)
                ForEach(model.activity.filter { row in
                    AgentControlDate.read(row["at"]).map { Calendar.current.startOfDay(for: $0) == day } ?? false
                }, id: \.self) { row in
                VStack(alignment: .leading) {
                    Text(verbatim: "\(row["agent"].string ?? "Agent") · \(row["action"].string ?? "Action") · \(row["decision"].string ?? "")")
                    if let at = AgentControlDate.read(row["at"]) { Text(AgentControlDate.display(at)).font(.caption) }
                    if let by = row["confirmedBy"].string { Text(verbatim: "Confirmed by \(by)") }
                    if row["undo"]["available"].bool == true, (AgentControlDate.read(row["undo"]["until"]) ?? .distantPast) > Date() {
                        Button(row["action"].string == "vacuum.clean_rooms" ? "Send it home" : "Undo") { Task { await model.undo(row) } }.disabled(model.busy)
                    }
                }
            }
            }
        }
    }
    private var days: [Date] {
        Array(Set(model.activity.compactMap { AgentControlDate.read($0["at"]).map { Calendar.current.startOfDay(for: $0) } })).sorted(by: >)
    }
}
public struct AgentBriefingSummary: View {
    public let model: AgentControlModel
    public let lastGoodnight: Date
    public init(model: AgentControlModel, lastGoodnight: Date) { self.model = model; self.lastGoodnight = lastGoodnight }
    public var body: some View {
        ForEach(model.briefingSummaries(since: lastGoodnight), id: \.self) { line in
            Text(verbatim: line).font(.callout).foregroundStyle(.secondary)
        }
    }
}
public struct AgentHomeLines: View {
    public let model: AgentControlModel
    public let briefing: Bool
    public init(model: AgentControlModel, briefing: Bool = false) { self.model = model; self.briefing = briefing }
    public var body: some View {
        if model.visible && model.policy.canConfirm {
            ForEach(model.lines, id: \.self) { line in
                if line["show"].array.contains(.string(briefing ? "briefing" : "home")),
                   AgentControlDate.read(line["until"]).map({ $0 > Date() }) ?? true {
                    VStack(alignment: .leading) {
                        if line["source"].string != "flightday_agents" && line["source"].string != "flightday_activity" { Text("From agent").font(.caption) }
                        Text(verbatim: line["text"].string ?? "")
                        if line["action"].string == "pair", model.policy.canManage {
                            Button("Pair now") { Task { await model.openPairing(agent: "dot") } }
                        }
                        if let row = model.activity.first(where: { $0["requestId"] == line["requestId"] }), line["undo"]["available"].bool == true {
                            Button(line["undoLabel"].string ?? "Undo") { Task { await model.undo(row) } }
                        }
                    }
                }
            }
        }
    }
}
#endif

#if os(watchOS)
public struct AgentWatchCount: View {
    public let model: AgentControlModel
    public init(model: AgentControlModel) { self.model = model }
    public var body: some View {
        if model.visible {
            Text("\(model.pendingCount) agent requests waiting")
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("agents.watch.count")
        }
    }
}
#endif
