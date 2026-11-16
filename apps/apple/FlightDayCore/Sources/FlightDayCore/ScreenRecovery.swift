import Foundation

/// Authentication loss is actionable only for paired screens. Outages and policy denials never reset setup.
public enum ScreenRecovery: String, Codable, Sendable, Equatable {
    case removed, repairNeeded = "repair_needed"
    public var message: String {
        switch self {
        case .removed: "This screen was removed from Flight Day"
        case .repairNeeded: "Pair this screen again"
        }
    }
    public var initialStep: FlightDayOnboarding.Step { self == .removed ? .welcome : .signIn }
    public static func detect(_ error: Error, pairedScreen: Bool) -> Self? {
        // The migration error identifies an old screen even if its saved format predates pairedScreen.
        if (error as? FlightDayCommandError)?.code == "repair_needed" { return .repairNeeded }
        guard pairedScreen else { return nil }
        if let failure = error as? FlightDayCommandError {
            switch failure.code {
            case "repair_needed": return .repairNeeded
            case "unauthorized": return .removed
            default: return nil
            }
        }
        return isAuthenticationFailure(error) ? .removed : nil
    }
    public static func isAuthenticationFailure(_ error: Error) -> Bool {
        if (error as? FlightDayCommandError)?.code == "unauthorized" { return true }
        if let failure = error as? HAError {
            switch failure { case .unauthorized, .http(401): return true; default: break }
        }
        return false
    }
    public static func inModel(_ model: JSONValue, screenID: String?) -> Self? {
        guard let screenID, model["screens"][screenID]["state"] == "repair_needed" else { return nil }
        return .repairNeeded
    }
}

/// The integration owns switch classification. A missing list means no lights, with no registry fallback.
public enum PairedScreenLights {
    public static func read(model: JSONValue, entities: [String: HAEntity], hidden: Set<String> = []) -> [HAEntity] {
        model["lists"]["lights"].array.compactMap(\.string).compactMap { entities[$0] }
            .filter { !$0.isUnavailable && !hidden.contains($0.entityID) }
    }
}
