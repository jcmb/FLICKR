import Foundation
import Security

public final class KeychainTokenStore: @unchecked Sendable {
    public static let shared = KeychainTokenStore()

    private let service = "com.jcmbsoft.flickr.oauth"
    private let account = "flickr-user-token"
    private let lock = NSLock()
    private var cached: OAuthToken?

    public init() {}

    /// Shared across FLICKR macOS apps (`$(AppIdentifierPrefix)com.jcmbsoft.flickr`).
    private var sharedAccessGroup: String? {
        resolvedAccessGroup(infoKey: "FlickrKeychainAccessGroup")
    }

    /// This app’s private group (`$(AppIdentifierPrefix)$(CFBundleIdentifier)`).
    private var privateAccessGroup: String? {
        resolvedAccessGroup(infoKey: "FlickrKeychainPrivateAccessGroup")
    }

    /// Prefer the private group for persistence; mirror into the shared group for Upload-Tidy.
    private var primaryAccessGroup: String? {
        privateAccessGroup ?? sharedAccessGroup
    }

    private func resolvedAccessGroup(infoKey: String) -> String? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: infoKey) as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.contains("$(") { return nil }
        return trimmed
    }

    public func save(_ token: OAuthToken) throws {
        let data = try JSONEncoder().encode(token)

        lock.lock()
        defer { lock.unlock() }

        let primary = primaryAccessGroup
        try upsert(data: data, accessGroup: primary)
        cached = token

        // Best-effort mirror for the other FLICKR Mac app.
        if let shared = sharedAccessGroup, shared != primary {
            do {
                try upsert(data: data, accessGroup: shared)
            } catch {
                FlickrLog.error("Keychain shared mirror failed: \(error.localizedDescription)")
            }
        }

        FlickrLog.info(
            "Keychain token saved (primary=\(primary ?? "default"), sharedMirror=\(sharedAccessGroup ?? "none"))"
        )
    }

    public func load() -> OAuthToken? {
        lock.lock()
        if let cached {
            lock.unlock()
            return cached
        }
        lock.unlock()

        // Private first (reliable per-app), then shared (other app may have written it).
        let groups: [String?] = [
            privateAccessGroup,
            sharedAccessGroup,
            nil // last-resort default slot (no access group)
        ]
        var seen = Set<String>()
        for group in groups {
            let key = group ?? "::default::"
            if seen.contains(key) { continue }
            seen.insert(key)

            if let token = copyToken(accessGroup: group) {
                lock.lock()
                cached = token
                lock.unlock()
                FlickrLog.info("Keychain token loaded (group=\(group ?? "default"))")
                // Ensure both slots have a copy going forward.
                if group != primaryAccessGroup {
                    try? save(token)
                }
                return token
            }
        }

        FlickrLog.info(
            "Keychain token missing (primary=\(primaryAccessGroup ?? "default"), shared=\(sharedAccessGroup ?? "none"))"
        )
        return nil
    }

    public func clear() {
        lock.lock()
        cached = nil
        lock.unlock()
        for group in [privateAccessGroup, sharedAccessGroup, nil] as [String?] {
            SecItemDelete(query(accessGroup: group) as CFDictionary)
        }
        FlickrLog.info("Keychain token cleared")
    }

    private func upsert(data: Data, accessGroup: String?) throws {
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let base = query(accessGroup: accessGroup)
        let updateStatus = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            FlickrLog.error("Keychain update failed status=\(updateStatus) group=\(accessGroup ?? "default")")
            throw FlickrError.keychain(updateStatus)
        }

        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            FlickrLog.error("Keychain add failed status=\(addStatus) group=\(accessGroup ?? "default")")
            throw FlickrError.keychain(addStatus)
        }
    }

    private func copyToken(accessGroup: String?) -> OAuthToken? {
        var q = query(accessGroup: accessGroup)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            if status != errSecItemNotFound {
                FlickrLog.error("Keychain read failed status=\(status) group=\(accessGroup ?? "default")")
            }
            return nil
        }
        return try? JSONDecoder().decode(OAuthToken.self, from: data)
    }

    private func query(accessGroup: String?) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            // Required on macOS for keychain-access-groups to persist/load correctly.
            kSecUseDataProtectionKeychain as String: true
        ]
        if let accessGroup {
            q[kSecAttrAccessGroup as String] = accessGroup
        }
        return q
    }
}
