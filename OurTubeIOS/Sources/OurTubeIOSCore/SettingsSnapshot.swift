import Foundation

/// Result of applying remote entries to the settings.
public struct SettingsApplyResult {
    public var settings: AppSettings
    /// Keys whose remote value was written (or already equal) and whose remote stamp should be stored.
    public var appliedKeys: [String]
    /// Known synced keys whose value could not be decoded as that setting; left untouched.
    public var rejectedKeys: [String]
    /// Unknown keys (newer app version) and device-local keys; left untouched.
    public var ignoredKeys: [String]
}

/// Extracts a blob from `AppSettings` and applies entries back to it. Pure; no I/O.
public enum SettingsSnapshot {
    /// `AppSettings` encodes an enum-keyed dictionary as a flat `[k1, v1, k2, v2]` array in
    /// dictionary order, which varies between instances. These keys are put in sorted-key order so
    /// equal settings always give equal JSON (the decoder accepts any order).
    private static let flatPairKeys: Set<String> = ["sponsorBlockActions"]

    /// The JSON value of every tracked key of `settings`. An optional that is `nil` is `.null`
    /// (the synthesized encoder omits it).
    public static func values(of settings: AppSettings) -> [String: JSONValue] {
        guard let whole = try? JSONValue(encoding: settings), case .object(let object) = whole else { return [:] }
        var result: [String: JSONValue] = [:]
        for key in SettingsSyncPolicy.trackedKeys where object[key] != nil || isOptionalKey(key) {
            result[key] = normalise(key: key, object[key] ?? .null)
        }
        return result
    }

    /// Keys whose Swift type is optional, so `nil` is encoded as an absent key.
    private static let optionalKeys: Set<String> = [
        "subtitlesLanguage", "preferredAudioLanguage", "preferredCaptionLanguage",
        "ytDlpServerURL", "poTokenServiceURL",
    ]

    private static func isOptionalKey(_ key: String) -> Bool { optionalKeys.contains(key) }

    private struct FlatPair {
        let name: String
        let key: JSONValue
        let value: JSONValue
    }

    private static func normalise(key: String, _ value: JSONValue) -> JSONValue {
        guard flatPairKeys.contains(key), case .array(let items) = value, items.count % 2 == 0 else { return value }
        var pairs: [FlatPair] = []
        var index = 0
        while index < items.count {
            guard case .string(let name) = items[index] else { return value }
            pairs.append(FlatPair(name: name, key: items[index], value: items[index + 1]))
            index += 2
        }
        pairs.sort { $0.name < $1.name }
        return .array(pairs.flatMap { [$0.key, $0.value] })
    }

    /// The blob for `destination`: one entry for each tracked key that has a stamp. A key with no
    /// stamp was never changed by the user and carries no entry, so a fresh install gives an empty blob.
    public static func blob(
        settings: AppSettings,
        stamps: [String: Int64],
        for destination: SettingsSyncDestination,
        device: String? = nil
    ) -> SettingsBlob {
        let current = values(of: settings)
        var entries: [String: SettingsEntry] = [:]
        for (key, stamp) in stamps where SettingsSyncPolicy.allows(key, in: destination) {
            guard let value = current[key] else { continue }
            entries[key] = SettingsEntry(value: value, stamp: stamp, device: device)
        }
        return SettingsBlob(entries: entries)
    }

    /// Overlays `entries` on `settings`, one key at a time. For each synced or iCloud-only key the
    /// value is accepted only if the tolerant `AppSettings` decoder reads it back to the same JSON;
    /// otherwise that key alone is rejected, so a bad or newer-format value cannot reset a setting
    /// to its default. Unknown and device-local keys are ignored.
    public static func apply(entries: [String: SettingsEntry], to settings: AppSettings) -> SettingsApplyResult {
        var result = SettingsApplyResult(settings: settings, appliedKeys: [], rejectedKeys: [], ignoredKeys: [])
        for key in entries.keys.sorted() {
            guard let entry = entries[key], SettingsSyncPolicy.trackedKeys.contains(key) else {
                result.ignoredKeys.append(key)
                continue
            }
            if let updated = overlay(key: key, value: entry.value, on: result.settings) {
                result.settings = updated
                result.appliedKeys.append(key)
            } else {
                result.rejectedKeys.append(key)
            }
        }
        return result
    }

    private static func overlay(key: String, value: JSONValue, on settings: AppSettings) -> AppSettings? {
        guard case .object(var object)? = try? JSONValue(encoding: settings) else { return nil }
        object[key] = value
        guard let decoded = try? JSONValue.object(object).decoded(as: AppSettings.self) else { return nil }
        let wanted = normalise(key: key, value)
        guard values(of: decoded)[key] == wanted else { return nil }
        return decoded
    }
}
