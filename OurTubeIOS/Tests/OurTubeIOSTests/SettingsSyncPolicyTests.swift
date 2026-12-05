import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("SettingsSyncPolicy")
struct SettingsSyncPolicyTests {
    /// Stored property names of `AppSettings`, which are also its JSON keys (`CodingKeys` match).
    private var settingsLabels: Set<String> {
        Set(Mirror(reflecting: AppSettings()).children.compactMap(\.label))
    }

    @Test("Every AppSettings property has a sync class (adding a setting without one fails here)")
    func exhaustive() {
        let unclassified = settingsLabels.filter { SettingsSyncPolicy.classification(of: $0) == nil }
        #expect(unclassified.isEmpty, "Classify in SettingsSyncPolicy: \(unclassified.sorted())")
    }

    @Test("The policy names no property AppSettings lacks (downloadQuality arrives with downloads D1)")
    func noStaleKeys() {
        let stale = SettingsSyncPolicy.allKnownKeys.subtracting(settingsLabels).subtracting(["downloadQuality"])
        #expect(stale.isEmpty, "Policy keys missing from AppSettings: \(stale.sorted())")
    }

    @Test("Classes are disjoint")
    func disjoint() {
        let all = [
            SettingsSyncPolicy.syncedKeys, SettingsSyncPolicy.iCloudOnlyKeys,
            SettingsSyncPolicy.deviceLocalKeys, SettingsSyncPolicy.metadataKeys,
        ]
        #expect(all.reduce(0) { $0 + $1.count } == SettingsSyncPolicy.allKnownKeys.count)
    }

    @Test("The plan's table: counts and spot checks")
    func table() {
        #expect(SettingsSyncPolicy.syncedKeys.count == 44)
        #expect(SettingsSyncPolicy.iCloudOnlyKeys == ["ytDlpServerURL", "poTokenServiceURL"])
        #expect(SettingsSyncPolicy.deviceLocalKeys.count == 11)
        #expect(SettingsSyncPolicy.classification(of: "themeName") == .synced)
        #expect(SettingsSyncPolicy.classification(of: "ytDlpServerURL") == .iCloudOnly)
        #expect(SettingsSyncPolicy.classification(of: "settingsPINHash") == .deviceLocal)
        #expect(SettingsSyncPolicy.classification(of: "settingsVersion") == .metadata)
        #expect(SettingsSyncPolicy.classification(of: "fromTheFuture") == nil)
    }

    @Test("Secrets and local-only keys are never allowed in either destination")
    func secrets() {
        for key in ["settingsPINHash", "disableLiquidGlass", "iCloudSyncEnabled", "settingsVersion"] {
            #expect(!SettingsSyncPolicy.allows(key, in: .iCloud))
            #expect(!SettingsSyncPolicy.allows(key, in: .nas))
        }
        #expect(SettingsSyncPolicy.allows("ytDlpServerURL", in: .iCloud))
        #expect(!SettingsSyncPolicy.allows("ytDlpServerURL", in: .nas))
        #expect(SettingsSyncPolicy.allows("fromTheFuture", in: .nas))
    }

    @Test("Projection filters entries and keeps unknown keys and extras")
    func projection() {
        let entry = SettingsEntry(value: .bool(true), stamp: 1)
        let blob = SettingsBlob(
            entries: ["themeName": entry, "ytDlpServerURL": entry, "settingsPINHash": entry, "new": entry],
            extras: ["x": .null])
        let nas = SettingsSyncPolicy.projection(of: blob, for: .nas)
        #expect(Set(nas.entries.keys) == ["themeName", "new"])
        #expect(nas.extras == ["x": .null])
        #expect(
            Set(SettingsSyncPolicy.projection(of: blob, for: .iCloud).entries.keys) == [
                "themeName", "ytDlpServerURL", "new",
            ])
    }

    @Test("No synced or iCloud key is named like a secret")
    func noSecretNames() {
        let pattern = /pin|token|secret|password|path|credential/.ignoresCase()
        // poTokenServiceURL is the address of the PoToken service (iCloud only), not a token.
        let offenders = SettingsSyncPolicy.trackedKeys.subtracting(["poTokenServiceURL"])
            .filter { $0.firstMatch(of: pattern) != nil }
        #expect(offenders.isEmpty, "Secret-looking synced keys: \(offenders.sorted())")
    }
}
