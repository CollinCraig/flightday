#if os(iOS) || os(tvOS)
import UIKit
import FlightDayCore

@MainActor public final class WallpaperVideoAppDelegate: NSObject, UIApplicationDelegate {
    @MainActor private final class Completion {
        var callback: (() -> Void)?
        init(_ callback: @escaping () -> Void) { self.callback = callback }
        func finish() { let value = callback; callback = nil; value?() }
    }
    public func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == WallpaperVideoService.sessionIdentifier else { completionHandler(); return }
        let box = Completion(completionHandler)
        Task { await WallpaperVideoService.shared.reconnect { box.finish() } }
    }
}
#endif
