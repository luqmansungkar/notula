import Foundation
import Observation

/// User preferences.
///
/// Deliberately excludes API keys — those live in the Keychain. Everything here
/// is safe to sit in a plist next to the user's meetings.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    // MARK: Transcription

    var engine: EngineChoice {
        didSet { store(engine.rawValue, "engine") }
    }
    var whisperModel: String {
        didSet { store(whisperModel, "whisperModel") }
    }
    var customSTTBaseURL: String {
        didSet { store(customSTTBaseURL, "customSTTBaseURL") }
    }
    var language: LanguageProfile {
        didSet { storeCodable(language, "language") }
    }

    // MARK: Models

    /// Used for the end-of-meeting write-up, where quality matters more than speed.
    var enhancementEndpoint: LLMEndpoint {
        didSet { storeCodable(enhancementEndpoint, "enhancementEndpoint") }
    }

    /// Used for mid-meeting answers, where the opposite is true: a fast answer
    /// in two seconds beats a better one in fifteen while someone waits on the
    /// call. Kept separate from the enhancement model for exactly that reason.
    var liveEndpoint: LLMEndpoint {
        didSet { storeCodable(liveEndpoint, "liveEndpoint") }
    }

    private let defaults = UserDefaults.standard

    private init() {
        let defaults = UserDefaults.standard
        engine = EngineChoice(rawValue: defaults.string(forKey: "engine") ?? "") ?? .whisperKit
        whisperModel = defaults.string(forKey: "whisperModel") ?? WhisperModels.default
        customSTTBaseURL = defaults.string(forKey: "customSTTBaseURL") ?? "https://api.openai.com/v1"
        language = Self.loadCodable(LanguageProfile.self, "language", defaults) ?? .default
        enhancementEndpoint = Self.loadCodable(LLMEndpoint.self, "enhancementEndpoint", defaults) ?? .openRouter
        liveEndpoint = Self.loadCodable(LLMEndpoint.self, "liveEndpoint", defaults) ?? .openRouter
    }

    // MARK: Keys

    func apiKey(for account: String) -> String? { KeychainStore.get(account) }

    func setAPIKey(_ value: String?, for account: String) {
        try? KeychainStore.set(value, for: account)
    }

    func hasAPIKey(for account: String?) -> Bool {
        guard let account else { return true }
        return !(KeychainStore.get(account) ?? "").isEmpty
    }

    // MARK: Storage location

    /// Everything the app owns lives under one folder, so the user can back it
    /// up or delete it wholesale. That is what "local only" has to mean in
    /// practice, not just "no login".
    nonisolated static var dataDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "Notula", directoryHint: .isDirectory)
    }

    nonisolated static func audioDirectory(for meetingID: UUID) -> URL {
        dataDirectory
            .appending(path: "Audio", directoryHint: .isDirectory)
            .appending(path: meetingID.uuidString, directoryHint: .isDirectory)
    }

    // MARK: Persistence helpers

    private func store(_ value: String, _ key: String) {
        defaults.set(value, forKey: key)
    }

    private func storeCodable(_ value: some Encodable, _ key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private static func loadCodable<T: Decodable>(_ type: T.Type, _ key: String, _ defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
