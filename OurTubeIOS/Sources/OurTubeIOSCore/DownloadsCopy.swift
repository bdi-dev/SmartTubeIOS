import Foundation

/// User-facing wording for the Downloads screen that tests pin down.
public enum DownloadsCopy {
    public static let deleteAlertTitle = "Delete Download"

    /// Shown before a device download is deleted. It says the NAS copy is untouched, because the
    /// same video can be in both places.
    public static let deleteAlertMessage =
        "This video will be removed from this device. If it is also on your NAS, the NAS copy stays."

    /// "2.6 GB used · 45 GB free", or just the used part when free space is unknown.
    public static func storageSummary(usedBytes: Int64, freeBytes: Int64?) -> String {
        guard let freeBytes else { return "\(formatByteCount(usedBytes)) used" }
        return "\(formatByteCount(usedBytes)) used · \(formatByteCount(freeBytes)) free"
    }
}
