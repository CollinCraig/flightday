import SwiftUI
import AppIntents
import WidgetKit
import FlightDayCore
import FlightDayUI

@main
struct FlightDayMacApp: App {
    @State private var model = AppModel.shared
    @State private var menuClock = MenuClock()
    @State private var dashboardReady: Bool

    init() {
        FlightDayFonts.register()
        FlightDayShortcuts.updateAppShortcutParameters()
        let model = AppModel.shared
        ClockPreferences.shared.installChangeHandler { WidgetCenter.shared.reloadAllTimelines(); FlightDayShortcuts.updateAppShortcutParameters() }
        model.space.onPrefsChanged = { _ in WidgetCenter.shared.reloadAllTimelines() }
        model.home.onAlarmChanged = { _ in WidgetCenter.shared.reloadAllTimelines() }
        let setup = PlatformSetupPolicy.recorded || PlatformSetupPolicy.needsSetup(hasConnection: model.config.ha != nil, keychainAllowsFirstRun: Keychain.allowsFirstRun, standalone: UserDefaults.standard.bool(forKey: LocalProvider.enabledKey), demo: model.isDemo)
        _dashboardReady = State(initialValue: !setup)
        if !setup { model.start() }
        DispatchQueue.main.async { OffscreenSnapshot.runIfRequested(model: model) }
    }

    var body: some Scene {
        Window("Flight Day", id: "main") {
            FlightDaySetupRoot(onCompletion: { dashboardReady = true }) { DashboardRoot() }
                .environment(model)
                .frame(minWidth: dashboardReady ? 900 : 720, minHeight: dashboardReady ? 620 : 560)
                .onChange(of: model.isDemo) { _, demo in if demo { dashboardReady = true } }
                .onChange(of: dashboardReady) { _, ready in
                    guard ready, let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) ?? NSApp.keyWindow else { return }
                    window.setContentSize(NSSize(width: 1360, height: 850)); window.center()
                }
                .background(Color(hex: "0b0d14"))
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: dashboardReady ? 1360 : 720, height: dashboardReady ? 850 : 560)

        MenuBarExtra(isInserted: $dashboardReady) {
            MenuPanel().environment(model)
        } label: {
            // Next launch (tracked mission first) right in the menu bar.
            Image(systemName: menuClock.live ? "dot.radiowaves.left.and.right" : "flame")
            Text(menuClock.text)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Text for the menu-bar item, refreshed twice a minute.
@MainActor @Observable
final class MenuClock {
    var text = ""
    var live = false
    private var task: Task<Void, Never>?
    init() {
        task = Task { [weak self] in
            while !Task.isCancelled {
                let sel = AppModel.shared.space.selection
                if let l = sel.headline {
                    self?.live = l.isLive()
                    self?.text = l.precise ? (l.net > .now ? "T-" : "T+") + Countdown.compact(to: l.net) : l.rocket
                } else { self?.text = ""; self?.live = false }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}

struct MenuPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    @State private var router = Router()

    var body: some View {
        let t = Theme.named(model.themeID)
        VStack(alignment: .leading, spacing: 12) {
            if let l = model.space.selection.headline {
                VStack(alignment: .leading, spacing: 4) {
                    TileTitle(model.space.selection.isPinned ? "Tracking" : "Next launch")
                    ManifestRow(l, compact: true)
                    HStack(spacing: 8) {
                        Button { open("omarchywall://watch/\(l.id)") } label: { Label(l.isLive() ? "Watch live" : "Flight Director", systemImage: "play.fill").ofont(.chip, .semibold).labelStyle(.titleAndIcon).padding(.horizontal, 10).padding(.vertical, 5) }
                            .buttonStyle(OButtonStyle(prominent: l.isLive(), tint: l.isLive() ? t.red : nil)).clipShape(Capsule())
                        TrackButton(l)
                    }
                }
            } else {
                Standby("antenna.radiowaves.left.and.right", "No launch data yet")
            }
            if !model.limits.isEmpty {
                Hairline()
                TileTitle("Plan limits")
                ForEach(model.limits) { l in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("\(l.label) · \(l.windowLabel)").ofont(.secondary, .semibold).foregroundStyle(t.fg2)
                            Spacer()
                            Text("\(Int(l.leftPercent.rounded()))% left").ofont(.chip, .semibold, mono: true).foregroundStyle(l.usedPercent >= 90 ? t.red : t.fg2)
                        }
                        Meter(l.usedPercent / 100, color: l.usedPercent >= 90 ? t.red : l.usedPercent >= 75 ? t.org : t.acc)
                    }
                }
            }
            if let a = model.activity, a.running > 0 {
                Text("\(a.running) agent\(a.running == 1 ? "" : "s") running").ofont(.chip, .medium).foregroundStyle(t.grn)
            }
            Hairline()
            TileTitle("Quick actions")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                quick("Goodnight", "moon") { open("omarchywall://goodnight") }
                quick("Ambient", "photo") { open("omarchywall://ambient") }
                quick("Space", "globe.americas") { open("omarchywall://space") }
                quick("Try the alarm", "sunrise") { open("omarchywall://sequence") }
                ForEach(model.home.scenes.prefix(4)) { s in quick(s.name, "sparkles") { Task { await model.home.activate(s) } } }
            }
            Hairline()
            HStack {
                Button("Open dashboard") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
                Button("Settings…") { open("omarchywall://settings") }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.plain).ofont(.chip, .medium).foregroundStyle(t.fg)
        }
        .padding(16)
        .frame(width: 360)
        .background(t.bg4)
        .environment(router)
        .flightDayTypography(t)
    }

    private func open(_ url: String) {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        if let u = URL(string: url) { openURL(u) }
    }

    private func quick(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).ofont(.secondary, .semibold).labelStyle(.titleAndIcon).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 8)
        }
        .buttonStyle(OButtonStyle())
    }
}

/// Captures only: `OW_SNAPSHOT=<png path>` renders the dashboard in a window that is never shown, writes it to the file
/// after `OW_SNAPSHOT_WAIT` seconds (default 14) and quits. `OW_SNAPSHOT_SIZE=1440x900` sets the size. This works with
/// the display asleep or the Mac locked, when a real window cannot be captured. The globe (a Metal layer) is not drawn
/// by this path; everything else is.
@MainActor
enum OffscreenSnapshot {
    private static var window: NSWindow?

    static func runIfRequested(model: AppModel) {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["OW_SNAPSHOT"] else { return }
        let parts = (env["OW_SNAPSHOT_SIZE"] ?? "1440x900").split(separator: "x").compactMap { Double($0) }
        let size = NSSize(width: parts.first ?? 1440, height: parts.count > 1 ? parts[1] : 900)
        let host = NSHostingView(rootView: FlightDaySetupRoot { DashboardRoot() }.environment(model).frame(width: size.width, height: size.height).background(Color(hex: "0b0d14")))
        host.frame = NSRect(origin: .zero, size: size)
        let w = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = host
        w.orderBack(nil)            // far off screen: the views need a window to start their work
        window = w
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Double(env["OW_SNAPSHOT_WAIT"] ?? "") ?? 14))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(2) }
            host.cacheDisplay(in: host.bounds, to: rep)
            let ok = (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
            exit(ok ? 0 : 3)
        }
    }
}
