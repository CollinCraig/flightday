// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FlightDayCore",
    platforms: [.iOS(.v18), .macOS(.v15), .tvOS(.v18), .watchOS(.v11)],
    products: [
        .library(name: "FlightDayCore", targets: ["FlightDayCore"]),
        .library(name: "FlightDayUI", targets: ["FlightDayUI"]),
    ],
    targets: [
        .target(name: "FlightDayCore", resources: [.copy("Resources/wallpaper"), .copy("Resources/WallpaperPosters"), .process("Resources/integrations.v1.schema.json"), .process("Resources/DemoHouse"), .process("Resources/onboarding-suggest.json"), .process("Resources/onboarding-bare-minimum.json"), .process("Resources/backgrounds.json"), .process("Resources/wake-control-sample.json"), .process("Resources/wake-control-copy.json"), .process("Resources/goodnight-copy.json"), .process("Resources/house-check-capture.json"), .process("Resources/roles.v1.schema.json")]),
        .target(name: "FlightDayUI", dependencies: ["FlightDayCore"], resources: [.process("Resources")]),
        .testTarget(name: "FlightDayCoreTests", dependencies: ["FlightDayCore", "FlightDayUI"], resources: [.copy("Fixtures")]),
    ]
)
