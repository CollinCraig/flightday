import SwiftUI
import FlightDayCore
import os
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
import IOKit.ps
#endif

@MainActor @Observable final class WallpaperRuntime {
    var fps = 0
    var level: WallpaperFrameGuard.Level = .scenes30
    let telemetry = WallpaperFrameTelemetry()
    #if DEBUG
    var acceptanceSamples = 0
    var acceptanceVisible = false
    var acceptanceReduced = false
    var acceptancePaused = false
    var acceptanceStep = 0
    var acceptanceOffset: TimeInterval = 0
    var acceptancePower = WallpaperPower()
    var acceptanceMotion = false
    var acceptanceNight = false
    var acceptanceBedroom = false
    var acceptanceScene = "sky"
    var acceptanceFrames = 0
    var acceptanceReport = WallpaperFrameReport(count: 0, p95: 0, elapsed: 0)
    #endif
    var acceptanceEnabled: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["FD_A15_CAPTURE"] == "1"
        #else
        false
        #endif
    }
    var sceneOverride: String? {
        #if DEBUG
        acceptanceEnabled ? acceptanceScene : nil
        #else
        nil
        #endif
    }
    var nightOverride: Bool? {
        #if DEBUG
        acceptanceEnabled ? acceptanceNight : nil
        #else
        nil
        #endif
    }
    var bedroomOverride: Bool? {
        #if DEBUG
        acceptanceEnabled ? acceptanceBedroom : nil
        #else
        nil
        #endif
    }
    var motionOverride: Bool {
        #if DEBUG
        acceptanceEnabled && acceptanceMotion
        #else
        false
        #endif
    }
    private var hasBeenVisible = false
    private var governor = WallpaperGovernor()
    private var guardrail = WallpaperFrameGuard()
    func sample(visible: Bool, reduceMotion: Bool, pauseOnBattery: Bool) {
        var p = WallpaperPower()
        p.visible = visible; p.reduceMotion = reduceMotion
        p.thermal = ProcessInfo.processInfo.thermalState.rawValue
        #if os(iOS) || os(macOS) || os(tvOS)
        p.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        #endif
        #if os(iOS)
        UIDevice.current.isBatteryMonitoringEnabled = true
        p.phone = UIDevice.current.userInterfaceIdiom == .phone
        p.unplugged = UIDevice.current.batteryState == .unplugged
        let battery = UIDevice.current.batteryLevel
        if battery >= 0 { p.battery = Double(battery) }
        #elseif os(macOS)
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                if let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] {
                    p.unplugged = d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue
                    if let current = d[kIOPSCurrentCapacityKey] as? NSNumber, let maximum = d[kIOPSMaxCapacityKey] as? NSNumber, maximum.doubleValue > 0 { p.battery = current.doubleValue/maximum.doubleValue }
                }
            }
        }
        #endif
        #if DEBUG
        // Capture-only hooks are explicit, bounded, and never write device or house state.
        let env = ProcessInfo.processInfo.environment
        if let value = env["FD_WALLPAPER_LOW_POWER"] { p.lowPower = value == "1" }
        if let value = env["FD_WALLPAPER_BATTERY"].flatMap(Double.init), (0...1).contains(value) { p.battery = value }
        if let value = env["FD_WALLPAPER_UNPLUGGED"] { p.unplugged = value == "1" }
        if let value = env["FD_WALLPAPER_THERMAL"].flatMap(Int.init), (0...3).contains(value) { p.thermal = value }
        #endif
        var policyNow = Date.now
        #if DEBUG
        if acceptanceEnabled {
            var injected = acceptancePower
            injected.phone = p.phone; injected.visible = p.visible; injected.reduceMotion = reduceMotion
            p = injected
            policyNow = Date(timeIntervalSince1970: 1_800_000_000 + acceptanceOffset)
        }
        #endif
        // Initial inactive scene bootstrap is not a foreground-to-background pause.
        if !p.visible && !hasBeenVisible { fps = 0; return }
        if p.visible { hasBeenVisible = true }
        let report = telemetry.drain()
        #if DEBUG
        if acceptanceEnabled { acceptanceReport = report; acceptanceFrames += report.count }
        #endif
        if guardrail.observe(report, now: .now) {
            level = guardrail.level
            let rawLevel = level.rawValue
            Logger(subsystem: "app.flightday.wallpaper", category: "frameGuard").info("Wallpaper frame level \(rawLevel)")
        }
        if PerfLog.enabled {
            PerfLog.write(String(format: "wallpaper callbacks=%d fps=%.1f draw-p95=%.2fms level=%d", report.count, report.fps, report.p95*1000, level.rawValue))
        }
        fps = governor.update(p, now: policyNow, pauseOnBattery: pauseOnBattery)
        #if DEBUG
        if acceptanceEnabled { acceptanceSamples += 1; acceptanceVisible = p.visible; acceptanceReduced = p.reduceMotion; acceptancePaused = governor.paused }
        #endif
    }
}
