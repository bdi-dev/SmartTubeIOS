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
