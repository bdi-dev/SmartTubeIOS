import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("DownloadQuality")
struct DownloadQualityTests {
    @Test("maxHeight per case")
    func maxHeights() {
        #expect(DownloadQuality.auto.maxHeight == nil)
        #expect(DownloadQuality.p1080.maxHeight == 1080)
        #expect(DownloadQuality.p720.maxHeight == 720)
        #expect(DownloadQuality.audioOnly.maxHeight == nil)
    }

    @Test("isAudioOnly only for audioOnly")
    func audioOnly() {
        #expect(DownloadQuality.allCases.filter(\.isAudioOnly) == [.audioOnly])
    }

    @Test("display names")
    func displayNames() {
        #expect(DownloadQuality.allCases.map(\.displayName) == ["Auto", "1080p", "720p", "Audio only"])
    }

    @Test("a menu choice maps to the enqueue options; audio only drops the height cap")
    func options() {
        #expect(DownloadOptions(quality: .auto) == DownloadOptions(audioOnly: false, maxHeight: nil))
        #expect(DownloadOptions(quality: .p1080) == DownloadOptions(audioOnly: false, maxHeight: 1080))
        #expect(DownloadOptions(quality: .p720) == DownloadOptions(audioOnly: false, maxHeight: 720))
        #expect(DownloadOptions(quality: .audioOnly) == DownloadOptions(audioOnly: true, maxHeight: nil))
        #expect(DownloadOptions(quality: .p720, audioOnly: true) == DownloadOptions(audioOnly: true, maxHeight: nil))
    }

    @Test("raw values are stable")
    func rawValues() {
        #expect(DownloadQuality.allCases.map(\.rawValue) == ["auto", "p1080", "p720", "audioOnly"])
    }

    @Test("old settings JSON without the key decodes to auto")
    func missingKeyDefaultsToAuto() throws {
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(decoded.downloadQuality == .auto)
    }

    @Test("settings round trip keeps downloadQuality")
    func roundTrip() throws {
        var settings = AppSettings()
        settings.downloadQuality = .p720
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(decoded.downloadQuality == .p720)
    }

    @Test("unknown stored value falls back to auto")
    func unknownValue() throws {
        let decoded = try JSONDecoder().decode(
            AppSettings.self, from: Data(#"{"downloadQuality":"8k"}"#.utf8))
        #expect(decoded.downloadQuality == .auto)
    }
}
