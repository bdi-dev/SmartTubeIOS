import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("DownloadsCopy")
struct DownloadsCopyTests {
    @Test("the delete alert says this device and that the NAS copy stays")
    func deleteMessage() {
        #expect(DownloadsCopy.deleteAlertMessage.contains("removed from this device"))
        #expect(DownloadsCopy.deleteAlertMessage.contains("NAS copy stays"))
        #expect(!DownloadsCopy.deleteAlertMessage.contains("re-download"))
    }

    @Test("the storage summary names used and free space, and drops free when unknown")
    func storageSummary() {
        let withFree = DownloadsCopy.storageSummary(usedBytes: 2_000_000_000, freeBytes: 45_000_000_000)
        #expect(withFree.contains("used"))
        #expect(withFree.contains("free"))
        let withoutFree = DownloadsCopy.storageSummary(usedBytes: 2_000_000_000, freeBytes: nil)
        #expect(withoutFree.hasSuffix("used"))
        #expect(!withoutFree.contains("free"))
    }
}
