import SwiftUI
import FlightDayCore

/// Compatibility entry point. The Goodnight wake block owns free versus validated editing.
public struct NightRows: View {
    let preview: Bool
    let onWake: (() -> Void)?
    public init(dark: Bool = false, preview: Bool = false, onWake: (() -> Void)? = nil) { self.preview = preview; self.onWake = onWake }
    public var body: some View { GoodnightFlow(embedded: true, preview: preview) { onWake?() } }
}
