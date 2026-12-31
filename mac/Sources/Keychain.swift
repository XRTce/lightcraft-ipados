import Foundation
import Security

/// The server's key and this Mac's half of the direct link, in the login keychain.
///
/// macOS lets a program read what it stored itself without a word, but asks for the password when another one wants it. Without a
/// developer's certificate every build is another program to it, and “Always Allow” holds for that build only. So each build keeps
/// its own items and never looks at those of another: after an update the person enters the server's key once, and is never asked
/// for the Mac's password.
nonisolated enum Keychain {
    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? String(status)
            return String(localized: "The Keychain refused the key: \(reason)")
        }
    }

    private static let prefix = "LightCraft Link "
    private static let service = prefix + build

    /// What macOS tells this build from others by.
    private static let build: String = {
        var code: SecCode?, file: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code, SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
            SecCodeCopySigningInformation(file, [], &info) == errSecSuccess, let hash = (info as? [CFString: Any])?[kSecCodeInfoUnique] as? Data
        else { return "unsigned" }
        return hash.map { String(format: "%02x", $0) }.joined()
    }()

    #if DEBUG
        /// Test runs keep everything to themselves.
        private static let isTest = ["LINK_TEST", "XCTestConfigurationFilePath"].contains { ProcessInfo.processInfo.environment[$0] != nil }
        private static let lock = NSLock()
        nonisolated(unsafe) private static var kept: [String: String] = [:]
    #endif

    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    static func set(_ value: String, for account: String) throws {
        #if DEBUG
            if isTest { return lock.withLock { kept[account] = value } }
        #endif
        try remove(account)
        var item = query(account)
        item[kSecValueData] = Data(value.utf8)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    static func value(for account: String) throws -> String? {
        #if DEBUG
            if isTest { return lock.withLock { kept[account] } }
        #endif
        var item = query(account)
        item[kSecReturnData] = true
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw Failure(status: status) }
        return String(decoding: data, as: UTF8.self)
    }

    static func remove(_ account: String) throws {
        #if DEBUG
            if isTest { return lock.withLock { kept[account] = nil } }
        #endif
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
