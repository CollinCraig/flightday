import SwiftUI
import CryptoKit
import Observation
import FlightDayCore
#if os(iOS)
import UIKit
#endif

private struct AgentControlEnvironmentKey: EnvironmentKey {
    static let defaultValue: AgentControlModel? = nil
}
private struct AgentPresentationEnvironmentKey: EnvironmentKey { static let defaultValue = false }
private struct AgentReviewEnvironmentKey: EnvironmentKey { static let defaultValue: @MainActor () -> Void = {} }
extension EnvironmentValues {
    var agentControl: AgentControlModel? {
        get { self[AgentControlEnvironmentKey.self] }
        set { self[AgentControlEnvironmentKey.self] = newValue }
    }
    var agentPresentationAllowed: Bool {
        get { self[AgentPresentationEnvironmentKey.self] }
        set { self[AgentPresentationEnvironmentKey.self] = newValue }
    }
    var agentReview: @MainActor () -> Void {
        get { self[AgentReviewEnvironmentKey.self] }
        set { self[AgentReviewEnvironmentKey.self] = newValue }
    }
}


public extension View {
    @ViewBuilder func agentProduction(night: Bool, bedroom: Bool, quiet: Bool) -> some View {
        self
    }
}

struct AgentProductionEntry: View {
    @Environment(\.agentControl) private var agents
    @Environment(\.agentPresentationAllowed) private var allowed
    var body: some View {
    }
}
struct AgentProductionStatus: View {
    @Environment(\.agentControl) private var agents
    @Environment(\.agentPresentationAllowed) private var allowed
    var body: some View {
    }
}
struct AgentApplicationBanner: View {
    @Environment(\.agentControl) private var agents
    @Environment(\.agentPresentationAllowed) private var allowed
    @Environment(\.agentReview) private var review
    var body: some View {
    }
}
struct AgentProductionSampleChip: View {
    var body: some View {
        if AgentProductionCapture.enabled {
            Text("Demo · sample data").font(.caption).padding(.horizontal, 10).padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .accessibilityIdentifier("agents.production.sample")
        }
    }
}
