import Foundation

public struct ServerConnectionConfig: Codable, Sendable, Equatable {
    public var serverURL: String
    public var accessToken: String

    public init(
        serverURL: String = "http://127.0.0.1:8000",
        accessToken: String = "nomi-dev-token"
    ) {
        self.serverURL = serverURL
        self.accessToken = accessToken
    }
}

public final class ServerConfigStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "nomi.server.connection.config"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> ServerConnectionConfig {
        guard let data = defaults.data(forKey: key),
              let config = try? JSONDecoder().decode(ServerConnectionConfig.self, from: data) else {
            return ServerConnectionConfig()
        }
        return config
    }

    public func save(_ config: ServerConnectionConfig) {
        if let data = try? JSONEncoder().encode(config) {
            defaults.set(data, forKey: key)
        }
    }
}
