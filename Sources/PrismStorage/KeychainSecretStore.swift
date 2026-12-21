import Foundation
import PrismCore
import Security

public struct KeychainError: Error, Sendable, CustomStringConvertible {
    public let status: OSStatus

    public init(status: OSStatus) {
        self.status = status
    }

    public var description: String {
        if let message = SecCopyErrorMessageString(status, nil) as String? {
            return "Keychain error \(status): \(message)"
        }
        return "Keychain error \(status)"
    }
}

/// The only place the local controller secret is stored. The secret never goes
/// through UserDefaults, JSON, diagnostics or logs.
public struct KeychainSecretStore: KeychainSecretStoreProtocol, Sendable {
    public static let service = "com.jqbuilds.Prism.controller"

    public init() {}

    public func readSecret(for account: String) async throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw KeychainError(status: status)
        }
        return data
    }

    public func storeSecret(_ secret: Data, for account: String) async throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: secret,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = secret
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError(status: addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw KeychainError(status: updateStatus)
        }
    }

    public func deleteSecret(for account: String) async throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }
}

/// Test double used by unit tests and previews. It never touches the real
/// Keychain, so tests remain hermetic.
public actor InMemoryKeychainSecretStore: KeychainSecretStoreProtocol {
    private var secrets: [String: Data] = [:]

    public init() {}

    public func readSecret(for account: String) async throws -> Data? {
        secrets[account]
    }

    public func storeSecret(_ secret: Data, for account: String) async throws {
        secrets[account] = secret
    }

    public func deleteSecret(for account: String) async throws {
        secrets[account] = nil
    }
}
