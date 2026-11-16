import Foundation

/// Explicit XCTest-only route. Release builds cannot select a fake agent surface.
public enum AgentCaptureGate {
    public static var enabled: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-FDAgentCapture") &&
            ProcessInfo.processInfo.environment["OMARCHY_CAPTURE_READ_ONLY"] == "1"
        #else
        false
        #endif
    }
}
