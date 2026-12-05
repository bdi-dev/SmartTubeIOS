import Foundation

/// Result of merging a local blob with a remote one.
public struct SettingsMergeResult: Equatable, Sendable {
    /// The union, newest change per key.
    public var merged: SettingsBlob
    /// Entries where the remote won and differs from local (apply these to the settings).
    public var toApplyLocally: [String: SettingsEntry]
    /// `merged` differs from the remote copy, so the remote should be updated.
    public var remoteIsStale: Bool
    /// Keys where either side carried a stamp beyond the skew allowance (clamped).
    public var clampedKeys: Set<String>
}

/// Per-key newest-wins merge. Commutative, associative and idempotent on `merged`.
public enum SettingsMerge {
    /// A stamp later than now plus this is treated as clock skew and clamped.
    public static let maxFutureSkewMilliseconds: Int64 = 5 * 60 * 1000

    /// Merges `local` and `remote`. Per key: only one side has it, that wins; otherwise the higher
    /// `t`; on equal `t` the value with the higher canonical JSON; on equal value nothing changes.
    /// Stamps beyond `now` plus 5 minutes are clamped to that bound first. The merged schema is the
    /// higher of the two so a newer blob is never downgraded; unknown keys and fields are kept.
    public static func merge(local: SettingsBlob, remote: SettingsBlob, now: Date = Date()) -> SettingsMergeResult {
        let ceiling = SettingsChangeTracker.milliseconds(now) + maxFutureSkewMilliseconds
        let mine = clamped(local, ceiling: ceiling)
        let theirs = clamped(remote, ceiling: ceiling)

        var entries: [String: SettingsEntry] = [:]
        var apply: [String: SettingsEntry] = [:]
        let clampedKeys = SettingsMerge.keysBeyond(ceiling, local).union(SettingsMerge.keysBeyond(ceiling, remote))
        for key in Set(mine.entries.keys).union(theirs.entries.keys) {
            switch (mine.entries[key], theirs.entries[key]) {
            case (let ours?, nil):
                entries[key] = ours
            case (nil, let other?):
                entries[key] = other
                apply[key] = other
            case (let ours?, let other?):
                let winner = pick(ours, other)
                entries[key] = winner
                if !winner.hasSameContent(as: ours) { apply[key] = winner }
            case (nil, nil):
                break
            }
        }
        let merged = SettingsBlob(
            schema: max(mine.schema, theirs.schema),
            entries: entries,
            extras: mine.extras.merging(theirs.extras) { ours, other in
                ours.canonicalString >= other.canonicalString ? ours : other
            },
            malformedEntries: mine.malformedEntries.merging(theirs.malformedEntries) { ours, other in
                ours.canonicalString >= other.canonicalString ? ours : other
            }.filter { entries[$0.key] == nil })
        return SettingsMergeResult(
            merged: merged,
            toApplyLocally: apply,
            remoteIsStale: !merged.hasSameContent(as: remote) && !(remote.isEmpty && merged.isEmpty),
            clampedKeys: clampedKeys)
    }

    /// Total order: stamp, then canonical value, then device tag (only so the merged bytes are
    /// identical on every device; it never changes the value).
    private static func pick(_ first: SettingsEntry, _ second: SettingsEntry) -> SettingsEntry {
        if first.stamp != second.stamp { return first.stamp > second.stamp ? first : second }
        let (firstText, secondText) = (first.value.canonicalString, second.value.canonicalString)
        if firstText != secondText { return firstText > secondText ? first : second }
        return (first.device ?? "") >= (second.device ?? "") ? first : second
    }

    private static func keysBeyond(_ ceiling: Int64, _ blob: SettingsBlob) -> Set<String> {
        Set(blob.entries.filter { $0.value.stamp > ceiling }.keys)
    }

    /// `blob` with every stamp beyond now plus the skew allowance clamped to it.
    static func clamped(_ blob: SettingsBlob, now: Date) -> SettingsBlob {
        clamped(blob, ceiling: SettingsChangeTracker.milliseconds(now) + maxFutureSkewMilliseconds)
    }

    private static func clamped(_ blob: SettingsBlob, ceiling: Int64) -> SettingsBlob {
        var result = blob
        for (key, entry) in blob.entries where entry.stamp > ceiling {
            result.entries[key]?.stamp = ceiling
        }
        return result
    }
}
