import Foundation

// Keeping each person's settings to that person: which NAS profile a sync is for, and whose copy
// the iCloud one is.

extension SettingsSyncCoordinator {
    /// The `SettingsBlob` extra naming the NAS profile an iCloud copy belongs to.
    static let ownerTag = "nasProfile"

    /// The NAS side of one sync, bound to one address and token.
    struct NASPass {
        var store: any SettingsRemoteStore
        var fingerprint: String
        var snapshot: SettingsRemoteSnapshot?
    }

    enum NASOutcome {
        /// No NAS part in this sync.
        case none
        case ready(NASPass)
        /// The credentials changed and nobody could say whose they are.
        case unknownProfile
        /// The credentials changed while the server was answering; start over.
        case superseded
    }

    /// Records whose profile this device syncs with from now on. A different person than before drops
    /// the NAS-synced stamps and everything remembered about the old copy.
    public func adopt(_ owner: SettingsOwner) {
        tracker.migrateIfNeeded(settings: host.currentSettings)
        guard let previous = tracker.adopt(owner) else { return }
        claimCloud(for: previous)
        cachedRemote = nil
        remoteUnavailable = false
        clampWritten = []
        pendingEntries = [:]
        pendingConfirmation = []
        declined = []
    }

    /// Learns whose profile the current credentials are without reading or writing any settings. Used
    /// while sync is off, so that a change of person is not missed.
    func recordOwner() async {
        let store = remote.pinned()
        guard remote.isConfigured, let fingerprint = store.credentialFingerprint,
            tracker.owner?.fingerprint != fingerprint,
            let identity = try? await store.identity(), isCurrent(fingerprint)
        else { return }
        adopt(SettingsOwner(identity: identity, fingerprint: fingerprint))
    }

    /// Works out whose NAS profile the current credentials are, then reads that profile's copy.
    func openNAS(fetchRemote: Bool) async -> NASOutcome {
        let store = remote.pinned()
        guard remote.isConfigured, let fingerprint = store.credentialFingerprint else {
            setRemote(.off)
            return .none
        }
        if tracker.owner?.fingerprint != fingerprint {
            setRemote(.syncing)
            do {
                let identity = try await store.identity()
                guard isCurrent(fingerprint) else { return .superseded }
                adopt(SettingsOwner(identity: identity, fingerprint: fingerprint))
            } catch {
                guard isCurrent(fingerprint) else { return .superseded }
                handleRemoteFailure(error)
                return tracker.owner == nil ? .none : .unknownProfile
            }
        }
        guard !remoteUnavailable else {
            setRemote(.unavailable(Self.serverTooOldMessage))
            return .none
        }
        setRemote(.syncing)
        var pass = NASPass(store: store, fingerprint: fingerprint)
        if let cached = cachedRemote, cached.fingerprint == fingerprint, !fetchRemote {
            pass.snapshot = cached.snapshot
        } else {
            do {
                pass.snapshot = try await store.fetch()
            } catch {
                guard isCurrent(fingerprint) else { return .superseded }
                handleRemoteFailure(error)
            }
        }
        return isCurrent(fingerprint) ? .ready(pass) : .superseded
    }

    /// Whether the address and token are still the ones a sync started with.
    func isCurrent(_ fingerprint: String) -> Bool {
        remote.credentialFingerprint == fingerprint
    }

    func requestResync() {
        resyncRequested = true
        resyncNeedsFetch = true
    }

    // MARK: iCloud ownership

    private static func owner(of blob: SettingsBlob) -> String? {
        guard case .string(let identity)? = blob.extras[ownerTag] else { return nil }
        return identity
    }

    /// iCloud follows the Apple ID, not the NAS profile. Its copy is used only while it belongs to the
    /// same profile as this device; a device that knows no profile yet takes the copy's.
    func belongsToAnotherProfile(_ blob: SettingsBlob) -> Bool {
        guard let theirs = Self.owner(of: blob) else { return false }
        if tracker.owner == nil { tracker.adopt(SettingsOwner(identity: theirs, fingerprint: nil)) }
        return theirs != tracker.owner?.identity
    }

    /// Marks an outgoing iCloud copy. Never creates a copy that would otherwise not be written.
    func tagWithOwner(_ blob: inout SettingsBlob, exists: Bool) {
        guard let identity = tracker.owner?.identity, exists || !blob.entries.isEmpty else { return }
        blob.extras[Self.ownerTag] = .string(identity)
    }

    /// An unmarked iCloud copy at the moment of a profile switch is the previous person's.
    private func claimCloud(for previous: String) {
        guard cloud.isAvailable, let data = cloud.read(), var blob = try? SettingsBlobCodec.decode(data),
            !blob.isFromNewerSchema, Self.owner(of: blob) == nil
        else { return }
        blob.extras[Self.ownerTag] = .string(previous)
        if let claimed = try? SettingsBlobCodec.encode(blob) { cloud.write(claimed) }
    }
}
