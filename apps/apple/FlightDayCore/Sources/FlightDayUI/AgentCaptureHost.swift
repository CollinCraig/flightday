import SwiftUI
import FlightDayCore

/// Keeps the capture route out of shipping navigation and behind two explicit DEBUG gates.
public struct AgentCaptureHost<Content: View>: View {
    let device: AgentAppleDevice
    let content: Content
    public init(device: AgentAppleDevice, @ViewBuilder content: () -> Content) {
        self.device = device; self.content = content()
    }
    public var body: some View {
        #if DEBUG
        if AgentCaptureGate.enabled { AgentCapturePreview(device: device) }
        else { content }
        #else
        content
        #endif
    }
}

#if DEBUG
private struct AgentCapturePreview: View {
    @State private var agents: AgentControlModel
    private let frame: String
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    init(device: AgentAppleDevice) {
        let args = ProcessInfo.processInfo.arguments
        let index = args.firstIndex(of: "-FDAgentCaptureFrame")
        let selectedFrame = index.flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? "pairing"
        frame = selectedFrame
        let pair: JSONValue = .object(["id": .string("caa1eebe-d8d8-4ba8-a12a-ef001191c123"),
            "clientId": .string("chatgpt-dot"), "fingerprint": .string("maple·orbit·lantern·seven"),
            "scopes": .array(AgentPairCard.scopesAllowed.sorted().map(JSONValue.string)),
            "createdAt": .string("2030-01-01T12:00:00Z"), "expiresAt": .string("2030-01-01T12:10:00Z")])
        let confirm: JSONValue = .object(["requestId": .string("sample-request"),
            "headline": .string("Dot wants to switch the thermostat to Cool"),
            "reasonQuoted": .string("Sample data"), "expiresAt": .string("2030-01-01T12:10:00Z")])
        let fake = AgentControlFake(replies: ["agents": .object(["agents": .array([]), "status": .string("on")]),
            "pending": .object(["pending": .array([confirm])]), "pair": .object(["pending": .array([pair])]),
            "activity": .object(["activity": .array([])]), "lines": .object(["lines": .array([])])])
        _agents = State(initialValue: AgentControlModel(transport: fake,
            policy: .init(device: selectedFrame == "tv-check" ? .tv : device, owner: true, admin: true)))
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                #if os(watchOS)
                VStack(alignment: .leading, spacing: 10) { brand; sampleChip }
                #else
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) { brand; sampleChip }
                } else {
                    HStack { brand; Spacer(minLength: 12); sampleChip }
                }
                #endif
                #if os(iOS) || os(macOS)
                if frame == "pairing" {
                    if agents.pairing.isEmpty && agents.visible && agents.policy.canManage {
                        Button("Pair an agent") { Task { await agents.openPairing(); await agents.refresh() } }
                            .buttonStyle(OButtonStyle(prominent: true, padded: true))
                            .accessibilityIdentifier("agents.capture.open")
                    }
                    ForEach(agents.pairing) { card in AgentPairingCard(model: agents, card: card) }
                } else if frame == "confirm" { AgentStatusCard(model: agents) }
                #elseif os(watchOS)
                AgentWatchCount(model: agents)
                #endif
            }
            .padding(16)
            .frame(maxWidth: 600, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
            .lineLimit(nil)
        }
        .background(theme.bg4.ignoresSafeArea())
        .foregroundStyle(theme.fg2).tint(theme.acc).preferredColorScheme(.dark)
        .task { await agents.refresh() }
    }
    private var brand: some View {
        Text("Flight Day").font(.headline).fixedSize(horizontal: false, vertical: true)
    }
    private var sampleChip: some View {
        Text("Demo · sample data").font(.caption.weight(.medium))
            .foregroundStyle(theme.mut)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(theme.bg2, in: Capsule())
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("agents.capture.sample")
    }
}
#endif
