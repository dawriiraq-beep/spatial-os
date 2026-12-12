import Foundation
import Observation
import Security

/// Minimal Keychain wrapper for API keys (never stored in UserDefaults or logs).
enum KeychainStore {
    private static let service = "com.spatialos.app.assistant"

    static func set(_ value: String, account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var item = base
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    static func get(account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Assistant configuration: provider, model names, speech language. API keys live in the Keychain.
@MainActor
@Observable
final class AssistantSettings {
    static let shared = AssistantSettings()

    enum Provider: String, CaseIterable, Identifiable {
        case local, openAI, gemini
        var id: String { rawValue }
        var title: String {
            switch self {
            case .local: return "On-device only"
            case .openAI: return "OpenAI Vision"
            case .gemini: return "Gemini Vision"
            }
        }
    }

    var provider: Provider {
        didSet { UserDefaults.standard.set(provider.rawValue, forKey: "assistant.provider") }
    }
    var openAIModel: String {
        didSet { UserDefaults.standard.set(openAIModel, forKey: "assistant.openai.model") }
    }
    var geminiModel: String {
        didSet { UserDefaults.standard.set(geminiModel, forKey: "assistant.gemini.model") }
    }
    /// BCP-47 locale used for speech recognition and synthesis (default Arabic).
    var speechLocale: String {
        didSet { UserDefaults.standard.set(speechLocale, forKey: "assistant.speech.locale") }
    }
    var speakAnswers: Bool {
        didSet { UserDefaults.standard.set(speakAnswers, forKey: "assistant.speak") }
    }
    private(set) var hasOpenAIKey: Bool
    private(set) var hasGeminiKey: Bool

    private init() {
        let d = UserDefaults.standard
        provider = Provider(rawValue: d.string(forKey: "assistant.provider") ?? "") ?? .local
        openAIModel = d.string(forKey: "assistant.openai.model") ?? "gpt-4o-mini"
        geminiModel = d.string(forKey: "assistant.gemini.model") ?? "gemini-2.0-flash"
        speechLocale = d.string(forKey: "assistant.speech.locale") ?? "ar-SA"
        speakAnswers = d.object(forKey: "assistant.speak") as? Bool ?? true
        hasOpenAIKey = KeychainStore.get(account: "openai") != nil
        hasGeminiKey = KeychainStore.get(account: "gemini") != nil
    }

    func apiKey(for provider: Provider) -> String? {
        switch provider {
        case .local: return nil
        case .openAI: return KeychainStore.get(account: "openai")
        case .gemini: return KeychainStore.get(account: "gemini")
        }
    }

    func setAPIKey(_ key: String, for provider: Provider) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        switch provider {
        case .local: break
        case .openAI:
            KeychainStore.set(trimmed, account: "openai")
            hasOpenAIKey = !trimmed.isEmpty
        case .gemini:
            KeychainStore.set(trimmed, account: "gemini")
            hasGeminiKey = !trimmed.isEmpty
        }
    }

    /// Cloud provider that is both selected and has a key.
    var activeCloudProvider: Provider? {
        switch provider {
        case .openAI: return hasOpenAIKey ? .openAI : nil
        case .gemini: return hasGeminiKey ? .gemini : nil
        case .local: return nil
        }
    }
}
