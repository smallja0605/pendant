import CryptoKit
import Foundation
import os
import Security

/// Where the fingerprints of the tokens live. Only a SHA-256 fingerprint is kept, never the token: the token is shown to the app
/// once, when it is paired, and nobody (not even this app) can read it back.
protocol ExternalTokenVault: AnyObject {
    func fingerprint(for appID: String) -> String?
    func setFingerprint(_ value: String, for appID: String)
    func removeFingerprint(for appID: String)
}

/// The vault in UserDefaults: a token is 256 random bits, so its SHA-256 fingerprint cannot be turned back into it, and the
/// fingerprint is not a secret worth the Keychain (whose prompt reappears after every update of an ad-hoc signed app).
final class DefaultsTokenVault: ExternalTokenVault {
    private static let key = "externalTokenFingerprints"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private var items: [String: String] {
        get { defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: Self.key) }
    }

    func fingerprint(for appID: String) -> String? { items[appID] }
    func setFingerprint(_ value: String, for appID: String) { items[appID] = value }
    func removeFingerprint(for appID: String) { items[appID] = nil }
}

/// A copy of each token for the settings page (「顯示 Token」). It lives in the Keychain, where secrets belong; requests never read it
/// (they are checked against the fingerprints), so a Keychain prompt can only appear when the user asks to see a token.
protocol ExternalTokenKeeper: AnyObject {
    func token(for appID: String) -> String?
    func setToken(_ value: String, for appID: String)
    func removeToken(for appID: String)
}

final class KeychainTokenKeeper: ExternalTokenKeeper {
    private let service = "com.smallja.pendant.external-token"

    func token(for appID: String) -> String? {
        var query = base(appID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            Logger(subsystem: "com.smallja.pendant", category: "external-api").notice("token read failed: \(status)")
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    func setToken(_ value: String, for appID: String) {
        SecItemDelete(base(appID) as CFDictionary)
        var item = base(appID)
        item[kSecValueData as String] = Data(value.utf8)
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess {
            Logger(subsystem: "com.smallja.pendant", category: "external-api").notice("token save failed: \(status)")
        }
    }

    func removeToken(for appID: String) { SecItemDelete(base(appID) as CFDictionary) }

    private func base(_ appID: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: appID]
    }
}

final class MemoryTokenKeeper: ExternalTokenKeeper {
    private var items: [String: String] = [:]
    func token(for appID: String) -> String? { items[appID] }
    func setToken(_ value: String, for appID: String) { items[appID] = value }
    func removeToken(for appID: String) { items[appID] = nil }
}

/// An in-memory vault (tests).
final class MemoryTokenVault: ExternalTokenVault {
    private var items: [String: String] = [:]
    func fingerprint(for appID: String) -> String? { items[appID] }
    func setFingerprint(_ value: String, for appID: String) { items[appID] = value }
    func removeFingerprint(for appID: String) { items[appID] = nil }
}

/// Issues tokens to paired apps and recognises them again. A token belongs to one app; removing the app ends the token at once.
@MainActor
final class ExternalAuthority {
    static let shared = ExternalAuthority()

    private let store: ExternalContentStore
    private let vault: ExternalTokenVault
    private let keeper: ExternalTokenKeeper
    /// fingerprint → app id, so a request costs one hash and one lookup instead of a Keychain read.
    private var index: [String: String] = [:]

    init(store: ExternalContentStore = .shared, vault: ExternalTokenVault = DefaultsTokenVault(),
         keeper: ExternalTokenKeeper = KeychainTokenKeeper()) {
        self.keeper = keeper
        self.store = store
        self.vault = vault
        rebuildIndex()
    }

    static func fingerprint(of token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 256 random bits, hex, with a prefix that makes a leaked token recognisable.
    static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        }
        return "pnd_" + bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func rebuildIndex() {
        index = [:]
        for app in store.apps {
            if let print = vault.fingerprint(for: app.id) { index[print] = app.id }
        }
    }

    /// Lets a new app in. Returns it with its token (the only time the token exists in readable form).
    func pair(name: String, scopes: [String]) -> (app: ExternalApp, token: String) {
        let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10)).lowercased()
        let token = Self.makeToken()
        let print = Self.fingerprint(of: token)
        vault.setFingerprint(print, for: id)
        keeper.setToken(token, for: id)
        index[print] = id
        let app = store.register(id: id, name: name, scopes: scopes)
        return (app, token)
    }

    /// The id of the app this token belongs to; nil for an unknown token or an app that has been removed.
    func appID(forToken token: String) -> String? {
        let print = Self.fingerprint(of: token)
        guard let id = index[print] else { return nil }
        guard store.app(id) != nil else {
            forget(id)
            return nil
        }
        return id
    }

    /// The token to show in the settings; nil for an app paired before tokens were kept (or when the Keychain says no).
    func token(for id: String) -> String? { keeper.token(for: id) }

    /// Removes the app and ends its token immediately.
    func revoke(_ id: String) {
        store.unregister(id: id)
        forget(id)
    }

    private func forget(_ id: String) {
        vault.removeFingerprint(for: id)
        keeper.removeToken(for: id)
        index = index.filter { $0.value != id }
    }
}
