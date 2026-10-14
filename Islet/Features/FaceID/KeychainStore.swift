import Foundation
import Security
import LocalAuthentication

/// Thin wrapper around Keychain Services — save/read/delete/exists by account, plus a Touch-ID
/// access-control helper. Adapted from jonnyoo/glance (MIT).
enum KeychainError: LocalizedError {
    case itemNotFound
    case unexpectedData
    case accessControlFailed(String)
    case authenticationFailed
    case osStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .itemNotFound: "Keychain item not found."
        case .unexpectedData: "Keychain item had an unexpected format."
        case .accessControlFailed(let msg): "Couldn't create Keychain access control: \(msg)"
        case .authenticationFailed: "Authentication was cancelled or failed."
        case .osStatus(let status):
            "Keychain error: \(SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)")"
        }
    }
}

enum KeychainStore {
    static let service = "uz.xazratbek.Islet.faceunlock"

    /// Attributes-only existence check — never prompts, even for access-controlled items.
    static func exists(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) != errSecItemNotFound
    }

    /// Pass an `LAContext` to authorize a read of an access-controlled item — the OS shows the prompt during this call.
    static func read(account: String, context: LAContext? = nil) throws -> Data {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if let context { query[kSecUseAuthenticationContext as String] = context }
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { throw KeychainError.unexpectedData }
            return data
        case errSecItemNotFound: throw KeychainError.itemNotFound
        case errSecUserCanceled, errSecAuthFailed: throw KeychainError.authenticationFailed
        default: throw KeychainError.osStatus(status)
        }
    }

    /// Stores an item, updating in place when it already exists (avoids a delete/add race).
    /// The access-control argument applies only when adding a brand-new item.
    static func save(account: String, data: Data, accessControl: SecAccessControl? = nil) throws {
        let itemQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let updateStatus = SecItemUpdate(itemQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        switch updateStatus {
        case errSecSuccess: return
        case errSecItemNotFound: break
        default: throw KeychainError.osStatus(updateStatus)
        }

        var addQuery: [String: Any] = itemQuery
        addQuery[kSecValueData as String] = data
        if let accessControl {
            addQuery[kSecAttrAccessControl as String] = accessControl
        } else {
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecSuccess { return }
        if status == errSecDuplicateItem {
            let retry = SecItemUpdate(itemQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            guard retry == errSecSuccess else { throw KeychainError.osStatus(retry) }
            return
        }
        throw KeychainError.osStatus(status)
    }

    static func delete(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.osStatus(status) }
    }

    /// `.userPresence` requires Touch ID or the device password.
    static func makeUserPresenceAccessControl() throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            kCFAllocatorDefault, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .userPresence, &error
        ) else {
            throw KeychainError.accessControlFailed((error?.takeRetainedValue() as Error?)?.localizedDescription ?? "unknown")
        }
        return access
    }
}
