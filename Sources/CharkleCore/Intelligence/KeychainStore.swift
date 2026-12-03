import Foundation
import Security

public nonisolated struct KeychainStore: Sendable {
    private let service: String
    private let accessGroup: String?

    public init(service: String = KeychainStore.defaultService, accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    #if DEBUG
    private static let testHarnessService = "com.charkle.app.secrets.test-harness-inmemory"
    private static let inMemoryTestStore = InMemoryTestKeychain()

    private static var isRunningUnderTestHarness: Bool {
        let info = ProcessInfo.processInfo
        if info.environment["XCTestConfigurationFilePath"] != nil
            || info.environment["XCTestSessionIdentifier"] != nil {
            return true
        }
        if info.arguments.contains("--testing-library")
            || info.arguments.contains(where: { $0.hasSuffix(".xctest") }) {
            return true
        }
        if Bundle.main.bundlePath.hasSuffix(".xctest") || NSClassFromString("XCTestCase") != nil {
            return true
        }
        return false
    }
    #endif

    /// Default keychain service.
    /// - DEBUG builds launched with `-CharkleAppSupportDirectory` use `com.charkle.app.secrets.debug-isolated`
    ///   so an ad-hoc verification bundle never prompts for or overwrites the installed app's secrets.
    /// - Automated test runners (`swift test` / XCTest) default to an in-memory store so engine tests never
    ///   block on `SecurityAgent` prompts against `com.charkle.app.secrets` (explicit `service:` callers still
    ///   hit real `SecItem` APIs).
    public static var defaultService: String {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-CharkleAppSupportDirectory") {
            return "com.charkle.app.secrets.debug-isolated"
        }
        if isRunningUnderTestHarness {
            return testHarnessService
        }
        #endif
        return "com.charkle.app.secrets"
    }

    public func exists(_ key: String) -> Bool {
        #if DEBUG
        if service == Self.testHarnessService {
            return Self.inMemoryTestStore.exists(key, accessGroup: accessGroup)
        }
        #endif
        var query = selector(key)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var output: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &output)
        return status == errSecSuccess
    }

    public func read(_ key: String) throws -> Data? {
        #if DEBUG
        if service == Self.testHarnessService {
            return Self.inMemoryTestStore.read(key, accessGroup: accessGroup)
        }
        #endif
        var query = selector(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var output: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &output)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return output as? Data
    }

    public func save(_ data: Data, for key: String) throws {
        #if DEBUG
        if service == Self.testHarnessService {
            Self.inMemoryTestStore.save(data, for: key, accessGroup: accessGroup)
            return
        }
        #endif
        let query = selector(key)
        let changes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecSuccess { return }
        if status == errSecAuthFailed || status == errSecInteractionNotAllowed {
            // Recover from stale ACL items created by an older app signature/CDHash by replacing the entry.
            _ = SecItemDelete(query as CFDictionary)
        } else if status != errSecItemNotFound {
            try check(status)
            return
        }
        var new = query
        new[kSecValueData as String] = data
        new[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        try check(SecItemAdd(new as CFDictionary, nil))
    }

    public func delete(_ key: String) throws {
        #if DEBUG
        if service == Self.testHarnessService {
            Self.inMemoryTestStore.delete(key, accessGroup: accessGroup)
            return
        }
        #endif
        let status = SecItemDelete(selector(key) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func selector(_ key: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        if let accessGroup, !accessGroup.isEmpty {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            #if os(macOS)
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)."
            #else
            let message = "Keychain error \(status)."
            #endif
            throw LibraryDatabaseError(message)
        }
    }
}

#if DEBUG
private final class InMemoryTestKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    private func compositeKey(_ key: String, accessGroup: String?) -> String {
        "\(accessGroup ?? "")::\(key)"
    }

    func exists(_ key: String, accessGroup: String?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return storage[compositeKey(key, accessGroup: accessGroup)] != nil
    }

    func read(_ key: String, accessGroup: String?) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storage[compositeKey(key, accessGroup: accessGroup)]
    }

    func save(_ data: Data, for key: String, accessGroup: String?) {
        lock.lock()
        defer { lock.unlock() }
        storage[compositeKey(key, accessGroup: accessGroup)] = data
    }

    func delete(_ key: String, accessGroup: String?) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: compositeKey(key, accessGroup: accessGroup))
    }
}
#endif
