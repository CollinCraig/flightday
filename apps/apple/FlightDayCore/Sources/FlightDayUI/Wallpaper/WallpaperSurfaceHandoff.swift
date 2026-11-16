import SwiftUI
import FlightDayCore

/// The old surface stays fully opaque below the incoming one. Only the incoming
/// opacity animates; the old slot is removed after that reaches one, never faded out.
struct WallpaperSurfaceHandoff<Surface: View>: View {
    let plan: WallpaperDisplayPlan
    let instant: Bool
    let surface: (WallpaperDisplayPlan) -> Surface
    @State private var slots: [WallpaperDisplayPlan?]
    @State private var front = 0
    @State private var incomingOpacity = 0.0

    init(plan: WallpaperDisplayPlan, instant: Bool, @ViewBuilder surface: @escaping (WallpaperDisplayPlan) -> Surface) {
        self.plan = plan; self.instant = instant; self.surface = surface
        _slots = State(initialValue: [plan, nil])
    }
    private struct Trigger: Hashable {
        let plan: WallpaperDisplayPlan
        let instant: Bool
    }
    var body: some View {
        Group {
            if instant { surface(plan) }
            else {
                ZStack {
                    ForEach(0..<2, id: \.self) { index in
                        if let value = slots[index] {
                            surface(value)
                                .opacity(index == front ? 1 : incomingOpacity)
                                .zIndex(index == front ? 0 : 1)
                        }
                    }
                }
            }
        }
        .task(id: Trigger(plan: plan, instant: instant)) {
            if instant {
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { slots = [plan, nil]; front = 0; incomingOpacity = 0 }
                return
            }
            guard slots[front] != plan else { return }
            let incoming = 1-front
            slots[incoming] = plan
            incomingOpacity = 0
            // Mount and draw the incoming surface before beginning its opacity ramp.
            do { try await Task.sleep(for: .milliseconds(34)) } catch { return }
            withAnimation(.linear(duration: 0.9)) { incomingOpacity = 1 }
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            guard !Task.isCancelled else { return }
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) {
                let outgoing = front
                front = incoming
                slots[outgoing] = nil
                incomingOpacity = 0
            }
        }
    }
}
