import Foundation
import Security

public final class KeychainAPIKeyVault: MutableAPIKeyVault, @unchecked Sendable {
    private let service: String

    public init(service: String = "CloudCodeIOS.ProviderKey") {
        self.service = service
    }

    public func set(_ value: String, for reference: String) throws {
        guard !reference.isEmpty, !value.isEmpty else { throw ProviderError.missingAPIKey }
        let data = Data(value.utf8)
        let query = baseQuery(reference: reference)
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else { throw Self.statusError(updateStatus) }

        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw Self.statusError(status) }
    }

    public func remove(_ reference: String) throws {
        let status = SecItemDelete(baseQuery(reference: reference) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.statusError(status) }
    }

    public func contains(_ reference: String) throws -> Bool {
        var query = baseQuery(reference: reference)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return try Self.presence(for: status)
    }

    /// Missing is a single OSStatus. Lock state, missing entitlements and denied access remain errors.
    static func presence(for status: OSStatus) throws -> Bool {
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw Self.statusError(status) }
        return true
    }

    public func key(for reference: String) async throws -> String {
        var query = baseQuery(reference: reference)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else {
            if status == errSecItemNotFound { throw ProviderError.missingAPIKey }
            if status != errSecSuccess { throw Self.statusError(status) }
            throw ProviderError.missingAPIKey
        }
        return value
    }

    private func baseQuery(reference: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: reference
        ]
    }

    private static func statusError(_ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
            NSLocalizedDescriptionKey: SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
        ])
    }
}
