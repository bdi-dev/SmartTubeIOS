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

    /// The iCloud mark when the previous person was never matched to a profile; matches nobody.
    static let unconfirmedOwnerTag = "unconfirmed"

    /// Records whose profile this device syncs with from now on. A different person than before drops
    /// the NAS-synced stamps and everything remembered about the old copy.
    public func adopt(_ owner: SettingsOwner) {
        tracker.migrateIfNeeded(settings: host.currentSettings)
        guard let dropped = tracker.adopt(owner) else { return }
        if let previous = dropped.previousIdentities {
            claimCloud(for: previous.isEmpty ? [Self.unconfirmedOwnerTag] : previous)
        }
        cachedRemote = nil
        remoteUnavailable = false
        clampWritten = []
        pendingEntries = [:]
        pendingConfirmation = []
        declined = []
    }

    private enum Learned {
        case known
        case failed(Error)
        /// The credentials changed while the server was answering.
        case superseded
    }

    private func needsOwner(_ fingerprint: String) -> Bool {
        tracker.owner?.fingerprint != fingerprint || tracker.hasUnconfirmedCredentials
    }

    /// Asks whose token `store` has. A token nobody could vouch for or refuse is remembered, so that
    /// what is changed meanwhile never counts as the next person's.
    private func learnOwner(_ store: any SettingsRemoteStore, fingerprint: String) async -> Learned {
        func remember() {
            if let digest = store.tokenDigest { tracker.noteUnconfirmed(tokenDigest: digest) }
        }
        do {
            let owner = try await store.owner()
            guard isCurrent(fingerprint) else {
                remember()
                return .superseded
            }
            adopt(owner)
            return .known
        } catch {
            if (error as? SettingsRemoteError) != .rejected { remember() }
            return isCurrent(fingerprint) ? .failed(error) : .superseded
        }
    }

    /// Learns whose profile the current credentials are without reading or writing any settings. Used
    /// while sync is off, so that a change of person is not missed.
    func recordOwner() async {
        let store = remote.pinned()
        guard remote.isConfigured, let fingerprint = store.credentialFingerprint, needsOwner(fingerprint)
        else { return }
        _ = await learnOwner(store, fingerprint: fingerprint)
    }

    /// Works out whose NAS profile the current credentials are, then reads that profile's copy.
    func openNAS(fetchRemote: Bool) async -> NASOutcome {
        let store = remote.pinned()
        guard remote.isConfigured, let fingerprint = store.credentialFingerprint else {
            setRemote(.off)
            return .none
        }
        if needsOwner(fingerprint) {
            setRemote(.syncing)
            switch await learnOwner(store, fingerprint: fingerprint) {
            case .known: break
            case .superseded: return .superseded
            case .failed(let error):
                handleRemoteFailure(error)
                return .unknownProfile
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

    private static func owners(of blob: SettingsBlob) -> [String] {
        guard case .array(let values)? = blob.extras[ownerTag] else { return [] }
        return values.compactMap { if case .string(let identity) = $0 { identity } else { nil } }
    }

    private static func mark(_ blob: inout SettingsBlob, with identities: Set<String>) {
        blob.extras[ownerTag] = .array(identities.sorted().map { .string($0) })
    }

    /// iCloud follows the Apple ID, not the NAS profile. Its copy is used only while it belongs to the
    /// same profile as this device; a device that knows no profile yet takes the copy's.
    func belongsToAnotherProfile(_ blob: SettingsBlob) -> Bool {
        let theirs = Self.owners(of: blob)
        guard !theirs.isEmpty else { return false }
        let nobody = theirs == [Self.unconfirmedOwnerTag]
        if !nobody { tracker.noteCloudOwner(theirs) }
        guard let mine = tracker.owner?.identities else { return nobody }
        return mine.isDisjoint(with: theirs)
    }

    /// Marks an outgoing iCloud copy with this person's addresses, keeping those it already names.
    /// Never creates a copy that would otherwise not be written.
    func tagWithOwner(_ blob: inout SettingsBlob, exists: Bool) {
        guard let mine = tracker.owner?.identities, exists || !blob.entries.isEmpty else { return }
        Self.mark(&blob, with: mine.union(Self.owners(of: blob)))
    }

    /// An unmarked iCloud copy at the moment of a profile switch is the previous person's.
    private func claimCloud(for previous: [String]) {
        guard cloud.isAvailable, let data = cloud.read(), var blob = try? SettingsBlobCodec.decode(data),
            !blob.isFromNewerSchema, Self.owners(of: blob).isEmpty
        else { return }
        Self.mark(&blob, with: Set(previous))
        if let claimed = try? SettingsBlobCodec.encode(blob) { cloud.write(claimed) }
    }

    /// The person chose to give the iCloud copy of another profile to this one: it is replaced with
    /// this device's settings. Nothing of the other copy is read into this profile.
    public func replaceForeignCloudCopy() async {
        guard host.isSyncEnabled, cloudStatus == .unavailable(Self.foreignCloudMessage), let data = cloud.read(),
            let theirs = try? SettingsBlobCodec.decode(data), !theirs.isFromNewerSchema
        else { return }
        var blob = tracker.blob(for: host.currentSettings, destination: .iCloud)
        // A device that knows no profile leaves the copy unmarked, like any it writes.
        if let mine = tracker.owner?.identities { Self.mark(&blob, with: mine) }
        guard let replacement = try? SettingsBlobCodec.encode(blob) else { return }
        cloud.write(replacement)
        await syncNow()
    }
}
