#if os(iOS)
import AppIntents
import SwiftUI
import WidgetKit
import FlightDayCore

// Control Center / Lock Screen / Action button controls (iOS 18 and later).

/// One press runs the house's Goodnight routine with the wake time already stored.
struct GoodnightControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.collincraig.omarchywall.control.goodnight") {
            ControlWidgetButton(action: GoodnightIntent()) {
                Label("Goodnight", systemImage: "moon.fill")
            }
        }
        .displayName("Goodnight")
        .description("Runs the Goodnight routine: lights and TVs off, sleep sounds on, launch alarm armed.")
    }
}

/// Shows whether any light is on; toggling turns all of them on or off.
struct LightsControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.collincraig.omarchywall.control.lights", provider: Provider()) { anyOn in
            ControlWidgetToggle("Lights", isOn: anyOn, action: SetAllLightsIntent()) { on in
                Label(on ? "On" : "Off", systemImage: on ? "lightbulb.fill" : "lightbulb")
            }
        }
        .displayName("Lights")
        .description("Turn every light on or off.")
    }

    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }
        func currentValue() async throws -> Bool {
            try await HAClient.fromKeychain().states().contains { $0.domain == "light" && $0.isOn }
        }
    }
}
#endif
