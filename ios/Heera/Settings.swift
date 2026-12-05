import Foundation
import Security

/// Where the server is and how to sign in. The URL lives in UserDefaults; the token only in
/// the Keychain (readable after the first unlock, so background refresh can use it).
enum AppSettings {
    private static let urlKey = "serverURL"
    private static let lastSeenKey = "lastSeenMessageId"
    private static let notifyKey = "notifyNewMessages"
    private static let tokenAccount = "apiToken"

    static var serverURL: URL? {
        get { UserDefaults.standard.string(forKey: urlKey).flatMap { URL(string: $0) } }
        set { UserDefaults.standard.set(newValue?.absoluteString, forKey: urlKey) }
    }

    static var token: String? {
        get { Keychain.get(tokenAccount) }
        set {
            if let newValue, !newValue.isEmpty {
                Keychain.set(newValue, for: tokenAccount)
            } else {
                Keychain.delete(tokenAccount)
            }
        }
    }

    /// Only an id, never message text: the conversation itself is not kept on the phone.
    static var lastSeenMessageId: Int {
        get { UserDefaults.standard.integer(forKey: lastSeenKey) }
        set { UserDefaults.standard.set(newValue, forKey: lastSeenKey) }
    }

    static var notifyNewMessages: Bool {
        get { UserDefaults.standard.object(forKey: notifyKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: notifyKey) }
    }

    static func client() -> APIClient? {
        guard let url = serverURL, let token, !token.isEmpty else { return nil }
        return APIClient(baseURL: url, token: token)
    }

    static func clear() {
        serverURL = nil
        token = nil
        lastSeenMessageId = 0
    }

    /// Accepts "my-mac.tailnet.ts.net", "https://host", "http://192.168.1.5:8787".
    static func normalise(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }
}

enum Keychain {
    private static let service = "com.heeralal.heera"

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func set(_ value: String, for account: String) {
        SecItemDelete(base(account) as CFDictionary)
        var add = base(account)
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ account: String) -> String? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ account: String) {
        SecItemDelete(base(account) as CFDictionary)
    }
}
