import Foundation

/// A JSON value that survives round trips without a typed model.
///
/// The client stores fields it does not understand as `JSONValue` and writes
/// them back on the next push, so a newer client's data is never destroyed by an
/// older one. Numbers keep their integer spelling when they are whole.
public enum JSONValue: Hashable, Sendable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .number(let value):
            if value.rounded() == value, abs(value) < 9_007_199_254_740_992 {
                try container.encode(Int64(value))
            } else {
                try container.encode(value)
            }
        case .string(let value):
            try container.encode(value)
        case .array(let values):
            try container.encode(values)
        case .object(let values):
            try container.encode(values)
        }
    }

    // MARK: - Convenience accessors

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var intValue: Int64? {
        if case .number(let value) = self { return Int64(value) }
        return nil
    }

    public var doubleValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    /// Stable text used for debugging, logs and conflict display.
    public var canonicalDescription: String {
        guard let data = try? VeyoraJSON.encoder().encode(self),
              let text = String(data: data, encoding: .utf8)
        else { return "null" }
        return text
    }
}

// MARK: - Value bridging

public extension JSONValue {
    init(string: String?) {
        if let string { self = .string(string) } else { self = .null }
    }

    init(int: Int64?) {
        if let int { self = .number(Double(int)) } else { self = .null }
    }

    init(int: Int?) {
        if let int { self = .number(Double(int)) } else { self = .null }
    }

    init(double: Double?) {
        if let double { self = .number(double) } else { self = .null }
    }

    init(bool: Bool?) {
        if let bool { self = .bool(bool) } else { self = .null }
    }

    init(date: Date?) {
        if let date { self = .string(VeyoraJSON.format(date)) } else { self = .null }
    }

    init(civilDate: CivilDate?) {
        if let civilDate { self = .string(civilDate.description) } else { self = .null }
    }

    init(strings: [String]) {
        self = .array(strings.map { .string($0) })
    }
}
