import Foundation

/// Small validator for the checked-in Roles v1 schema; no network refs or evaluation.
enum RoleSchema {
    static func validate(_ value: JSONValue, schema: JSONValue, root: JSONValue, path: String = "") throws {
        func reject() throws -> Never { throw RoleError.invalid("Invalid roles config at " + (path.isEmpty ? "/" : path)) }
        if let ref = schema["$ref"].string {
            guard ref.hasPrefix("#/$defs/") else { try reject() }
            return try validate(value, schema: root["$defs"][String(ref.dropFirst(8))], root: root, path: path)
        }
        if !schema["oneOf"].array.isEmpty {
            guard schema["oneOf"].array.filter({ (try? validate(value, schema: $0, root: root, path: path)) != nil }).count == 1 else { try reject() }
        }
        let kinds = schema["type"].string.map { [$0] } ?? schema["type"].array.compactMap(\.string)
        let kind: String
        switch value { case .null: kind = "null"; case .bool: kind = "boolean"; case .number: kind = "number"; case .string: kind = "string"; case .array: kind = "array"; case .object: kind = "object" }
        if !kinds.isEmpty, !kinds.contains(kind), !(kind == "number" && kinds.contains("integer") && value.double?.rounded() == value.double) { try reject() }
        if !schema["enum"].array.isEmpty, !schema["enum"].array.contains(value) { try reject() }
        if let constant = schema.object["const"], value != constant { try reject() }
        if value.isNull { return }
        switch value {
        case .object(let fields):
            for key in schema["required"].array.compactMap(\.string) where fields[key] == nil { try reject() }
            let properties = schema["properties"].object
            for (key, item) in fields {
                if let rule = properties[key] { try validate(item, schema: rule, root: root, path: path + "/" + key) }
                else if let match = schema["patternProperties"].object.first(where: { key.range(of: $0.key, options: .regularExpression) != nil }) {
                    try validate(item, schema: match.value, root: root, path: path + "/" + key)
                } else if schema["additionalProperties"] == false { try reject() }
            }
        case .array(let items):
            if let n = schema["minItems"].int, items.count < n { try reject() }
            if schema["uniqueItems"] == true, Set(items).count != items.count { try reject() }
            if let rule = schema.object["contains"], !items.contains(where: { (try? validate($0, schema: rule, root: root, path: path)) != nil }) { try reject() }
            if let rule = schema.object["items"] { for (i, item) in items.enumerated() { try validate(item, schema: rule, root: root, path: path + "/\(i)") } }
        case .string(let text):
            if let n = schema["minLength"].int, text.count < n { try reject() }
            if let n = schema["maxLength"].int, text.count > n { try reject() }
            if let pattern = schema["pattern"].string, text.range(of: pattern, options: .regularExpression) == nil { try reject() }
            if schema["format"].string == "date" {
                let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd"; f.isLenient = false
                guard let day = f.date(from: text), f.string(from: day) == text else { try reject() }
            }
        case .number(let n):
            if !n.isFinite { try reject() }
            if let minimum = schema["minimum"].double, n < minimum { try reject() }
            if let maximum = schema["maximum"].double, n > maximum { try reject() }
        default: break
        }
    }
}
