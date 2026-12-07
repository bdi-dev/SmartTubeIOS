import Testing

@testable import OurTubeIOSCore

@Suite("DownloadBatchPlan")
struct DownloadBatchPlanTests {
    @Test("device rows can only be deleted")
    func deviceOnly() {
        let plan = DownloadBatchPlan(rows: [.device, .device])
        #expect(plan.actions == [.deleteFromDevice])
        #expect(!plan.isMixed)
        #expect(plan.count == 2)
    }

    @Test("NAS rows offer download, keep, unkeep and delete from NAS")
    func nasOnly() {
        let plan = DownloadBatchPlan(rows: [.nas(isKept: false), .nas(isKept: true)])
        #expect(plan.actions == [.downloadToDevice, .keep, .unkeep, .deleteFromNAS])
    }

    @Test("keep or unkeep is left out when it would change nothing")
    func noOpKeep() {
        #expect(
            DownloadBatchPlan(rows: [.nas(isKept: false)]).actions == [.downloadToDevice, .keep, .deleteFromNAS])
        #expect(
            DownloadBatchPlan(rows: [.nas(isKept: true)]).actions == [.downloadToDevice, .unkeep, .deleteFromNAS])
    }

    @Test("a mixed or empty selection allows nothing")
    func mixedAndEmpty() {
        let mixed = DownloadBatchPlan(rows: [.device, .nas(isKept: false)])
        #expect(mixed.actions.isEmpty)
        #expect(mixed.isMixed)
        let empty = DownloadBatchPlan(rows: [])
        #expect(empty.actions.isEmpty)
        #expect(!empty.isMixed)
    }

    @Test("the same video selected in both sections is two rows")
    func rowIdentity() {
        #expect(DownloadRowID.device("a") != DownloadRowID.nas("a"))
        #expect(DownloadRowID.device("a").videoId == DownloadRowID.nas("a").videoId)
    }
}
