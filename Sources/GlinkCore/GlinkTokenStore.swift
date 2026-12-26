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

/// Keychain-backed token storage.
///
/// On iOS/iPadOS the Data Protection Keychain is always used with
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
/// On macOS, set `useDataProtectionKeychain: true` only when the app is signed
/// with a Keychain Access Groups entitlement; leaving it `false` (default) uses
/// the standard macOS Keychain and omits `kSecAttrAccessible` so unsigned and
/// ad-hoc builds never fail with `errSecParam` (`-50`).
public actor GlinkKeychainTokenStore: GlinkTokenStorage {
    public nonisolated let service: String
    public nonisolated let account: String
    public nonisolated let accessGroup: String?
    public nonisolated let useDataProtectionKeychain: Bool

    private let queue: DispatchQueue

    public init(
        service: String = GlinkConfiguration.defaultKeychainService(),
        account: String = "glink-desktop-session",
        accessGroup: String? = nil,
        useDataProtectionKeychain: Bool = false
    ) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
        self.useDataProtectionKeychain = useDataProtectionKeychain
        self.queue = DispatchQueue(
            label: "so.glink.kit.keychain.\(service)",
            qos: .userInitiated,
            target: .global(qos: .userInitiated)
        )
    }

    public func loadToken() async throws -> String? {
        let service = self.service
        let account = self.account
        let accessGroup = self.accessGroup
        let useDataProtection = self.useDataProtectionKeychain

        return try await runKeychainWork {
            var query = Self.makeBaseQuery(
                service: service,
                account: account,
                accessGroup: accessGroup,
                useDataProtectionKeychain: useDataProtection
            )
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
                  let token = String(data: data, encoding: .utf8) else {
                return nil
            }
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    public func saveToken(_ token: String) async throws {
        try await write(token, replace: true)
    }

    fileprivate func write(_ token: String, replace: Bool) async throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try await deleteToken()
            return
        }

        let service = self.service
        let account = self.account
        let accessGroup = self.accessGroup
        let useDataProtection = self.useDataProtectionKeychain
        let data = Data(trimmed.utf8)

        try await runKeychainWork {
            let includeAccessible = Self.shouldIncludeAccessibleAttribute(
                useDataProtectionKeychain: useDataProtection
            )
            var addQuery = Self.makeBaseQuery(
                service: service,
                account: account,
                accessGroup: accessGroup,
                useDataProtectionKeychain: useDataProtection
            )
            addQuery[kSecValueData as String] = data
            if includeAccessible {
                addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }

            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus == errSecSuccess {
                return
            }

            if replace && addStatus == errSecDuplicateItem {
                let updateQuery = Self.makeBaseQuery(
                    service: service,
                    account: account,
                    accessGroup: accessGroup,
                    useDataProtectionKeychain: useDataProtection
                )
                var attributesToUpdate: [String: Any] = [
                    kSecValueData as String: data,
                ]
                if includeAccessible {
                    attributesToUpdate[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                }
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
    }

    public func deleteToken() async throws {
        let service = self.service
        let account = self.account
        let accessGroup = self.accessGroup
        let useDataProtection = self.useDataProtectionKeychain

        try await runKeychainWork {
            let query = Self.makeBaseQuery(
                service: service,
                account: account,
                accessGroup: accessGroup,
                useDataProtectionKeychain: useDataProtection
            )
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw GlinkKeychainError(status: status)
            }
        }
    }

    private func runKeychainWork<T: Sendable>(
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let queue = self.queue
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: try operation())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func shouldIncludeAccessibleAttribute(useDataProtectionKeychain: Bool) -> Bool {
        #if os(macOS)
        return useDataProtectionKeychain
        #else
        return true
        #endif
    }

    private static func makeBaseQuery(
        service: String,
        account: String,
        accessGroup: String?,
        useDataProtectionKeychain: Bool
    ) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        #if os(macOS)
        if useDataProtectionKeychain {
            query[kSecUseDataProtectionKeychain as String] = kCFBooleanTrue
        }
        #endif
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

/// Coalesce concurrent first requests. Never replace a locked or existing identity.
actor GlinkReporterIdentity {
    private let storage: any GlinkTokenStorage
    private var pending: Task<String, Error>?

    init(storage: any GlinkTokenStorage) {
        self.storage = storage
    }

    func token() async throws -> String {
        if let pending { return try await pending.value }
        let task = Task { [storage] in
            if let stored = try await storage.loadToken() { return stored }
            var bytes = [UInt8](repeating: 0, count: 32)
            let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            guard status == errSecSuccess else { throw GlinkKeychainError(status: status) }
            let value = bytes.map { String(format: "%02x", $0) }.joined()
            if let keychain = storage as? GlinkKeychainTokenStore {
                do {
                    try await keychain.write(value, replace: false)
                } catch let error as GlinkKeychainError where error.status == errSecDuplicateItem {
                    guard let existing = try await keychain.loadToken() else { throw error }
                    return existing
                }
            } else {
                try await storage.saveToken(value)
            }
            return value
        }
        pending = task
        do {
            return try await task.value
        } catch {
            pending = nil
            throw error
        }
    }
}
