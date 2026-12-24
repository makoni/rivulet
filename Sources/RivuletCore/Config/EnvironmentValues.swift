// Ported from Miniflux internal/config/parser.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation

/// Fetch the raw value and report a parsing error using the same environment key.
struct EnvironmentValues {
    let environment: [String: String]

    func text(variable: String) -> String? {
        guard let raw = environment[variable] else { return nil }
        let value = raw.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    func integer(variable: String, fallback: Int, minimum: Int = 1, maximum: Int = .max) throws -> Int {
        guard let value = text(variable: variable) else { return fallback }
        guard let number = Int(value) else {
            throw ConfigError.invalidValue(variable: variable, value: value, reason: "expected an integer")
        }
        guard number >= minimum else {
            throw ConfigError.invalidValue(variable: variable, value: value, reason: "must be at least \(minimum)")
        }
        guard number <= maximum else {
            throw ConfigError.invalidValue(variable: variable, value: value, reason: "must be at most \(maximum)")
        }
        return number
    }

    /// All scheduling intervals are read in minutes and converted to whole seconds.
    func minutes(variable: String, fallback: Int) throws -> Int {
        try integer(variable: variable, fallback: fallback, maximum: Int.max / 60)
    }

    /// An explicitly empty choice is invalid, even when omission selects the default.
    func choice<Value: RawRepresentable & CaseIterable>(variable: String, fallback: Value) throws -> Value
        where Value.RawValue == String {
        guard let raw = environment[variable] else { return fallback }
        let normalized = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard let parsed = Value(rawValue: normalized) else {
            let allowed = Value.allCases.map(\.rawValue).joined(separator: ", ")
            throw ConfigError.invalidValue(variable: variable, value: raw, reason: "expected one of: \(allowed)")
        }
        return parsed
    }

    func boolean(variable: String, fallback: Bool) throws -> Bool {
        guard let raw = environment[variable] else { return fallback }
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "": return fallback
        case "1", "yes", "true", "on": return true
        case "0", "no", "false", "off": return false
        default:
            throw ConfigError.invalidValue(variable: variable, value: raw,
                reason: "expected a boolean (1/0, true/false, yes/no, on/off)")
        }
    }
}
