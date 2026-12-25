import Foundation
import Combine

/// Main-thread settings store. The API key lives in Keychain; the ROI lives in
/// App Group defaults so the broadcast extension can read it while running.
@MainActor
final class AppSettings: ObservableObject {
    @Published var roi: ROIConfig
    @Published var apiKey: String {
        didSet {
            if apiKey != oldValue { KeychainStore.save(apiKey.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }
    @Published var modelName: String {
        didSet {
            if modelName != oldValue { UserDefaults.shared.set(modelName, forKey: Keys.modelName) }
        }
    }
    @Published var baseURL: String {
        didSet {
            if baseURL != oldValue { UserDefaults.shared.set(baseURL, forKey: Keys.baseURL) }
        }
    }
    @Published var customPrompt: String {
        didSet {
            if customPrompt != oldValue { UserDefaults.shared.set(customPrompt, forKey: Keys.customPrompt) }
        }
    }

    static let defaultCustomPrompt = "译文要口语化、简短，像中文短视频弹幕；网络梗可以采用中文互联网常见说法；每条尽量控制在 20 个汉字以内。"
    static let defaultModelName = "deepseek-chat"
    static let defaultBaseURL = "https://api.deepseek.com/chat/completions"

    private enum Keys {
        static let modelName = "danmu.model"
        static let baseURL = "danmu.baseURL"
        static let customPrompt = "danmu.customPrompt"
    }

    init() {
        let defaults = UserDefaults.shared
        roi = ROIConfig.load(from: defaults)
        apiKey = KeychainStore.read()
        modelName = defaults.string(forKey: Keys.modelName) ?? Self.defaultModelName
        baseURL = defaults.string(forKey: Keys.baseURL) ?? Self.defaultBaseURL
        customPrompt = defaults.string(forKey: Keys.customPrompt) ?? Self.defaultCustomPrompt
    }

    var hasAPIKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func updateROI(_ newValue: ROIConfig) {
        let clamped = newValue.clamped()
        roi = clamped
        clamped.save()
    }

    func resetROI() {
        updateROI(ROIConfig())
    }

    func resetPrompt() {
        customPrompt = Self.defaultCustomPrompt
    }

    /// Returns nil when the endpoint/key is unusable. The pipeline then falls
    /// back to showing the verified OCR text.
    func translationOptions(timeout: TimeInterval = TranslationContract.productionTimeout) -> TranslationOptions? {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpointText = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty,
              let endpoint = URL(string: endpointText),
              endpoint.scheme == "https",
              endpoint.host != nil
        else {
            return nil
        }
        let model = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return TranslationOptions(
            apiKey: key,
            endpoint: endpoint,
            model: model.isEmpty ? Self.defaultModelName : model,
            customPrompt: customPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
            timeout: timeout
        )
    }
}
