import SwiftUI
import AppIntents
import WidgetKit
import UserNotifications
import FlightDayCore
import FlightDayUI

@main
struct FlightDayApp: App {
    @UIApplicationDelegateAdaptor(WallpaperVideoAppDelegate.self) private var videoDelegate
    @State private var model = AppModel.shared

    init() {
        FlightDayFonts.register()
        if AgentCaptureGate.enabled || AgentProductionCapture.enabled { return }
        FlightDayShortcuts.updateAppShortcutParameters()
        let model = AppModel.shared
        ClockPreferences.shared.installChangeHandler { WidgetCenter.shared.reloadAllTimelines(); FlightDayShortcuts.updateAppShortcutParameters() }
        // Tracked mission / priorities changed → widgets, Live Activity, alerts and the Watch follow.
        model.space.onPrefsChanged = { _ in
            WidgetCenter.shared.reloadAllTimelines()
            Task { @MainActor in
                await LaunchActivityManager.shared.sync(model: model)
                await Notifier.shared.scheduleVisibilityAlerts(model: model, askPermission: model.space.prefs.trackedLaunchID != nil)
                if model.config.ha != nil { WatchSync.shared.push(config: model.config) }
            }
        }
        model.home.onAlarmChanged = { alarm in
            WidgetCenter.shared.reloadAllTimelines()
            guard model.home.contract != 3, !UserDefaults.standard.bool(forKey: LocalProvider.enabledKey) || model.config.ha != nil else { return }
            Task { await Notifier.shared.scheduleAlarm(alarm, askPermission: !UserDefaults.standard.bool(forKey: "flightday.core.onboarding-notifications")) }
        }
        model.home.onWallEvent = { e in Task { @MainActor in LaunchActivityManager.shared.handle(e, model: model) } }
        Notifier.registerCategories()
        UNUserNotificationCenter.current().delegate = NotificationHandler.shared
        if SleepLog.available { model.healthSleep = { await SleepLog.read() } }
        model.onBriefing = { end in Task { @MainActor in await LaunchActivityManager.shared.startBriefing(model: model, end: end) } }
        model.onBriefingEnd = { Task { await LaunchActivityManager.shared.endBriefing() } }
        if !ProcessInfo.processInfo.arguments.contains("-FDOnboardingFake"), !ProcessInfo.processInfo.arguments.contains("-FDStandaloneCapture"), model.isDemo || model.config.ha != nil || !Keychain.allowsFirstRun {
            model.start()
            WatchSync.shared.start(model: model)
        }
        if !ProcessInfo.processInfo.arguments.contains("-FDOnboardingFake"), !ProcessInfo.processInfo.arguments.contains("-FDStandaloneCapture"), model.config.ha == nil, UserDefaults.standard.bool(forKey: "flightday.standalone.enabled") {
            _ = model.startDeviceCore()
        }
        // A wall-mounted iPad on power should not dim; phones keep their normal auto-lock.
        if UIDevice.current.userInterfaceIdiom == .pad { KeepAwake.apply(true) }
    }

    private var isolatedStandalone: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-FDStandaloneCapture") && ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] == "1"
        #else
        false
        #endif
    }

    var body: some Scene {
        WindowGroup {
            AgentCaptureHost(device: .iphone) {
            Group {
                if AgentProductionCapture.enabled { DashboardRoot() }
                else if isolatedStandalone && !ProcessInfo.processInfo.arguments.contains("-FDOnboardingFake") {
                    StandaloneHome(isolated: true)
                } else {
                    FlightDaySetupRoot {
                        if isolatedStandalone || LocalProvider.mayActivate(optedIn: UserDefaults.standard.bool(forKey: LocalProvider.enabledKey), hasConnection: model.config.ha != nil, connectionItemAbsent: Keychain.allowsFirstRun, demo: model.isDemo) {
                            StandaloneHome(isolated: isolatedStandalone)
                        } else { DashboardRoot() }
                    }
                }
            }
            }
                .environment(model)
                .task {
                    guard !isolatedStandalone, !AgentCaptureGate.enabled, !AgentProductionCapture.enabled else { return }
                    // Keep the Live Activity and alerts in step with fresh launch data.
                    while !Task.isCancelled {
                        await LaunchActivityManager.shared.sync(model: model)
                        await Notifier.shared.scheduleVisibilityAlerts(model: model, askPermission: false)
                        try? await Task.sleep(for: .seconds(60))
                    }
                }
        }
    }
}
