import SwiftUI
import WidgetKit

@main
struct FlightDayWidgetBundle: WidgetBundle {
    var body: some Widget {
        NextLaunchWidget()
        NextEventWidget()
        WakeWidget()
        #if !os(macOS)
        WakeLaunchWidget()
        #endif
        #if !os(watchOS)
        LightsWidget()
        BriefingWidget()
        #endif
        #if os(iOS)
        LaunchLiveActivity()
        WakeLiveActivity()
        BriefingLiveActivity()
        GoodnightControl()
        LightsControl()
        #endif
    }
}
