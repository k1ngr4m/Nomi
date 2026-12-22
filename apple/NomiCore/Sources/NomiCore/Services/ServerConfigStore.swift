import Foundation
import Security

public enum NomiServerDefaults {
    public static let serverURL = "http://49.235.23.27:28471"
}

public struct ServerConnectionConfig: Codable, Sendable, Equatable {
    public var serverURL: String
    public var accessToken: String

    public init(
        serverURL: String = NomiServerDefaults.serverURL,
        accessToken: String = ""
    ) {
        self.serverURL = serverURL
        self.accessToken = accessToken
    }
}

public final class AuthSessionStore: @unchecked Sendable {
    private let service: String
    private let tokenAccount = "nomi.auth.session_token"
    private let userDefaultsKey = "nomi.auth.cached_user"
    private let defaults: UserDefaults

    public init(
        service: String = "com.kingram.nomi.assistant.auth",
        defaults: UserDefaults = .standard
    ) {
        self.service = service
        self.defaults = defaults
    }

    public func loadToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: tokenAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data,
           let token = String(data: data, encoding: .utf8), !token.isEmpty {
            return token
        }
        return nil
    }

    public func saveToken(_ token: String) {
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: tokenAccount,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            _ = SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    public func clearToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: tokenAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }

    public func loadCachedUser() -> NomiUser? {
        guard let data = defaults.data(forKey: userDefaultsKey) else { return nil }
        return try? NomiJSON.makeDecoder().decode(NomiUser.self, from: data)
    }

    public func saveCachedUser(_ user: NomiUser?) {
        guard let user else {
            defaults.removeObject(forKey: userDefaultsKey)
            return
        }
        if let data = try? NomiJSON.makeEncoder().encode(user) {
            defaults.set(data, forKey: userDefaultsKey)
        }
    }

    public func clearAll() {
        clearToken()
        saveCachedUser(nil)
    }
}

public final class ServerConfigStore: @unchecked Sendable {
    private let sessionStore: AuthSessionStore

    public init(sessionStore: AuthSessionStore = AuthSessionStore()) {
        self.sessionStore = sessionStore
    }

    public func load() -> ServerConnectionConfig {
        ServerConnectionConfig(
            serverURL: NomiServerDefaults.serverURL,
            accessToken: sessionStore.loadToken() ?? ""
        )
    }
}
