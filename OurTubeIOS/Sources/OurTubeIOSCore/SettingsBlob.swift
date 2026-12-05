import Foundation

/// One synced setting: its JSON value, when it last changed and (for debugging only) which device.
public struct SettingsEntry: Codable, Equatable, Sendable {
    /// The setting's JSON value, exactly as `AppSettings` encodes it. JSON key `v`.
    public var value: JSONValue
    /// Milliseconds since 1970, UTC, of the change that produced `value`. JSON key `t`.
    public var stamp: Int64
    /// Short device tag (JSON key `d`). Never used to decide anything except as the last tie-break.
    public var device: String?

    public init(value: JSONValue, stamp: Int64, device: String? = nil) {
        self.value = value
        self.stamp = stamp
        self.device = device
    }

    private enum CodingKeys: String, CodingKey {
        case value = "v"
        case stamp = "t"
        case device = "d"
    }

    /// Equal value and stamp (the device tag is ignored).
    func hasSameContent(as other: SettingsEntry) -> Bool {
        stamp == other.stamp && value == other.value
    }
}

/// The versioned settings document stored in iCloud and on the NAS.
///
/// JSON shape: `{"schema":1,"entries":{"<AppSettings key>":{"v":<json>,"t":<ms>,"d":"<tag>"}}}`.
/// Keys the running app does not know (from a newer version) stay in `entries`, and unknown
/// top-level fields stay in `extras`; both are written back untouched.
public struct SettingsBlob: Codable, Equatable, Sendable {
    /// Schema the running app writes.
    public static let currentSchema = 1
    /// Largest encoded blob accepted or produced, in bytes.
    public static let maxBytes = 64 * 1024

    public var schema: Int
    public var entries: [String: SettingsEntry]
    /// Unknown top-level fields from a newer app version, kept for round trips.
    public var extras: [String: JSONValue]

    public init(
        schema: Int = SettingsBlob.currentSchema,
        entries: [String: SettingsEntry] = [:],
        extras: [String: JSONValue] = [:]
    ) {
        self.schema = schema
        self.entries = entries
        self.extras = extras
    }

    public var isEmpty: Bool { entries.isEmpty }

    private struct DynamicKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicKey.self)
        schema = try container.decode(Int.self, forKey: DynamicKey("schema"))
        entries = try container.decodeIfPresent([String: SettingsEntry].self, forKey: DynamicKey("entries")) ?? [:]
        var rest: [String: JSONValue] = [:]
        for key in container.allKeys where key.stringValue != "schema" && key.stringValue != "entries" {
            rest[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
        }
        extras = rest
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: DynamicKey.self)
        for (key, value) in extras where key != "schema" && key != "entries" {
            try container.encode(value, forKey: DynamicKey(key))
        }
        try container.encode(schema, forKey: DynamicKey("schema"))
        try container.encode(entries, forKey: DynamicKey("entries"))
    }

    /// Same schema, extras and entry content (device tags ignored).
    func hasSameContent(as other: SettingsBlob) -> Bool {
        guard schema == other.schema, extras == other.extras, entries.count == other.entries.count else {
            return false
        }
        for (key, entry) in entries {
            guard let theirs = other.entries[key], entry.hasSameContent(as: theirs) else { return false }
        }
        return true
    }
}
