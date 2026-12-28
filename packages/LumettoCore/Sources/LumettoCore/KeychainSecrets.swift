// Secure Keychain storage for local-first credentials (Trello API key/token, BYOK AI keys,
// security-scoped vault bookmarks). Falls back cleanly to a 0600 local file when unsigned on macOS.
import Foundation
import Security

public enum KeychainSecrets: Sendable {
    public enum Key: String, Sendable {
        case trelloAPIKey = "trello.apiKey"
        case trelloToken = "trello.token"
        case aiAPIKey = "ai.apiKey"
        case vaultBookmark = "vault.bookmark"
        case googleOAuthClientID = "google.oauth.clientId"
        case googleOAuthClientSecret = "google.oauth.clientSecret"
        case googleOAuthAccounts = "google.oauth.accounts"
    }

    private static let service = "app.lumetto.client.secrets"

    private static var fallbackDirectory: URL {
        var dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir.appendPathComponent("app.lumetto.client", isDirectory: true)
        dir.appendPathComponent("secrets", isDirectory: true)
        return dir
    }

    private static func fallbackURL(for key: Key) -> URL {
        fallbackDirectory.appendingPathComponent(key.rawValue + ".dat")
    }

    public static func readData(_ key: Key) -> Data? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecReturnData as String: true,
        ]
        #if os(iOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        var found: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data {
            return data
        }
        return try? Data(contentsOf: fallbackURL(for: key))
    }

    public static func readString(_ key: Key) -> String? {
        guard let data = readData(key) else { return nil }
        let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return str?.isEmpty == true ? nil : str
    }

    @discardableResult
    public static func writeData(_ data: Data?, for key: Key) -> Bool {
        guard let data, !data.isEmpty else {
            delete(key)
            return true
        }
        var base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
        #if os(iOS)
        base[kSecUseDataProtectionKeychain as String] = true
        #endif
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var status = SecItemUpdate(base as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(base.merging(attrs) { $1 } as CFDictionary, nil)
        }
        if status == errSecSuccess {
            try? FileManager.default.removeItem(at: fallbackURL(for: key))
            return true
        }
        // Fallback for unsigned local dev builds on macOS
        let url = fallbackURL(for: key)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public static func writeString(_ value: String?, for key: Key) -> Bool {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            delete(key)
            return true
        }
        return writeData(Data(trimmed.utf8), for: key)
    }

    public static func delete(_ key: Key) {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
        #if os(iOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        SecItemDelete(query as CFDictionary)
        try? FileManager.default.removeItem(at: fallbackURL(for: key))
    }
}
