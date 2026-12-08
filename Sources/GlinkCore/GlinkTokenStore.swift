import Foundation
import Security

/// Thread-safe persistence abstraction for desktop OTP device session tokens.
public protocol GlinkTokenStorage: Sendable {
    func loadToken() async throws -> String?
    func saveToken(_ token: String) async throws
    func deleteToken() async throws
}

/// Keychain operation error wrapper.
public struct GlinkKeychainError: Error, LocalizedError, Sendable, Equatable {
    public let status: OSStatus

    public init(status: OSStatus) {
        self.status = status
    }

    public var errorDescription: String? {
        if let message = SecCopyErrorMessageString(status, nil) as String? {
            return "Keychain error (\(status)): \(message)"
        }
        return "Keychain error (\(status))"
    }
}

/// Keychain-backed token storage using `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
public actor GlinkKeychainTokenStore: GlinkTokenStorage {
    public let service: String
    public let account: String
    public let accessGroup: String?

    public init(
        service: String,
        account: String = "glink-desktop-session",
        accessGroup: String? = nil
    ) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
    }

    public func loadToken() async throws -> String? {
        var query = baseQuery()
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw GlinkKeychainError(status: status)
        }
        guard let data = result as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    public func saveToken(_ token: String) async throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try await deleteToken()
            return
        }

        let data = Data(trimmed.utf8)
        var addQuery = baseQuery()
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }

        if addStatus == errSecDuplicateItem {
            let updateQuery = baseQuery()
            let attributesToUpdate: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]
            let updateStatus = SecItemUpdate(
                updateQuery as CFDictionary,
                attributesToUpdate as CFDictionary
            )
            guard updateStatus == errSecSuccess else {
                throw GlinkKeychainError(status: updateStatus)
            }
            return
        }

        throw GlinkKeychainError(status: addStatus)
    }

    public func deleteToken() async throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw GlinkKeychainError(status: status)
        }
    }

    private func baseQuery() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let accessGroup, !accessGroup.isEmpty {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}

/// In-memory token store for unit tests and ephemeral contexts.
public actor GlinkMemoryTokenStore: GlinkTokenStorage {
    private var token: String?

    public init(initialToken: String? = nil) {
        self.token = initialToken
    }

    public func loadToken() async throws -> String? {
        token
    }

    public func saveToken(_ token: String) async throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.token = trimmed.isEmpty ? nil : trimmed
    }

    public func deleteToken() async throws {
        self.token = nil
    }
}
