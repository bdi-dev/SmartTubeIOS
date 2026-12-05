import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("SettingsBlobCodec")
struct SettingsBlobCodecTests {
    private func sample() -> SettingsBlob {
        SettingsBlob(entries: [
            "playbackSpeed": SettingsEntry(value: .number(1.5), stamp: 1_700_000_000_000, device: "ab12"),
            "themeName": SettingsEntry(value: .string("dark"), stamp: 5),
        ])
    }

    @Test("Blob JSON shape")
    func shape() throws {
        let data = try SettingsBlobCodec.encode(sample())
        #expect(
            String(bytes: data, encoding: .utf8) ?? ""
                == #"{"entries":{"playbackSpeed":{"d":"ab12","t":1700000000000,"v":1.5},"themeName":{"t":5,"v":"dark"}},"schema":1}"#
        )
    }

    @Test("Round trip")
    func roundTrip() throws {
        let blob = sample()
        #expect(try SettingsBlobCodec.decode(SettingsBlobCodec.encode(blob)) == blob)
    }

    @Test("Unknown keys, unknown top-level fields and a newer schema survive decode and re-encode")
    func unknownSurvives() throws {
        let json = #"""
            {"schema":7,"future":{"a":[1,2]},"entries":{"playbackSpeed":{"v":2,"t":9},
            "brandNewSetting":{"v":{"deep":[true,null]},"t":10,"d":"x"}}}
            """#
        let blob = try SettingsBlobCodec.decode(Data(json.utf8))
        #expect(blob.schema == 7)
        #expect(blob.entries["brandNewSetting"]?.value == .object(["deep": .array([.bool(true), .null])]))
        #expect(blob.extras["future"] != nil)
        let again = try SettingsBlobCodec.decode(SettingsBlobCodec.encode(blob))
        #expect(again == blob)
    }

    @Test("Schema below 1, a missing schema or non-JSON is invalid")
    func invalid() {
        for text in [#"{"schema":0,"entries":{}}"#, #"{"entries":{}}"#, "nope", #"{"schema":1,"entries":{"a":{"v":1}}}"#] {
            #expect(throws: SettingsBlobError.invalid) { try SettingsBlobCodec.decode(Data(text.utf8)) }
        }
    }

    private func bigBlob(channels: Int) -> SettingsBlob {
        var names: [String: JSONValue] = [:]
        for index in 0..<channels { names["UC\(index)"] = .string(String(repeating: "n", count: 40)) }
        return SettingsBlob(entries: [
            "playbackSpeed": SettingsEntry(value: .number(1.5), stamp: 1),
            "blockedChannels": SettingsEntry(value: .object(names), stamp: 2),
        ])
    }

    @Test("Over 64 KB: encode throws, decode rejects before parsing")
    func oversize() throws {
        let blob = bigBlob(channels: 2_000)
        #expect {
            try SettingsBlobCodec.encode(blob)
        } throws: { error in
            guard case SettingsBlobError.tooLarge(let bytes) = error else { return false }
            return bytes > SettingsBlob.maxBytes
        }
        let raw = Data(repeating: 0x20, count: SettingsBlob.maxBytes + 1)
        #expect(throws: SettingsBlobError.tooLarge(bytes: raw.count)) { try SettingsBlobCodec.decode(raw) }
    }

    @Test("Upload drops the channel dictionaries when over the cap and keeps the rest")
    func uploadDrops() throws {
        let result = try SettingsBlobCodec.encodeForUpload(bigBlob(channels: 2_000))
        #expect(result.droppedKeys == ["blockedChannels"])
        let decoded = try SettingsBlobCodec.decode(result.data)
        #expect(Set(decoded.entries.keys) == ["playbackSpeed"])
    }

    @Test("Upload still throws when dropping the two keys is not enough")
    func uploadStillTooLarge() {
        var blob = SettingsBlob()
        blob.entries["enabledSections"] = SettingsEntry(
            value: .string(String(repeating: "x", count: SettingsBlob.maxBytes)), stamp: 1)
        #expect(throws: (any Error).self) { try SettingsBlobCodec.encodeForUpload(blob) }
    }

    @Test("A blob at exactly the cap is accepted")
    func atCap() throws {
        var blob = SettingsBlob(entries: ["a": SettingsEntry(value: .string(""), stamp: 1)])
        let base = try SettingsBlobCodec.encode(blob).count
        blob.entries["a"]?.value = .string(String(repeating: "x", count: SettingsBlob.maxBytes - base))
        #expect(try SettingsBlobCodec.encode(blob).count == SettingsBlob.maxBytes)
    }
}
