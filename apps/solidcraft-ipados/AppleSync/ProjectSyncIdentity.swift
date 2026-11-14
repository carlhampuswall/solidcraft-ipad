import Foundation
import Security
import CryptoKit

/// Device identity and the explicitly exchanged pairing secret. The secret is
/// never placed in preferences, Bonjour metadata, logs or iCloud archives.
enum ProjectSyncIdentity {
    enum Failure: Error {
        case invalidPairingCode
        case invalidStoredKey
        case keychain(OSStatus)
    }

    private static let service = "com.solidcraft.project-sync"
    private static let account = "pairing-key-v1"
    private static let devicePreference = "SolidCraft.projectSync.deviceID"

    static func loadOrCreateDeviceID(defaults: UserDefaults) -> UUID {
        if let text = defaults.string(forKey: devicePreference), let id = UUID(uuidString: text) { return id }
        let id = UUID()
        defaults.set(id.uuidString, forKey: devicePreference)
        return id
    }

    /// Stable device-only agreement identity. Public records may be copied to
    /// iCloud; this raw private key must remain in the local Keychain.
    static func cloudPrivateKey(deviceID: UUID) throws -> Data {
        var request = query
        request[kSecAttrAccount as String] = "cloud-agreement-v1-" + deviceID.uuidString
        var lookup = request
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecSuccess {
            guard let data = result as? Data, data.count == 32 else { throw Failure.invalidStoredKey }
            _ = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)
            return data
        }
        guard status == errSecItemNotFound else { throw Failure.keychain(status) }
        let key = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
        request[kSecValueData as String] = key
        #if os(iOS)
        request[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        let added = SecItemAdd(request as CFDictionary, nil)
        if added == errSecDuplicateItem {
            // Concurrent setup must converge on the identity already persisted.
            var existing: CFTypeRef?
            let found = SecItemCopyMatching(lookup as CFDictionary, &existing)
            guard found == errSecSuccess else { throw Failure.keychain(found) }
            guard let data = existing as? Data, data.count == 32 else { throw Failure.invalidStoredKey }
            _ = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)
            return data
        }
        guard added == errSecSuccess else { throw Failure.keychain(added) }
        return key
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    static func pairingKey() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let data = result as? Data, data.count == 32 else { throw Failure.invalidStoredKey }
        return data
    }

    static func pairingCode() throws -> String? {
        try pairingKey().map(hex)
    }

    /// A random 256-bit bearer secret, exchanged explicitly with another device.
    /// Generate a new code only after stopping any existing sync connection.
    static func generatePairingCode() throws -> String {
        var data = Data(count: 32)
        let status = data.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let address = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, address)
        }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        try save(data)
        return hex(data)
    }

    @discardableResult
    static func usePairingCode(_ code: String) throws -> Data {
        let data = try decodePairingCode(code)
        try save(data)
        return data
    }

    /// Pure validation is separate so malformed clipboard input can be tested
    /// without creating or replacing a person's Keychain entry.
    static func decodePairingCode(_ code: String) throws -> Data {
        let bytes = Array(code.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard bytes.count == 64 else { throw Failure.invalidPairingCode }
        var data = Data()
        data.reserveCapacity(32)
        var high: UInt8?
        for byte in bytes {
            let nibble: UInt8
            switch byte {
            case 48...57: nibble = byte - 48
            case 65...70: nibble = byte - 65 + 10
            case 97...102: nibble = byte - 97 + 10
            default: throw Failure.invalidPairingCode
            }
            if let previous = high {
                data.append(previous * 16 + nibble)
                high = nil
            } else { high = nibble }
        }
        guard data.count == 32, high == nil else { throw Failure.invalidPairingCode }
        return data
    }

    static func deletePairingKey() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
    }

    private static func save(_ data: Data) throws {
        guard data.count == 32 else { throw Failure.invalidPairingCode }
        let changes: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            #if os(iOS)
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            #endif
            status = SecItemAdd(attributes as CFDictionary, nil)
            // Another host callback may have created the item in the meantime.
            if status == errSecDuplicateItem {
                status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
            }
        }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}

#if DEBUG
/// Opt-in production-path diagnostics. Never includes keys or bookmark data.
func projectSyncTrace(_ stage: String) {
    guard ProcessInfo.processInfo.arguments.contains("--project-sync-trace") ||
            ProcessInfo.processInfo.environment["SOLIDCRAFT_PROJECT_SYNC_TRACE"] == "1" else { return }
    NSLog("SolidCraftSync: %@", stage)
}
#endif
