import Foundation

// MARK: - YtDlpMe

/// The caller's identity on the companion server, from `GET /v1/me`. An older server has no such
/// route (it answers 404), in which case the app simply does not show the "Signed in as" row.
public struct YtDlpMe: Decodable, Sendable, Equatable {
    public enum Role: String, Decodable, Sendable, Equatable {
        case admin
        case user
    }

    public let id: String
    public let name: String
    public let role: Role
    /// Admin-chosen starting settings for this profile (server API 6). Empty when the server has none.
    public let defaults: NASSetupDefaults

    public init(id: String, name: String, role: Role, defaults: NASSetupDefaults = NASSetupDefaults()) {
        self.id = id
        self.name = name
        self.role = role
        self.defaults = defaults
    }

    private enum CodingKeys: String, CodingKey { case id, name, role, defaults }

    public init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(String.self, forKey: .id)
        name = try box.decode(String.self, forKey: .name)
        role = try box.decode(Role.self, forKey: .role)
        defaults = (try? box.decodeIfPresent(NASSetupDefaults.self, forKey: .defaults)) ?? NASSetupDefaults()
    }
}
