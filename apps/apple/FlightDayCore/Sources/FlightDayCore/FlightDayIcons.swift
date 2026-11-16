import Foundation

/// Generated from the canonical icons.v1.json vocabulary. Unknown or absent semantic names have no icon.
/// All 48 symbols predate the iOS 18 / macOS 15 / tvOS 18 / watchOS 11 deployment targets.
public enum FlightDayIcons {
    public static let symbols: [String: String] = [
        "recycle": "arrow.3.trianglepath",
        "trash": "trash",
        "calendar": "calendar",
        "clock": "clock",
        "alarm": "alarm",
        "bell": "bell",
        "door": "door.left.hand.closed",
        "window": "window.vertical.closed",
        "lock": "lock",
        "key": "key",
        "light": "lightbulb",
        "lamp": "lamp.table",
        "plug": "powerplug",
        "power": "power",
        "battery": "battery.25",
        "water": "drop",
        "leak": "drop.triangle",
        "thermometer": "thermometer.medium",
        "fan": "fan",
        "air-filter": "air.purifier",
        "snow": "snowflake",
        "sun": "sun.max",
        "moon": "moon",
        "cloud": "cloud",
        "rain": "cloud.rain",
        "wind": "wind",
        "storm": "cloud.bolt.rain",
        "car": "car",
        "package": "shippingbox",
        "person": "person",
        "pet": "pawprint",
        "plant": "leaf",
        "wrench": "wrench.and.screwdriver",
        "vacuum": "fan.floor",
        "camera": "video",
        "wifi": "wifi",
        "phone": "iphone",
        "mail": "envelope",
        "cart": "cart",
        "food": "fork.knife",
        "coffee": "cup.and.saucer",
        "medicine": "pills",
        "school": "graduationcap",
        "briefcase": "briefcase",
        "star": "star",
        "info": "info.circle",
        "warning": "exclamationmark.triangle",
        "check": "checkmark.circle",
    ]
    public static func symbol(for name: String?) -> String? {
        guard var name else { return nil }
        if name.hasPrefix("mdi:") { name = String(name.dropFirst(4)) }
        guard name.count <= 32, !name.isEmpty,
              name.unicodeScalars.allSatisfy({ (97...122).contains($0.value) || (48...57).contains($0.value) || $0.value == 45 }) else { return nil }
        return symbols[name]
    }
}
