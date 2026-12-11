import Foundation
import MurmurCore
import Security

/// Optional Claude pass. Any failure or timeout returns nil and the raw text is used.
enum CleanupClient {
    static func clean(_ text: String, settings: MurmurSettings) async -> String? {
        guard settings.cleanupEnabled, let key = Keychain.effectiveKey,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let built = Cleanup.request(text: text, model: settings.cleanupModel, apiKey: key, vocabulary: settings.vocabulary)
        var request = URLRequest(url: Cleanup.endpoint)
        request.httpMethod = "POST"
        request.httpBody = built.body
        built.headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        // A slow cleanup defeats the point; give up and insert the raw text instead.
        request.timeoutInterval = settings.cleanupModel == .haiku ? 4 : 8
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return Cleanup.parse(data, original: text)
    }
}

/// The Anthropic API key lives only in the app's Keychain, never in the shared container.
enum Keychain {
    private static let service = "com.mhan.murmur.anthropic"
    private static let account = "api-key"

    /// The key cleanup uses: one saved in Settings, else the one built into the app (if any).
    static var effectiveKey: String? {
        if let saved = apiKey, !saved.isEmpty { return saved }
        return builtInKey
    }

    /// Set at build time from Config/Secrets.xcconfig; empty when that file is absent.
    static var builtInKey: String? {
        let key = (Bundle.main.object(forInfoDictionaryKey: "AnthropicAPIKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return key.isEmpty || key.hasPrefix("$(") ? nil : key
    }

    static var apiKey: String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func setAPIKey(_ key: String?) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard let key, !key.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        // Readable after first unlock so cleanup works while the app runs in the background.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}
