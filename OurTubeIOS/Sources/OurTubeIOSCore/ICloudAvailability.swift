import Foundation

/// Whether this build, on this device, may use the iCloud key-value store.
///
/// An app cannot cheaply read its own entitlements, so the build says so in `Info.plist`:
/// `scripts/free-account.sh on` sets the flag to `false` in the same step that removes the
/// entitlement. A missing flag counts as not entitled.
public enum ICloudAvailability: Equatable, Sendable {
    case available
    /// Built without the iCloud entitlement (free Apple ID, SideStore).
    case notInBuild
    /// Entitled, but nobody is signed in to iCloud.
    case signedOut

    /// The `Info.plist` boolean; `scripts/free-account.sh` writes the same name.
    public static let infoPlistKey = "OurTubeICloudEntitled"

    /// The identity token is only asked for when the build is entitled.
    public init(entitled: Bool, hasIdentityToken: @autoclosure () -> Bool) {
        if !entitled {
            self = .notInBuild
        } else {
            self = hasIdentityToken() ? .available : .signedOut
        }
    }

    public static func isEntitled(infoValue: Any?) -> Bool {
        infoValue as? Bool == true
    }

    public static func isEntitled(bundle: Bundle) -> Bool {
        isEntitled(infoValue: bundle.object(forInfoDictionaryKey: infoPlistKey))
    }

    public static func current(bundle: Bundle = .main) -> ICloudAvailability {
        ICloudAvailability(
            entitled: isEntitled(bundle: bundle),
            hasIdentityToken: FileManager.default.ubiquityIdentityToken != nil)
    }
}

// MARK: - Key-value store seam

/// The calls the app makes on `NSUbiquitousKeyValueStore`, so tests can count them.
package protocol UbiquitousKeyValueStoring: AnyObject {
    func data(forKey key: String) -> Data?
    func set(_ value: Data?, forKey key: String)
    @discardableResult
    func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: UbiquitousKeyValueStoring {}
