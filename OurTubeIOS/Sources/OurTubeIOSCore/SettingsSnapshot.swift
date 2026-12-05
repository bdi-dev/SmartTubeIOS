import Foundation

/// Result of applying remote entries to the settings.
/// `@unchecked` only because `AppSettings` (a plain value type of value types) is not declared `Sendable`.
public struct SettingsApplyResult: @unchecked Sendable {
    public var settings: AppSettings
    /// Keys whose remote value was written (or already equal) and whose remote stamp should be stored.
    public var appliedKeys: [String]
    /// Known synced keys whose value was the wrong type, out of range or not a well-formed URL; left untouched.
    public var rejectedKeys: [String]
    /// Unknown keys (newer app version) and device-local keys; left untouched.
    public var ignoredKeys: [String]
    /// Server-address keys (`ytDlpServerURL`, `poTokenServiceURL`) whose remote value would REPLACE a
    /// different existing address. They are paired with a Keychain token, so Core never swaps them
    /// silently: the app layer should ask the user and, if they agree, apply the entry again with
    /// `allowReplacing` containing the key. An address is applied automatically only when the local
    /// value is empty.
    public var pendingConfirmation: [String]
}

/// Extracts a blob from `AppSettings` and applies entries back to it. Pure; no I/O.
public enum SettingsSnapshot {
    /// `AppSettings` encodes an enum-keyed dictionary as a flat `[k1, v1, k2, v2]` array in
    /// dictionary order, which varies between instances. These keys are put in sorted-key order so
    /// equal settings always give equal JSON (the decoder accepts any order).
    private static let flatPairKeys: Set<String> = ["sponsorBlockActions"]

    /// Keys holding a server address.
    static let urlKeys: Set<String> = ["ytDlpServerURL", "poTokenServiceURL"]

    /// Keys whose Swift type is optional, so `nil` is encoded as an absent key. A test fails when an
    /// optional tracked `AppSettings` property is missing here.
    static let optionalKeys: Set<String> = [
        "subtitlesLanguage", "preferredAudioLanguage", "preferredCaptionLanguage",
        "ytDlpServerURL", "poTokenServiceURL",
    ]

    /// Encoder that never throws on NaN or infinity (they become the strings "NaN", "inf", "-inf"),
    /// so one bad number cannot stop every setting from being stamped. Such values fail `isValid`.
    private static func settingsEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "NaN")
        return encoder
    }

    /// The JSON value of every tracked key of `settings`. An optional that is `nil` is `.null`
    /// (the synthesized encoder omits it).
    public static func values(of settings: AppSettings) -> [String: JSONValue] {
        guard let data = try? settingsEncoder().encode(settings),
            case .object(let object)? = try? JSONValue(jsonData: data)
        else { return [:] }
        var result: [String: JSONValue] = [:]
        for key in SettingsSyncPolicy.trackedKeys where object[key] != nil || optionalKeys.contains(key) {
            result[key] = normalise(key: key, object[key] ?? .null)
        }
        return result
    }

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

    // MARK: Validation

    private static let numberRanges: [String: ClosedRange<Double>] = [
        "playbackSpeed": 0.25...2.0, "hideWatchedThreshold": 0...1,
        "sponsorBlockMinSegmentDuration": 0...3600,
    ]
    private static let integerRanges: [String: ClosedRange<Double>] = [
        "seekBackSeconds": 1...600, "seekForwardSeconds": 1...600, "controlsHideTimeout": 1...120,
    ]

    /// Whether `value` is acceptable for `key`: right shape, finite, in range. The decoder check in
    /// `apply` still runs on top of this.
    public static func isValid(key: String, value: JSONValue) -> Bool {
        if let range = numberRanges[key] {
            guard case .number(let number) = value else { return false }
            return number.isFinite && range.contains(number)
        }
        if let range = integerRanges[key] {
            guard case .number(let number) = value else { return false }
            return number.isFinite && number == number.rounded() && range.contains(number)
        }
        if urlKeys.contains(key) {
            switch value {
            case .null: return true
            case .string(let text): return wellFormedURL(text) != nil
            default: return false
            }
        }
        return true
    }

    /// The URL when `text` is a well-formed http or https address with a host; otherwise `nil`.
    static func wellFormedURL(_ text: String) -> URL? {
        guard text == text.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
            let url = URL(string: text), let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty,
            url.user == nil, url.password == nil
        else { return nil }
        return url
    }

    // MARK: Blob

    /// The blob for `destination`: one entry for each tracked key that has a stamp and a valid value.
    /// A key with no stamp was never changed by the user and carries no entry, so a fresh install
    /// gives an empty blob.
    public static func blob(
        settings: AppSettings,
        stamps: [String: Int64],
        for destination: SettingsSyncDestination,
        device: String? = nil
    ) -> SettingsBlob {
        let current = values(of: settings)
        var entries: [String: SettingsEntry] = [:]
        for (key, stamp) in stamps where SettingsSyncPolicy.allows(key, in: destination) {
            guard let value = current[key], isValid(key: key, value: value) else { continue }
            entries[key] = SettingsEntry(value: value, stamp: stamp, device: device)
        }
        return SettingsBlob(entries: entries)
    }

    // MARK: Apply

    /// Overlays `entries` on `settings`, one key at a time. For each synced or iCloud-only key the
    /// value must pass `isValid` and the tolerant `AppSettings` decoder must read it back to the same
    /// JSON; otherwise that key alone is rejected, so a bad or newer-format value cannot reset a
    /// setting to its default. Server addresses that would replace a different existing address are
    /// reported in `pendingConfirmation` unless the key is in `allowReplacing`. Unknown and
    /// device-local keys are ignored.
    public static func apply(
        entries: [String: SettingsEntry],
        to settings: AppSettings,
        allowReplacing: Set<String> = []
    ) -> SettingsApplyResult {
        var result = SettingsApplyResult(
            settings: settings, appliedKeys: [], rejectedKeys: [], ignoredKeys: [], pendingConfirmation: [])
        for key in entries.keys.sorted() {
            guard let entry = entries[key], SettingsSyncPolicy.trackedKeys.contains(key) else {
                result.ignoredKeys.append(key)
                continue
            }
            guard isValid(key: key, value: entry.value) else {
                result.rejectedKeys.append(key)
                continue
            }
            if urlKeys.contains(key), !allowReplacing.contains(key),
                replacesExistingAddress(key: key, value: entry.value, in: result.settings)
            {
                result.pendingConfirmation.append(key)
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

    private static func replacesExistingAddress(key: String, value: JSONValue, in settings: AppSettings) -> Bool {
        guard case .string(let existing)? = values(of: settings)[key], !existing.isEmpty else { return false }
        return value != .string(existing)
    }

    private static func overlay(key: String, value: JSONValue, on settings: AppSettings) -> AppSettings? {
        guard let data = try? settingsEncoder().encode(settings),
            case .object(var object)? = try? JSONValue(jsonData: data)
        else { return nil }
        object[key] = value
        guard let decoded = try? JSONValue.object(object).decoded(as: AppSettings.self) else { return nil }
        let wanted = normalise(key: key, value)
        guard values(of: decoded)[key] == wanted else { return nil }
        return decoded
    }
}
