import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("SettingsMerge")
struct SettingsMergeTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var nowMs: Int64 { SettingsChangeTracker.milliseconds(now) }

    private func blob(_ entries: [String: (JSONValue, Int64)], schema: Int = 1) -> SettingsBlob {
        SettingsBlob(schema: schema, entries: entries.mapValues { SettingsEntry(value: $0.0, stamp: $0.1) })
    }

    @Test("Rule 1: a key on one side only wins, and a remote-only key is applied")
    func oneSided() {
        let local = blob(["a": (.number(1), 10)])
        let remote = blob(["b": (.number(2), 20)])
        let result = SettingsMerge.merge(local: local, remote: remote, now: now)
        #expect(Set(result.merged.entries.keys) == ["a", "b"])
        #expect(Set(result.toApplyLocally.keys) == ["b"])
        #expect(result.remoteIsStale)  // remote lacks "a"
    }

    @Test("Rule 2: the higher stamp wins in either direction")
    func newestWins() {
        let older = blob(["a": (.number(1), 10)])
        let newer = blob(["a": (.number(2), 11)])
        let remoteWins = SettingsMerge.merge(local: older, remote: newer, now: now)
        #expect(remoteWins.merged.entries["a"]?.value == .number(2))
        #expect(remoteWins.toApplyLocally["a"]?.value == .number(2))
        #expect(!remoteWins.remoteIsStale)
        let localWins = SettingsMerge.merge(local: newer, remote: older, now: now)
        #expect(localWins.merged.entries["a"]?.value == .number(2))
        #expect(localWins.toApplyLocally.isEmpty)
        #expect(localWins.remoteIsStale)
    }

    @Test("Rule 3: equal stamp and different value picks the higher canonical JSON on both sides")
    func tieBreak() {
        let first = blob(["k": (.string("alpha"), 50)])
        let second = blob(["k": (.string("beta"), 50)])
        let ab = SettingsMerge.merge(local: first, remote: second, now: now)
        let ba = SettingsMerge.merge(local: second, remote: first, now: now)
        #expect(ab.merged == ba.merged)
        #expect(ab.merged.entries["k"]?.value == .string("beta"))
    }

    @Test("Rule 4: equal stamp and value is no change")
    func equalIsNoChange() {
        let first = blob(["k": (.bool(true), 5)])
        let result = SettingsMerge.merge(local: first, remote: first, now: now)
        #expect(result.merged == first)
        #expect(result.toApplyLocally.isEmpty)
        #expect(!result.remoteIsStale)
    }

    @Test("Equal content with different device tags does not apply or push")
    func deviceTagOnly() {
        let first = SettingsBlob(entries: ["k": SettingsEntry(value: .bool(true), stamp: 5, device: "a")])
        let second = SettingsBlob(entries: ["k": SettingsEntry(value: .bool(true), stamp: 5, device: "b")])
        let result = SettingsMerge.merge(local: first, remote: second, now: now)
        #expect(result.toApplyLocally.isEmpty)
        #expect(!result.remoteIsStale)
        #expect(result.merged == SettingsMerge.merge(local: second, remote: first, now: now).merged)
    }

    @Test("Empty on both sides: nothing to do")
    func bothEmpty() {
        let result = SettingsMerge.merge(local: SettingsBlob(), remote: SettingsBlob(), now: now)
        #expect(result.merged.isEmpty && result.toApplyLocally.isEmpty && !result.remoteIsStale)
    }

    @Test("A fresh install's empty local never overwrites a populated remote")
    func emptyLocalDoesNotOverwrite() {
        let remote = blob(["a": (.number(1), 10), "b": (.string("x"), 11)])
        let result = SettingsMerge.merge(local: SettingsBlob(), remote: remote, now: now)
        #expect(result.merged == remote)
        #expect(result.toApplyLocally.count == 2)
        #expect(!result.remoteIsStale)
    }

    @Test("Clock skew: a stamp in the future is clamped to now plus 5 minutes")
    func skewClamped() {
        let future = nowMs + 3_600_000
        let skewed = blob(["a": (.number(1), future)])
        let result = SettingsMerge.merge(local: SettingsBlob(), remote: skewed, now: now)
        #expect(result.merged.entries["a"]?.stamp == nowMs + SettingsMerge.maxFutureSkewMilliseconds)
        #expect(result.remoteIsStale)  // the clamped stamp is written back
        // A stamp within the allowance is kept as is.
        let near = blob(["a": (.number(1), nowMs + 60_000)])
        #expect(SettingsMerge.merge(local: SettingsBlob(), remote: near, now: now).merged == near)
    }

    @Test("Clock skew: once the clamped stamp is written back, a real change made later wins")
    func skewDoesNotPinForever() {
        let skewed = blob(["a": (.number(1), nowMs + 10_000_000)])
        let firstRead = SettingsMerge.merge(local: SettingsBlob(), remote: skewed, now: now).merged
        let later = now.addingTimeInterval(600)
        let fresh = blob(["a": (.number(2), SettingsChangeTracker.milliseconds(later))])
        let result = SettingsMerge.merge(local: fresh, remote: firstRead, now: later)
        #expect(result.merged.entries["a"]?.value == .number(2))
    }

    @Test("Unknown keys and unknown top-level fields are kept")
    func unknownKept() {
        var local = blob(["themeName": (.string("Dark"), 1)])
        local.extras = ["only_local": .bool(true)]
        var remote = blob(["fromTheFuture": (.object(["x": .array([])]), 2)])
        remote.extras = ["flags": .number(3)]
        let result = SettingsMerge.merge(local: local, remote: remote, now: now)
        #expect(result.merged.entries["fromTheFuture"]?.value == .object(["x": .array([])]))
        #expect(result.merged.extras == ["only_local": .bool(true), "flags": .number(3)])
    }

    @Test("Schema versions: the merged schema is the higher one, an older blob still merges")
    func schemas() {
        let old = blob(["a": (.number(1), 1)], schema: 1)
        let new = blob(["a": (.number(2), 2)], schema: 3)
        #expect(SettingsMerge.merge(local: old, remote: new, now: now).merged.schema == 3)
        #expect(SettingsMerge.merge(local: new, remote: old, now: now).merged.schema == 3)
        #expect(SettingsMerge.merge(local: new, remote: old, now: now).remoteIsStale)
    }

    @Test("Malformed entries merge deterministically and yield to a valid entry for the same key")
    func malformed() {
        var first = blob(["a": (.number(1), 1)])
        first.malformedEntries = ["a": .string("junk"), "b": .number(1)]
        var second = SettingsBlob()
        second.malformedEntries = ["b": .number(2)]
        let result = SettingsMerge.merge(local: first, remote: second, now: now)
        #expect(result.merged.malformedEntries == ["b": .number(2)])
        #expect(result.merged == SettingsMerge.merge(local: second, remote: first, now: now).merged)
    }

    @Test("Keys with a stamp beyond the skew allowance are reported as clamped")
    func clampedKeys() {
        let skewed = blob(["a": (.number(1), nowMs + 3_600_000), "b": (.number(2), 5)])
        let result = SettingsMerge.merge(local: SettingsBlob(), remote: skewed, now: now)
        #expect(result.clampedKeys == ["a"])
    }

    // MARK: Properties (seeded, deterministic)

    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var zed = state
            zed = (zed ^ (zed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            zed = (zed ^ (zed >> 27)) &* 0x94D0_49BB_1331_11EB
            return zed ^ (zed >> 31)
        }
    }

    private func randomBlob(_ rng: inout SplitMix64) -> SettingsBlob {
        var entries: [String: SettingsEntry] = [:]
        for key in ["a", "b", "c", "d", "e"] where Bool.random(using: &rng) {
            let values: [JSONValue] = [.number(1), .number(2), .string("x"), .bool(true), .null]
            let value = values.randomElement(using: &rng) ?? .null
            // Few distinct stamps so ties are common; some beyond the skew bound.
            let stamps: [Int64] = [10, 20, 30, nowMs + 9_000_000]
            let stamp = stamps.randomElement(using: &rng) ?? 10
            entries[key] = SettingsEntry(
                value: value, stamp: stamp, device: [Optional("p"), "q", nil].randomElement(using: &rng) ?? nil)
        }
        return SettingsBlob(schema: Int.random(in: 1...3, using: &rng), entries: entries)
    }

    @Test("Commutative, associative and idempotent over 500 random blobs")
    func algebra() {
        var rng = SplitMix64(state: 20_261_205)
        func merged(_ x: SettingsBlob, _ y: SettingsBlob) -> SettingsBlob {
            SettingsMerge.merge(local: x, remote: y, now: now).merged
        }
        for _ in 0..<500 {
            let first = randomBlob(&rng)
            let second = randomBlob(&rng)
            let third = randomBlob(&rng)
            #expect(merged(first, second) == merged(second, first))
            #expect(merged(merged(first, second), third) == merged(first, merged(second, third)))
            #expect(merged(merged(first, second), second) == merged(first, second))
            #expect(merged(merged(first, first), first) == merged(first, first))
        }
    }

    @Test("Merged result of an applied sync is stable: merging again changes nothing")
    func converges() {
        var rng = SplitMix64(state: 7)
        for _ in 0..<200 {
            let mine = randomBlob(&rng)
            let theirs = randomBlob(&rng)
            let once = SettingsMerge.merge(local: mine, remote: theirs, now: now)
            let again = SettingsMerge.merge(local: once.merged, remote: once.merged, now: now)
            #expect(again.merged == once.merged)
            #expect(again.toApplyLocally.isEmpty && !again.remoteIsStale)
        }
    }
}
