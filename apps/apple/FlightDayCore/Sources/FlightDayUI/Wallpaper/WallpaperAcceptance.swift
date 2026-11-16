import SwiftUI
import FlightDayCore

struct WallpaperBlackPreference: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() }
}

#if DEBUG
extension WallpaperRuntime {
    func advanceAcceptance() {
        acceptanceStep += 1
        switch acceptanceStep {
        case 1: acceptanceScene = "stars"
        case 2: acceptanceScene = "earth"
        case 3: acceptanceScene = "weather"
        case 4: acceptanceScene = "sky"; acceptancePower.unplugged = true
        case 5: acceptancePower.lowPower = true
        case 6: acceptancePower = WallpaperPower()
        case 7: acceptanceOffset += 119
        case 8: acceptanceOffset += 2
        case 9: acceptancePower.unplugged = true; acceptancePower.battery = 0.29
        case 10: acceptancePower.battery = 0.34
        case 11: acceptancePower.battery = 0.35
        case 12: acceptanceOffset += 121
        case 13: acceptancePower.thermal = 2
        case 14: acceptancePower = WallpaperPower()
        case 15: acceptanceOffset += 121
        case 16: acceptanceMotion = true
        case 17: acceptanceMotion = false
        case 18: acceptanceOffset += 121
        case 19: acceptancePower.unplugged = true
        case 20: acceptanceOffset += 1801
        case 21: acceptancePower = WallpaperPower()
        case 22: acceptanceOffset += 121
        case 23: acceptanceNight = true
        case 24: acceptanceBedroom = true
        case 25: acceptanceNight = false; acceptanceBedroom = false
        case 26: acceptanceOffset += 121
        default: break
        }
    }
}
#if os(iOS) || os(tvOS)
struct WallpaperAcceptanceOverlay: View {
    let runtime: WallpaperRuntime
    let plan: WallpaperDisplayPlan
    let input: WallpaperInput
    @FocusState private var focused: Bool
    private var cap: Int {
        if case .scene(_, let fps) = plan { return fps }
        return 0
    }
    private var status: String {
        String(format: "step=%d;cap=%d;frames=%d;window=%d;fps=%.2f;ms=%.3f;black=%d;offset=%.0f;scene=%@", runtime.acceptanceStep, cap, runtime.acceptanceFrames, runtime.acceptanceReport.count, runtime.acceptanceReport.fps, runtime.acceptanceReport.p95*1000, input.black ? 1 : 0, runtime.acceptanceOffset, input.scene) + ";hyg=\(WallpaperStarCatalogue.bundled.verified);credit=\(input.credit);samples=\(runtime.acceptanceSamples);visible=\(runtime.acceptanceVisible);motion=\(runtime.acceptanceReduced);paused=\(runtime.acceptancePaused)"
    }
    var body: some View {
        VStack(alignment: .trailing) {
            Text(status).font(.system(size: 1)).foregroundStyle(.black)
                .accessibilityLabel(status).accessibilityIdentifier("a15-runtime")
            Button { runtime.advanceAcceptance() } label: {
                Text("Next").font(.system(size: 10)).foregroundStyle(.black)
                    .frame(width: 60, height: 30).contentShape(Rectangle())
            }
                .buttonStyle(BareButtonStyle())
                .accessibilityIdentifier("a15-next")
                .focused($focused)
        }
        .frame(width: 60, height: 38)
        .padding(.top, 48).padding(.trailing, 8)
        .onAppear { focused = true }
    }
}
#endif
#endif
