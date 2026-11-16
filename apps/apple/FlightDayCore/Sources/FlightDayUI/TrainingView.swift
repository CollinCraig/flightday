import SwiftUI
import FlightDayCore

public struct TrainingView: View {
    @Environment(\.openURL) private var openURL
    @State private var unavailable = false
    private let surface: String
    public init(surface: String = "night") { self.surface = surface }
    public var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            VStack(alignment: .leading, spacing: 8) {
                ForEach(RolesStore.current.modules.countdowns ? RolesStore.current.countdowns.filter { $0.show.contains(surface) } : [], id: \.id) { countdown in
                    if let line = countdown.line(now: DisplayClock.now) { Text(line).ofont(.secondary) }
                }
                #if !os(tvOS) && !os(watchOS)
                if RolesStore.current.modules.morrowdock, Training.isInstalled {
                    Button("Continue training") { openURL(Training.continueURL) { accepted in unavailable = !accepted } }
                        .buttonStyle(OButtonStyle(padded: true))
                    if unavailable { Text("Open Morrowdock to continue training.").ofont(.secondary) }
                }
                #endif
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
