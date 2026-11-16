import Foundation

/// Stable keys shared with the web copy deck and the native string catalog.
public enum ThemeCopy {
    public static func text(_ key: String) -> String {
        let value = Bundle.module.localizedString(forKey: key, value: nil, table: "Localizable")
        // SwiftPM command-line builds can package the catalog source instead of compiling it.
        return value == key ? catalogValues[key] ?? key : value
    }
    private static let catalogValues: [String: String] = {
        guard let url = Bundle.module.url(forResource: "Localizable", withExtension: "xcstrings"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let strings = root["strings"] as? [String: [String: Any]] else { return [:] }
        return strings.compactMapValues { row in
            let locales = row["localizations"] as? [String: [String: Any]]
            let unit = locales?["en"]?["stringUnit"] as? [String: String]
            return unit?["value"]
        }
    }()
    public static func format(_ key: String, _ values: [String: String]) -> String {
        values.reduce(text(key)) { $0.replacingOccurrences(of: "{" + $1.key + "}", with: $1.value) }
    }
}
