import SwiftUI
import FlightDayCore

public struct DemoHouseChip: View {
    @Environment(AppModel.self) private var model
    var night: Bool
    var compact: Bool
    public init(night: Bool = false, compact: Bool = false) { self.night = night; self.compact = compact }
    public var body: some View {
        if model.isDemo {
            Button { model.setDemo(false) } label: {
                if compact {
                    Text("Demo").font(.caption).fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .foregroundStyle(night ? Color(hex: "e06a3c") : .primary)
                        .background { if night { Capsule().fill(Color.black) } else { Capsule().fill(.ultraThinMaterial) } }
                } else {
                    Text(night ? "Demo house" : "Demo house · sample data")
                        .font(.caption).padding(.horizontal, 10).padding(.vertical, 5)
                        .foregroundStyle(night ? Color(hex: "e06a3c") : .primary)
                        .background { if night { Capsule().fill(Color.black) } else { Capsule().fill(.ultraThinMaterial) } }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(night ? "Demo house" : "Demo house · sample data")
            .accessibilityValue(compact ? "Demo" : "")
            .accessibilityIdentifier("demo-house-chip")
            .accessibilityHint("Leave demo and return to your saved connection")
        }
    }
}

/// Space keeps its real provenance while the household around it is sample data.
public struct DemoSpaceCredit: View {
    public init() {}
    public var body: some View {
        if DemoHouse.enabled {
            Text(credit).font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("demo-space-credit")
        }
    }
    private var credit: String {
        guard DemoHouse.selection.space == .snapshot else { return "Real · public space feeds" }
        if let value = try? DemoFixture.readSnapshot(), let date = value["captured_at"].date { return "Real · as of " + date.formatted(date: .abbreviated, time: .shortened) }
        return "Real · space snapshot unavailable"
    }
}
