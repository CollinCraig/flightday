import Foundation

/// Only the transport and authenticated identity are replaced; all navigation is production UI.
public enum AgentProductionCapture {
    public static var enabled: Bool {
        false
    }
}
