import Foundation
import Security
#if canImport(UIKit)
import UIKit
#endif
#if canImport(Darwin)
import Darwin
#endif

public struct DeviceProfile: Sendable, Equatable {
    public let deviceID: String
    public let deviceName: String
    public let deviceType: ConnectedDeviceType
    public let modelName: String
    public let osName: String
    public let osVersion: String

    public init(
        deviceID: String,
        deviceName: String,
        deviceType: ConnectedDeviceType,
        modelName: String,
        osName: String,
        osVersion: String
    ) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.deviceType = deviceType
        self.modelName = modelName
        self.osName = osName
        self.osVersion = osVersion
    }
}

public final class DeviceIdentityStore: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedProfile: DeviceProfile?
    private let service: String
    private let account = "nomi.device.stable_id"
    private let defaultsKey = "nomi.device.stable_id"
    private let uploadPrefix = "nomi.device.last_upload."
    private let sharingPrefix = "nomi.device.sharing_enabled."
    private let integrationPrefix = "nomi.device.integration_enabled."
    private let defaults: UserDefaults

    public init(
        service: String = "com.kingram.nomi.assistant.device",
        defaults: UserDefaults = .standard
    ) {
        self.service = service
        self.defaults = defaults
    }

    public func loadOrCreateDeviceID() -> String {
        if let cached = defaults.string(forKey: defaultsKey), !cached.isEmpty {
            return cached
        }
        if let keychainID = readKeychainID(), !keychainID.isEmpty {
            defaults.set(keychainID, forKey: defaultsKey)
            return keychainID
        }
        let fresh: String
        #if os(iOS)
        fresh = "ios-\(UUID().uuidString.lowercased())"
        #else
        fresh = "mac-\(UUID().uuidString.lowercased())"
        #endif
        defaults.set(fresh, forKey: defaultsKey)
        saveKeychainID(fresh)
        return fresh
    }

    public func recordUpload(for key: DevicePermissionKey, at date: Date = Date()) {
        defaults.set(date.timeIntervalSince1970, forKey: uploadPrefix + key.rawValue)
    }

    public func lastUploadDate(for key: DevicePermissionKey) -> Date? {
        let ts = defaults.double(forKey: uploadPrefix + key.rawValue)
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }

    public func clearUploadTimestamps() {
        for key in DevicePermissionKey.allCases {
            defaults.removeObject(forKey: uploadPrefix + key.rawValue)
        }
    }

    public func setLocalSharingEnabled(_ enabled: Bool, for key: DevicePermissionKey) {
        defaults.set(enabled, forKey: sharingPrefix + key.rawValue)
    }

    public func isLocalSharingEnabled(_ key: DevicePermissionKey) -> Bool {
        let storageKey = sharingPrefix + key.rawValue
        guard defaults.object(forKey: storageKey) != nil else { return true }
        return defaults.bool(forKey: storageKey)
    }

    public func setIntegrationEnabled(_ enabled: Bool, for key: DevicePermissionKey) {
        defaults.set(enabled, forKey: integrationPrefix + key.rawValue)
    }

    public func isIntegrationEnabled(_ key: DevicePermissionKey) -> Bool {
        let storageKey = integrationPrefix + key.rawValue
        guard defaults.object(forKey: storageKey) != nil else {
            switch key {
            case .appleHealth, .photos:
                return false
            case .location, .calendar, .reminders:
                return true
            }
        }
        return defaults.bool(forKey: storageKey)
    }

    public func clearCachedSyncPreferences() {
        for key in DevicePermissionKey.allCases {
            defaults.removeObject(forKey: sharingPrefix + key.rawValue)
            defaults.removeObject(forKey: integrationPrefix + key.rawValue)
        }
    }

    @MainActor
    public func currentProfile() -> DeviceProfile {
        lock.lock()
        if let existing = cachedProfile {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let id = loadOrCreateDeviceID()
        let profile: DeviceProfile
        #if os(iOS)
        let model = Self.friendlyIOSModelName()
        let rawName = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let genericNames: Set<String> = ["iPhone", "iPhone Simulator", ""]
        let name = genericNames.contains(rawName) ? model : rawName
        profile = DeviceProfile(
            deviceID: id,
            deviceName: name,
            deviceType: .iphone,
            modelName: model,
            osName: "iOS",
            osVersion: UIDevice.current.systemVersion
        )
        #else
        let model = Self.friendlyMacModelName()
        let rawHost = ProcessInfo.processInfo.hostName
            .replacingOccurrences(of: ".local", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = rawHost.isEmpty ? model : rawHost
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let versionStr = v.patchVersion > 0
            ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
            : "\(v.majorVersion).\(v.minorVersion)"
        profile = DeviceProfile(
            deviceID: id,
            deviceName: name,
            deviceType: .mac,
            modelName: model,
            osName: "macOS",
            osVersion: versionStr
        )
        #endif

        lock.lock()
        cachedProfile = profile
        lock.unlock()
        return profile
    }

    // MARK: - Keychain

    private func readKeychainID() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data,
           let value = String(data: data, encoding: .utf8), !value.isEmpty {
            return value
        }
        return nil
    }

    private func saveKeychainID(_ value: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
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

    // MARK: - Hardware Model Names

    private static func sysctlString(_ name: String) -> String? {
        #if canImport(Darwin)
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
        #else
        return nil
        #endif
    }

    #if os(iOS)
    private static func rawIOSMachineIdentifier() -> String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !sim.isEmpty {
            return sim
        }
        var systemInfo = utsname()
        uname(&systemInfo)
        let bytes = withUnsafeBytes(of: &systemInfo.machine) { raw in
            raw.prefix { $0 != 0 }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func friendlyIOSModelName() -> String {
        let id = rawIOSMachineIdentifier()
        let map: [String: String] = [
            "iPhone13,1": "iPhone 12 mini",
            "iPhone13,2": "iPhone 12",
            "iPhone13,3": "iPhone 12 Pro",
            "iPhone13,4": "iPhone 12 Pro Max",
            "iPhone14,2": "iPhone 13 Pro",
            "iPhone14,3": "iPhone 13 Pro Max",
            "iPhone14,4": "iPhone 13 mini",
            "iPhone14,5": "iPhone 13",
            "iPhone14,6": "iPhone SE",
            "iPhone14,7": "iPhone 14",
            "iPhone14,8": "iPhone 14 Plus",
            "iPhone15,2": "iPhone 14 Pro",
            "iPhone15,3": "iPhone 14 Pro Max",
            "iPhone15,4": "iPhone 15",
            "iPhone15,5": "iPhone 15 Plus",
            "iPhone16,1": "iPhone 15 Pro",
            "iPhone16,2": "iPhone 15 Pro Max",
            "iPhone17,1": "iPhone 16 Pro",
            "iPhone17,2": "iPhone 16 Pro Max",
            "iPhone17,3": "iPhone 16",
            "iPhone17,4": "iPhone 16 Plus",
            "iPhone17,5": "iPhone 16e",
            "iPhone18,1": "iPhone 17 Pro",
            "iPhone18,2": "iPhone 17 Pro Max",
            "iPhone18,3": "iPhone 17",
            "iPhone18,4": "iPhone 17 Air",
        ]
        if let mapped = map[id] {
            return mapped
        }
        if id.hasPrefix("iPhone") {
            return "iPhone"
        }
        return "iPhone"
    }
    #else
    private static func friendlyMacModelName() -> String {
        let raw = sysctlString("hw.model") ?? ""
        let lower = raw.lowercased()
        if lower.hasPrefix("macbookpro") { return "MacBook Pro" }
        if lower.hasPrefix("macbookair") { return "MacBook Air" }
        if lower.hasPrefix("macbook") { return "MacBook" }
        if lower.hasPrefix("macmini") { return "Mac mini" }
        if lower.hasPrefix("macstudio") { return "Mac Studio" }
        if lower.hasPrefix("imac") { return "iMac" }
        if lower.hasPrefix("macpro") { return "Mac Pro" }
        // Apple Silicon Mac14,x / Mac15,x / Mac16,x fallback
        if lower.hasPrefix("mac") { return "MacBook" }
        return "Mac"
    }
    #endif
}
