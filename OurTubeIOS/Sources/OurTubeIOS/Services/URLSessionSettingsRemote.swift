import Foundation
import OurTubeIOSCore
import os

private let remoteLog = Logger(subsystem: appSubsystem, category: "SettingsRemote")

/// The one `URLSession` call the settings client makes, so tests can answer it without a network.
public protocol SettingsHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSession: SettingsHTTPTransport {
    public func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await data(for: request)
    }
}

/// Settings sync against the NAS `/v1/settings` route (API 7). Never logs blobs or tokens.
public struct URLSessionSettingsRemote: SettingsRemoteStore {
    private let config: @Sendable () -> YtDlpServerConfig
    private let transport: any SettingsHTTPTransport

    /// `config` is read on every call, so a changed URL or token takes effect without a new store.
    public init(
        config: @escaping @Sendable () -> YtDlpServerConfig,
        transport: any SettingsHTTPTransport = URLSession.shared
    ) {
        self.config = config
        self.transport = transport
    }

    public var isConfigured: Bool { config().isConfigured }

    public var credentialFingerprint: String? {
        let current = config()
        guard let url = current.baseURL, let token = current.token, !token.isEmpty else { return nil }
        return SettingsOwner.fingerprint(url: url, token: token)
    }

    public var tokenDigest: String? {
        guard let token = config().token, !token.isEmpty else { return nil }
        return SettingsOwner.tokenDigest(token)
    }

    public func pinned() -> any SettingsRemoteStore {
        let current = config()
        return URLSessionSettingsRemote(config: { current }, transport: transport)
    }

    private struct MeReply: Decodable {
        var id: String
        var name: String
    }

    private struct HealthReply: Decodable {
        var ok: Bool
        var apiVersion: Int
    }

    /// The first server API with `/v1/me`.
    private static let profilesAPIVersion = 4

    /// `GET /v1/me`. Only an OurTube server older than that route is told apart by the token instead;
    /// every other failure is an error, so that being offline, or something else answering at the
    /// address, never looks like a different person.
    public func owner() async throws -> SettingsOwner {
        let current = config()
        guard let url = current.baseURL, let token = current.token, !token.isEmpty else {
            throw SettingsRemoteError.failed("The NAS is not set up")
        }
        let (data, status) = try await perform(path: "v1/me", method: "GET", body: nil)
        switch status {
        case 200..<300:
            guard let reply = try? JSONDecoder().decode(MeReply.self, from: data), !reply.id.isEmpty else {
                throw Self.badReply
            }
            return SettingsOwner(url: url, token: token, profileID: reply.id)
        case 404:
            let (health, healthStatus) = try await perform(path: "v1/health", method: "GET", body: nil)
            guard (200..<300).contains(healthStatus),
                let reply = try? JSONDecoder().decode(HealthReply.self, from: health), reply.ok,
                reply.apiVersion < Self.profilesAPIVersion
            else { throw Self.badReply }
            return SettingsOwner(url: url, token: token, profileID: nil)
        default:
            throw Self.error(for: status)
        }
    }

    private struct GetReply: Decodable {
        var revision: Int
        var blob: JSONValue?
    }

    private struct PutReply: Decodable {
        var revision: Int
    }

    private struct ConflictReply: Decodable {
        var error: String?
        var revision: Int
        var blob: JSONValue?
    }

    public func fetch() async throws -> SettingsRemoteSnapshot {
        let (data, status) = try await perform(method: "GET", body: nil)
        switch status {
        case 200..<300:
            guard let reply = try? JSONDecoder().decode(GetReply.self, from: data) else { throw Self.badReply }
            return SettingsRemoteSnapshot(revision: reply.revision, blob: try Self.decodeBlob(reply.blob))
        default:
            throw Self.error(for: status)
        }
    }

    public func put(baseRevision: Int, blob: SettingsBlob) async throws -> Int {
        let encoded: SettingsEncodedBlob
        do { encoded = try SettingsBlobCodec.encodeForUpload(blob) } catch {
            throw SettingsRemoteError.failed("The settings are too large to sync")
        }
        var body = Data("{\"baseRevision\":\(baseRevision),\"blob\":".utf8)
        body.append(encoded.data)
        body.append(Data("}".utf8))
        let (data, status) = try await perform(method: "PUT", body: body)
        switch status {
        case 200..<300:
            guard let reply = try? JSONDecoder().decode(PutReply.self, from: data) else { throw Self.badReply }
            return reply.revision
        case 409:
            guard let reply = try? JSONDecoder().decode(ConflictReply.self, from: data) else { throw Self.badReply }
            throw SettingsRemoteError.conflict(
                SettingsRemoteSnapshot(revision: reply.revision, blob: try Self.decodeBlob(reply.blob)))
        case 413:
            throw SettingsRemoteError.failed("The NAS says the settings are too large")
        default:
            throw Self.error(for: status)
        }
    }

    public func reset() async throws {
        let (_, status) = try await perform(method: "DELETE", body: nil)
        guard (200..<300).contains(status) else { throw Self.error(for: status) }
    }

    private static let badReply = SettingsRemoteError.failed("The NAS sent an unexpected reply")

    private static func error(for status: Int) -> SettingsRemoteError {
        switch status {
        case 401, 403: return .rejected
        case 404: return .serverTooOld
        default: return .failed("The NAS returned HTTP \(status)")
        }
    }

    /// `nil` blob means nothing is stored. A blob this app cannot parse is `.unreadable`.
    private static func decodeBlob(_ value: JSONValue?) throws -> SettingsBlob? {
        guard let value, value != .null else { return nil }
        guard let data = try? JSONEncoder().encode(value), let blob = try? SettingsBlobCodec.decode(data) else {
            remoteLog.error("NAS settings blob could not be read")
            throw SettingsRemoteError.unreadable
        }
        return blob
    }

    private func perform(path: String = "v1/settings", method: String, body: Data?) async throws -> (Data, Int) {
        let current = config()
        guard let baseURL = current.baseURL, let token = current.token, !token.isEmpty else {
            throw SettingsRemoteError.failed("The NAS is not set up")
        }
        // Reuses the yt-dlp client's URL and bearer-header construction.
        let client = URLSessionYtDlpServerClient(baseURL: baseURL, token: token)
        var request: URLRequest
        do { request = try client.request(path, method: method) } catch {
            throw SettingsRemoteError.failed("The NAS address is not valid")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, response) = try await transport.send(request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw SettingsRemoteError.failed("Could not reach the NAS: \(error.localizedDescription)")
        }
    }
}
