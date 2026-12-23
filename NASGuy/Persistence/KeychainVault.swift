import Foundation
import os
import Security

/// Kinds of secret stored per NAS profile.
enum VaultItem: String, Sendable, CaseIterable {
    case password
    case deviceToken
    case certificatePin

    func account(for profileID: UUID) -> String { "\(rawValue).\(profileID.uuidString)" }

    var label: String {
        switch self {
        case .password: "NAS Guy password"
        case .deviceToken: "NAS Guy trusted-device token"
        case .certificatePin: "NAS Guy certificate pin"
        }
    }
}

/// All secret storage goes through this interface; nothing else in the app
/// touches the Keychain.
protocol SecretVault: Sendable {
    func read(_ item: VaultItem, profileID: UUID) throws -> Data?
    func write(_ data: Data, item: VaultItem, profileID: UUID) throws
    func delete(_ item: VaultItem, profileID: UUID) throws
}

extension SecretVault {
    func string(_ item: VaultItem, profileID: UUID) -> String? {
        (try? read(item, profileID: profileID)).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self) }
    }

    func setString(_ value: String?, item: VaultItem, profileID: UUID) throws {
        if let value, !value.isEmpty {
            try write(Data(value.utf8), item: item, profileID: profileID)
        } else {
            try delete(item, profileID: profileID)
        }
    }

    /// Removes every secret for a profile (used when the NAS is removed).
    func deleteAll(profileID: UUID) {
        for item in VaultItem.allCases { try? delete(item, profileID: profileID) }
    }

    func contains(_ item: VaultItem, profileID: UUID) -> Bool {
        ((try? read(item, profileID: profileID)) ?? nil) != nil
    }
}

enum VaultError: Error, Equatable {
    case keychain(OSStatus)
}

/// Keychain-backed vault using generic-password items.
///
/// Items use `kSecAttrAccessibleWhenUnlocked` (appropriate for a user-launched
/// desktop client) and are not synchronized to iCloud. The data-protection
/// keychain is preferred; locally signed builds without a keychain access
/// group fall back to the login keychain.
struct KeychainVault: SecretVault {
    let service: String

    init(service: String = "com.macloving.nasguy") {
        self.service = service
    }

    private static let useDataProtection = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    private func baseQuery(_ item: VaultItem, profileID: UUID, dataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: item.account(for: profileID),
            kSecAttrSynchronizable as String: false,
        ]
        if dataProtection { query[kSecUseDataProtectionKeychain as String] = true }
        return query
    }

    /// Determines once whether the data-protection keychain accepts items
    /// from this build. Only a real write answers that: an app without a
    /// keychain-access entitlement (a locally signed build) can *search*
    /// the data-protection keychain but every add fails with
    /// `errSecMissingEntitlement`, which silently lost every saved password.
    private func dataProtectionAvailable() -> Bool {
        if let cached = KeychainVault.useDataProtection.withLock({ $0 }) { return cached }
        let probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service + ".probe",
            kSecAttrAccount as String: "write-check",
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true,
        ]
        SecItemDelete(probe as CFDictionary)
        var add = probe
        add[kSecValueData as String] = Data()
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let status = SecItemAdd(add as CFDictionary, nil)
        SecItemDelete(probe as CFDictionary)
        let available = status == errSecSuccess || status == errSecDuplicateItem
        if !available {
            Log.persistence.notice("Data-protection keychain unavailable (\(status, privacy: .public)); using the login keychain")
        }
        KeychainVault.useDataProtection.withLock { $0 = available }
        return available
    }

    func read(_ item: VaultItem, profileID: UUID) throws -> Data? {
        var query = baseQuery(item, profileID: profileID, dataProtection: dataProtectionAvailable())
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default:
            Log.persistence.error("Keychain read failed: \(status, privacy: .public)")
            throw VaultError.keychain(status)
        }
    }

    func write(_ data: Data, item: VaultItem, profileID: UUID) throws {
        let dataProtection = dataProtectionAvailable()
        let query = baseQuery(item, profileID: profileID, dataProtection: dataProtection)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked,
            kSecAttrLabel as String: item.label,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            attributes.forEach { insert[$0.key] = $0.value }
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            Log.persistence.error("Keychain write failed: \(status, privacy: .public)")
            throw VaultError.keychain(status)
        }
    }

    func delete(_ item: VaultItem, profileID: UUID) throws {
        let status = SecItemDelete(baseQuery(item, profileID: profileID, dataProtection: dataProtectionAvailable()) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw VaultError.keychain(status)
        }
    }
}

/// Process-memory vault used by tests and fixture mode so they never touch
/// the user's Keychain.
final class InMemoryVault: SecretVault, @unchecked Sendable {
    // Invariant: `storage` is only accessed while holding `lock`.
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    init() {}

    func read(_ item: VaultItem, profileID: UUID) throws -> Data? {
        lock.withLock { storage[item.account(for: profileID)] }
    }

    func write(_ data: Data, item: VaultItem, profileID: UUID) throws {
        lock.withLock { storage[item.account(for: profileID)] = data }
    }

    func delete(_ item: VaultItem, profileID: UUID) throws {
        _ = lock.withLock { storage.removeValue(forKey: item.account(for: profileID)) }
    }

    var itemCount: Int { lock.withLock { storage.count } }
}
