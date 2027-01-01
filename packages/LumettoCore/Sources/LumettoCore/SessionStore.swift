// Where the sign-in lives, for the apps, widgets and share sheet: the Keychain where all of them can
// reach it, a file in the App Group folder where they can't. Nothing here is ever logged.
import Foundation
import Security

/// What it takes to talk to the server.
public struct Credentials: Codable, Equatable, Sendable {
    /// The Cloudflare Access cookie, ready to send.
    public var cookie: String?
    /// An optional `lm_` API token.
    public var token: String?
    /// Another address for the server. Nil is the usual one.
    public var server: String?
    /// Optional Cloudflare Access Service Token credentials for permanent non-interactive login.
    public var cfAccessClientId: String?
    public var cfAccessClientSecret: String?

    public init(
        cookie: String? = nil,
        token: String? = nil,
        server: String? = nil,
        cfAccessClientId: String? = nil,
        cfAccessClientSecret: String? = nil
    ) {
        self.cookie = cookie
        self.token = token
        self.server = server
        self.cfAccessClientId = cfAccessClientId
        self.cfAccessClientSecret = cfAccessClientSecret
    }

    public var hasCFAccessServiceToken: Bool {
        !(cfAccessClientId?.isEmpty ?? true) && !(cfAccessClientSecret?.isEmpty ?? true)
    }

    public var hasServerAuth: Bool {
        cookie != nil || token != nil || hasCFAccessServiceToken
    }

    public var isEmpty: Bool {
        cookie == nil && token == nil && server == nil && cfAccessClientId == nil && cfAccessClientSecret == nil
    }
    public var serverURL: URL { server.flatMap(ServerAddress.url) ?? ServerAddress.usual }

    public func sign(_ request: inout URLRequest) {
        if hasCFAccessServiceToken, let cfAccessClientId, let cfAccessClientSecret {
            request.setValue(cfAccessClientId, forHTTPHeaderField: "CF-Access-Client-Id")
            request.setValue(cfAccessClientSecret, forHTTPHeaderField: "CF-Access-Client-Secret")
        } else if let cookie {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    }

    /// Strips sensitive auth headers before following a redirect to a different host.
    public static func strippedCrossOriginRedirect(_ newRequest: URLRequest, originalHost: String?) -> URLRequest {
        let targetHost = newRequest.url?.host?.lowercased()
        let originHost = originalHost?.lowercased()
        guard let originHost, targetHost == originHost else {
            var copy = newRequest
            copy.setValue(nil, forHTTPHeaderField: "CF-Access-Client-Id")
            copy.setValue(nil, forHTTPHeaderField: "CF-Access-Client-Secret")
            copy.setValue(nil, forHTTPHeaderField: "Authorization")
            copy.setValue(nil, forHTTPHeaderField: "Cookie")
            return copy
        }
        return newRequest
    }
}

public enum ServerAddress {
    public static let usual = URL(string: "http://localhost:8430")!

    /// The address typed in Settings, or nil when it can't be used. Plain http is only for this
    /// device, the local network and Tailscale, where the address says it can't be the internet.
    public static func url(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
              let host = parts.host?.lowercased(), !host.isEmpty, parts.user == nil, parts.password == nil,
              scheme == "https" || scheme == "http" && isPrivate(host) else { return nil }
        var clean = URLComponents()
        (clean.scheme, clean.host, clean.port) = (scheme, host, parts.port)
        return clean.url
    }

    private static func isPrivate(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") { return true }
        let n = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard n.count == 4, host.split(separator: ".").count == 4 else { return false }
        // Private ranges, loopback, and 100.64.0.0/10, which Tailscale hands out.
        return n[0] == 10 || n[0] == 127 || n[0] == 192 && n[1] == 168
            || n[0] == 172 && (16...31).contains(n[1]) || n[0] == 100 && (64...127).contains(n[1])
    }
}

/// One secret blob.
public protocol SecretStore {
    func read() -> Data?
    func write(_ data: Data) -> Bool
    func delete()
}

/// The data protection Keychain. An App Group is an access group on iOS, so the app and its
/// extensions see the same item. On the Mac, without a provisioning profile, it can't be: an App
/// Group alone is refused and a keychain-access-groups entitlement gets the app killed at launch.
public struct KeychainStore: SecretStore {
    let accessGroup: String

    private var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.lumetto.client",
         kSecAttrAccount as String: "session",
         kSecAttrAccessGroup as String: accessGroup,
         kSecUseDataProtectionKeychain as String: true]
    }

    public func read() -> Data? {
        var query = item
        query[kSecReturnData as String] = true
        var found: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess ? found as? Data : nil
    }

    public func write(_ data: Data) -> Bool {
        // After the first unlock, or Lock Screen widgets go blank.
        let values: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        let status = SecItemUpdate(item as CFDictionary, values as CFDictionary)
        if status != errSecItemNotFound { return status == errSecSuccess }
        return SecItemAdd(item.merging(values) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    public func delete() { SecItemDelete(item as CFDictionary) }
}

public struct SessionStore {
    let keychain: SecretStore?
    let file: URL?

    public init(keychain: SecretStore?, file: URL?) {
        self.keychain = keychain
        self.file = file
    }

    public static var shared: SessionStore {
        #if os(iOS)
        SessionStore(keychain: KeychainStore(accessGroup: Shared.group), file: Shared.url(.session))
        #else
        SessionStore(keychain: nil, file: Shared.url(.session))
        #endif
    }

    /// The file only exists while the Keychain doesn't hold the latest, so it is read first.
    public func load() -> Credentials {
        let data = file.flatMap { try? Data(contentsOf: $0) } ?? keychain?.read()
        return data.flatMap { try? JSONDecoder().decode(Credentials.self, from: $0) } ?? Credentials()
    }

    public func save(_ credentials: Credentials) {
        guard !credentials.isEmpty, let data = try? JSONEncoder().encode(credentials) else {
            keychain?.delete()
            if let file { try? FileManager.default.removeItem(at: file) }
            return
        }
        if keychain?.write(data) == true {
            if let file { try? FileManager.default.removeItem(at: file) }
            return
        }
        // Don't leave an older sign-in behind the file.
        keychain?.delete()
        guard let file else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Moves a sign-in saved by an earlier version into the Keychain. The file goes only once the
    /// Keychain has it.
    public func migrate() {
        guard let keychain, let file, let data = try? Data(contentsOf: file), keychain.write(data) else { return }
        try? FileManager.default.removeItem(at: file)
    }
}
