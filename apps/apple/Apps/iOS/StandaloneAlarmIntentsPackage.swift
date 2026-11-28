import AppIntents
import FlightDayUI

@available(iOS 26.0, *)
struct FlightDayAlarmAppPackage: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] { [StandaloneAlarmIntentsPackage.self] }
}
