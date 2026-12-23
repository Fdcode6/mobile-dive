import CryptoKit
import Foundation
import Security

/// The owner's own OpenRouter key. It stays in this phone's Keychain and goes
/// only to openrouter.ai.
enum RouterVault {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "MobileDive") + ".openrouter",
         kSecAttrAccount as String: "key"]
    }
    static func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func write(_ key: String) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix("sk-or-"), key.utf8.count < 400 else { throw GlideError.account("That isn’t an OpenRouter key.") }
        let fields: [String: Any] = [kSecValueData as String: Data(key.utf8),
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw GlideError.account("Unlock your phone to save the key.") }
    }
    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw GlideError.account("Couldn’t remove the saved key. Unlock your iPhone and try again.")
        }
    }
    static var saved: Bool { read() != nil }
}

/// 火山引擎（方舟 Ark + 豆包语音 OpenSpeech）本地配置，保存在 Keychain，不离开本机。
struct DoubaoConfig: Codable, Equatable, Sendable {
    var arkKey: String
    var speechKey: String
    var appID: String = "2693381090"
    var asrResourceID: String = DoubaoASRProtocol.defaultResourceID
    var ttsResourceID: String = DoubaoTTSProtocol.defaultResourceID
    var speaker: String = DoubaoTTSProtocol.defaultSpeaker

    var hasArk: Bool { !arkKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasSpeech: Bool { !speechKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

enum DoubaoVault {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "MobileDive") + ".doubao",
         kSecAttrAccount as String: "config"]
    }
    static func bundledDefault() -> DoubaoConfig? {
        func value(_ key: String) -> String {
            let raw = (Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.hasPrefix("$(") ? "" : raw
        }
        let ark = value("VolcArkAPIKey")
        let speech = value("VolcSpeechAPIKey")
        guard !ark.isEmpty || !speech.isEmpty else { return nil }
        let appID = value("VolcSpeechAppID")
        let speaker = value("VolcSpeechSpeaker")
        return DoubaoConfig(
            arkKey: ark,
            speechKey: speech,
            appID: appID.isEmpty ? "2693381090" : appID,
            speaker: speaker.isEmpty ? DoubaoTTSProtocol.defaultSpeaker : speaker
        )
    }
    static func read() -> DoubaoConfig? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data,
           let saved = try? JSONDecoder().decode(DoubaoConfig.self, from: data),
           saved.hasArk {
            return saved
        }
        return bundledDefault()
    }
    static func write(_ config: DoubaoConfig) throws {
        var clean = config
        clean.arkKey = clean.arkKey.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.speechKey = clean.speechKey.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.appID = clean.appID.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.speaker = clean.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.asrResourceID.isEmpty { clean.asrResourceID = DoubaoASRProtocol.defaultResourceID }
        if clean.ttsResourceID.isEmpty { clean.ttsResourceID = DoubaoTTSProtocol.defaultResourceID }
        if clean.speaker.isEmpty { clean.speaker = DoubaoTTSProtocol.defaultSpeaker }
        guard !clean.arkKey.isEmpty, clean.arkKey.utf8.count < 400 else {
            throw GlideError.account("请填写有效的火山方舟 API Key。")
        }
        guard clean.speechKey.utf8.count < 400 else {
            throw GlideError.account("豆包语音 API Key 过长，请检查。")
        }
        let payload = try JSONEncoder().encode(clean)
        let fields: [String: Any] = [kSecValueData as String: payload,
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw GlideError.account("请先解锁 iPhone 再保存密钥。") }
    }
    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw GlideError.account("无法清除火山引擎密钥，请解锁 iPhone 后重试。")
        }
    }
    static var saved: Bool { read()?.hasArk == true }
    static var hasSpeech: Bool { read()?.hasSpeech == true }
}

/// Sign in with OpenRouter. The owner approves it on OpenRouter's page and can
/// set a spending limit there. The app gets a key, never a password.
enum RouterLogin {
    static func address(callback: String, verifier: String) -> URL {
        let hash = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var url = URLComponents(string: "https://openrouter.ai/auth")!
        url.queryItems = [URLQueryItem(name: "callback_url", value: callback), URLQueryItem(name: "code_challenge", value: hash),
                          URLQueryItem(name: "code_challenge_method", value: "S256")]
        return url.url!
    }
    static func key(code: String, verifier: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/auth/keys")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["code": code, "code_verifier": verifier, "code_challenge_method": "S256"])
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let key = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["key"] as? String else {
            throw GlideError.account("OpenRouter didn’t finish the sign-in. Try again.")
        }
        return key
    }
}
