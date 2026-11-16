import Foundation

/// Shared contract validation and in-memory replay; only the demo executes this locally.
enum FlightDayExtensions {
    static let schema: JSONValue = {
        guard let url = Bundle.module.url(forResource: "integrations.v1.schema", withExtension: "json"),
              let data = try? Data(contentsOf: url), let value = try? JSONValue.parse(data) else { return .null }
        return value
    }()
    static func validate(_ service: String, data: JSONValue) throws {
        let definition = schema["$defs"][service]
        guard !definition.isNull else { throw FlightDayCommandError("invalid") }
        do { try RoleSchema.validate(data, schema: definition, root: schema) }
        catch { throw FlightDayCommandError("invalid") }
        if service == "report_check", !data["action"].isNull, FlightDayCheckAction(data["action"]) == nil { throw FlightDayCommandError("policy_denied") }
    }
    static func apply(_ service: String, data: JSONValue, to original: JSONValue, now: Date, provider: String) throws -> JSONValue {
        try validate(service, data: data)
        var model = original.object
        switch service {
        case "register_integration":
            let raw = data["id"].string ?? "", id = raw.hasPrefix("x_") ? raw : "x_" + raw
            var integrations = original["integrations"].array
            let previous = integrations.first { $0["id"].string == id }
            var row = previous?.object ?? [:]
            let enabled = original["config"]["modules"][id].bool ?? true
            row.merge(["id": .string(id), "name": data["name"], "kind": "external", "provider": .string(provider), "enabled": .bool(enabled), "status": .string(enabled ? "on" : "off")]) { _, new in new }
            for key in ["provides", "version", "stale_after"] where !data[key].isNull { row[key] = data[key] }
            if !data["docs_url"].isNull { row["docs"] = data["docs_url"] }
            if !data["description"].isNull { row["summary"] = data["description"] }
            row["registered_at"] = previous?["registered_at"] ?? .string(ISO.string(now))
            integrations.removeAll { $0["id"].string == id }; integrations.append(.object(row)); model["integrations"] = .array(integrations)
            var config = original["config"].object, modules = original["config"]["modules"].object
            modules[id] = .bool(enabled); config["modules"] = .object(modules); model["config"] = .object(config)
        case "unregister_integration":
            let raw = data["id"].string ?? "", id = raw.hasPrefix("x_") ? raw : "x_" + raw
            model["integrations"] = .array(original["integrations"].array.filter { $0["id"].string != id })
            for field in ["lines", "checks"] { model[field] = .array(original[field].array.filter { $0["source"].string != id }) }
            var config = original["config"].object, modules = original["config"]["modules"].object
            modules[id] = nil; config["modules"] = .object(modules); model["config"] = .object(config)
        default:
            let source = data["source"].string ?? "", key = data["key"].string ?? ""
            guard original["integrations"].array.contains(where: { $0["id"].string == source }) else { throw FlightDayCommandError("unknown_source") }
            let field = service.contains("line") ? "lines" : "checks"
            var all = original[field].array.filter { !($0["source"].string == source && $0["key"].string == key) }
            if service == "post_line" || service == "report_check" && data["status"].string != "ok" {
                if service == "post_line" {
                    guard let until = data["until"].date, until > now, until.timeIntervalSince(now) <= 172_800 else { throw FlightDayCommandError("invalid") }
                }
                guard all.filter({ $0["source"].string == source }).count < 20 || field == "checks" else { throw FlightDayCommandError("invalid") }
                var row = data.object
                for (name, limit) in [("text", 80), ("title", 60), ("detail", 120)] {
                    if let text = row[name]?.string { row[name] = .string(FlightDayModel.Line.plain(text, limit: limit)) }
                }
                if let icon = data["icon"].string { row["icon"] = FlightDayIcons.symbol(for: icon) == nil ? nil : .string(icon.hasPrefix("mdi:") ? String(icon.dropFirst(4)) : icon) }
                if service == "post_line" { row["posted_at"] = .string(ISO.string(now)) }
                if service == "report_check", data["since"].isNull { row["since"] = .string(ISO.string(now)) }
                if service == "report_check", data["status"].string != "problem" { row["morning"] = .bool(false) }
                all.append(.object(row))
                model["integrations"] = .array(original["integrations"].array.map { integration in
                    guard integration["id"].string == source else { return integration }
                    var value = integration.object; value["last_post_at"] = .string(ISO.string(now)); return .object(value)
                })
            }
            model[field] = .array(all)
        }
        return .object(model)
    }
    static func project(_ raw: JSONValue, now: Date, personID: String?, screen: Bool) -> JSONValue {
        var model = raw.object
        let disabled = Set(raw["integrations"].array.filter { $0["enabled"].bool == false }.compactMap { $0["id"].string })
        for field in ["lines", "checks"] {
            model[field] = .array(raw[field].array.filter { row in
                !disabled.contains(row["source"].string ?? "")
                    && (row["person"].isNull || !screen && personID != nil && row["person"].string == personID)
                    && (field != "lines" || (row["until"].date ?? .distantPast) > now)
                    && (field != "checks" || row["status"].string != "ok")
            })
        }
        return .object(model)
    }
}
