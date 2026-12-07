import Foundation

/// A selectable row on the Downloads screen. The same video can be listed twice (a failed device
/// download and its NAS copy), so the section is part of the identity.
public enum DownloadRowID: Hashable, Sendable {
    case device(String)
    case nas(String)

    public var videoId: String {
        switch self {
        case .device(let id), .nas(let id): return id
        }
    }
}

/// Which batch actions a multi-selection allows. Only actions that make sense for every selected
/// row are offered, so a selection that mixes device and NAS rows allows none.
public struct DownloadBatchPlan: Sendable, Equatable {
    public enum Row: Sendable, Equatable {
        case device
        case nas(isKept: Bool)
    }

    public enum Action: Sendable, Equatable, CaseIterable {
        case downloadToDevice
        case keep
        case unkeep
        case deleteFromNAS
        case deleteFromDevice
    }

    public let count: Int
    /// `true` when device and NAS rows are selected together.
    public let isMixed: Bool
    /// In display order.
    public let actions: [Action]

    public init(rows: [Row]) {
        count = rows.count
        let deviceCount = rows.filter { $0 == .device }.count
        isMixed = deviceCount > 0 && deviceCount < rows.count
        if rows.isEmpty || isMixed {
            actions = []
        } else if deviceCount > 0 {
            actions = [.deleteFromDevice]
        } else {
            // Keep and Unkeep are left out when they would change nothing.
            var nas: [Action] = [.downloadToDevice]
            if rows.contains(.nas(isKept: false)) { nas.append(.keep) }
            if rows.contains(.nas(isKept: true)) { nas.append(.unkeep) }
            actions = nas + [.deleteFromNAS]
        }
    }
}
