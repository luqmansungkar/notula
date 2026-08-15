import Foundation

enum EngineFactory {
    enum FactoryError: LocalizedError {
        case missingKey(EngineChoice)
        case invalidBaseURL(String)

        var errorDescription: String? {
            switch self {
            case let .missingKey(choice):
                "\(choice.displayName) needs an API key. Add one in Settings."
            case let .invalidBaseURL(url):
                "\"\(url)\" is not a valid endpoint URL."
            }
        }
    }

    static func make(_ choice: EngineChoice, customBaseURL: String? = nil) throws -> any TranscriptionEngine {
        switch choice {
        case .whisperKit:
            return WhisperKitEngine()

        case .elevenLabs:
            return ElevenLabsEngine(apiKey: try key(for: choice))

        case .deepgram:
            return DeepgramEngine(apiKey: try key(for: choice))

        case .openAICompatible:
            let raw = customBaseURL ?? "https://api.openai.com/v1"
            guard let url = URL(string: raw) else { throw FactoryError.invalidBaseURL(raw) }
            return OpenAICompatibleSTTEngine(baseURL: url, apiKey: try key(for: choice))
        }
    }

    private static func key(for choice: EngineChoice) throws -> String {
        guard let account = choice.keychainAccount,
              let key = KeychainStore.get(account), !key.isEmpty
        else { throw FactoryError.missingKey(choice) }
        return key
    }
}
