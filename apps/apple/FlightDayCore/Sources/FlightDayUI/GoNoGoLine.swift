import SwiftUI
import FlightDayCore

/// Quiet verdict; full source detail opens only after an explicit user action.
public struct GoNoGoLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.uiScale) private var scale
    @State private var showDetails = false
    @State private var detailText = ""
    private let compact: Bool
    public init(compact: Bool = false) { self.compact = compact }
    private var isCompact: Bool {
        #if os(watchOS)
        true
        #else
        compact
        #endif
    }
    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = DemoHouse.enabled ? DemoHouse.now : context.date
            if model.home.status != .notConfigured,
               let input = model.goNoGoFeed.input(model: model, now: now),
               GoNoGo.isVisible(input, enabled: model.screen.showGoNoGo,
                                 quietBedroom: model.home.sleepMode && RolesStore.current.isBedroomScreen(model.screen.wakeScreenID)) {
                let result = GoNoGo.evaluate(input)
                card(result)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onDisappear { showDetails = false }
                .task(id: Int(now.timeIntervalSince1970 / 60)) {
                    await model.goNoGoFeed.refreshCalendars(home: model.home, now: now)
                }
            }
        }
        .sheet(isPresented: $showDetails) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Morning check details").font(.headline)
                    Text(detailText).fixedSize(horizontal: false, vertical: true)
                    Button("Close") { showDetails = false }.frame(minHeight: 44)
                }.padding()
            }
        }
    }
    private func card(_ result: GoNoGo.Result) -> some View {
        HStack(alignment: .top, spacing: 8 * scale) {
            VStack(alignment: .leading, spacing: 4 * scale) {
                Label(isCompact ? result.compact : result.text, systemImage: symbol(result.verdict))
                    .ofont(isCompact ? .secondary : .body, .semibold).foregroundStyle(color(result.verdict))
                    .fixedSize(horizontal: false, vertical: true).accessibilityLabel(result.accessibilityLabel)
                    .accessibilityIdentifier("go-no-go-verdict")
                if !isCompact, let notice = result.notice {
                    Text(notice).ofont(.chip).foregroundStyle(theme.mut).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("go-no-go-notice")
                }
            }
            Spacer(minLength: 0)
            Button { detailText = result.sourceDetail; showDetails = true } label: {
                Image(systemName: "info.circle").frame(minWidth: 44, minHeight: 44)
            }.buttonStyle(.plain).foregroundStyle(theme.mut).accessibilityLabel("Check details").accessibilityIdentifier("go-no-go-check-details")
        }
    }
    private func color(_ verdict: GoNoGo.Verdict) -> Color {
        switch verdict { case .go: theme.grn; case .noGo: theme.red; case .incomplete: theme.yel }
    }
    private func symbol(_ verdict: GoNoGo.Verdict) -> String {
        switch verdict { case .go: "checkmark.circle"; case .noGo: "hand.raised"; case .incomplete: "exclamationmark.triangle" }
    }
}
