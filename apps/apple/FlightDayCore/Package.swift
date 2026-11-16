// swift-tools-version: 6.0
import PackageDescription
import Foundation

// TRACK is selected by build-track.sh, before package resolution. Default is Public.
let track: String = {
    let value = ProcessInfo.processInfo.environment["TRACK"] ?? "public"
    precondition(["public", "house"].contains(value), "TRACK must be public or house")
    return value
}()
let house = track == "house"
let resourceRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Sources/FlightDayCore/Resources").resolvingSymlinksInPath()
// Enumerate relative paths: /tmp may resolve to /private/tmp on macOS.
let privateFiles = (FileManager.default.enumerator(atPath: resourceRoot.path)?.allObjects as? [String] ?? []).filter {
    let file = resourceRoot.appendingPathComponent($0)
    return file.lastPathComponent.contains(".private.") && ((try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true)
}.map { "Resources/" + $0 }.sorted()
let privateResources: [Resource] = house ? privateFiles.map { .process($0) } : []
let trackSettings: [SwiftSetting] = house ? [.define("FLIGHTDAY_HOUSE")] + (privateFiles.contains("Resources/house-roles.private.json") ? [.define("FLIGHTDAY_BUNDLED_HOUSE_ROLES")] : []) : []

let package = Package(
    name: "FlightDayCore",
    platforms: [.iOS(.v18), .macOS(.v15), .tvOS(.v18), .watchOS(.v11)],
    products: [
        .library(name: "FlightDayCore", targets: ["FlightDayCore"]),
        .library(name: "FlightDayUI", targets: ["FlightDayUI"]),
    ],
    targets: [
        .target(name: "FlightDayCore", exclude: house ? [] : privateFiles, resources: [.copy("Resources/wallpaper"), .copy("Resources/WallpaperPosters"), .process("Resources/integrations.v1.schema.json"), .process("Resources/DemoHouse"), .process("Resources/onboarding-suggest.json"), .process("Resources/onboarding-bare-minimum.json"), .process("Resources/backgrounds.json"), .process("Resources/wake-control-sample.json"), .process("Resources/wake-control-copy.json"), .process("Resources/goodnight-copy.json"), .process("Resources/house-check-capture.json"), .process("Resources/roles.v1.schema.json"), .process("Resources/roles-demo-provisional.json")] + privateResources,
                swiftSettings: trackSettings),
        .target(name: "FlightDayUI", dependencies: ["FlightDayCore"], resources: [.process("Resources")], swiftSettings: trackSettings),
        .testTarget(name: "FlightDayCoreTests", dependencies: ["FlightDayCore", "FlightDayUI"], resources: [.copy("Fixtures")], swiftSettings: trackSettings),
    ]
)
