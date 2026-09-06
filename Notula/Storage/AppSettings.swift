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

    /// Engine used while recording, producing the transcript you watch and ask
    /// questions of.
    var liveEngine: EngineChoice {
        didSet { store(liveEngine.rawValue, "liveEngine") }
    }

    /// Whether to re-transcribe the finished recording in one pass.
    ///
    /// Worth understanding rather than just toggling: live transcription sends
    /// audio one utterance at a time, so each is transcribed with no
    /// surrounding conversation. A second pass over the complete recording
    /// restores that context, which mostly shows up as consistent spelling of
    /// names and better sentence boundaries.
    var finalPassEnabled: Bool {
        didSet { defaults.set(finalPassEnabled, forKey: "finalPassEnabled") }
    }

    /// Engine used for that second pass. Free to differ from the live one — the
    /// useful combination is a local live transcript with an accurate cloud
    /// final pass, which costs less than using the cloud for both and is
    /// faster live.
    var finalPassEngine: EngineChoice {
        didSet { store(finalPassEngine.rawValue, "finalPassEngine") }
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

    // MARK: Write-up

    /// Which template a new meeting is written up with.
    ///
    /// Stored rather than always resolved from the built-in list, because the
    /// point of user templates is that one of them can become the normal one.
    /// `nil` means the shipped default — see `RecordingCoordinator`.
    var defaultTemplateID: UUID? {
        didSet { defaults.set(defaultTemplateID?.uuidString, forKey: "defaultTemplateID") }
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
        // Migrate the single-engine setting this replaced.
        let legacy = defaults.string(forKey: "engine")
        liveEngine = EngineChoice(rawValue: defaults.string(forKey: "liveEngine") ?? legacy ?? "") ?? .whisperKit
        finalPassEnabled = defaults.object(forKey: "finalPassEnabled") as? Bool ?? false
        finalPassEngine = EngineChoice(rawValue: defaults.string(forKey: "finalPassEngine") ?? "") ?? .whisperKit
        whisperModel = defaults.string(forKey: "whisperModel") ?? WhisperModels.default
        customSTTBaseURL = defaults.string(forKey: "customSTTBaseURL") ?? "https://api.openai.com/v1"
        language = Self.loadCodable(LanguageProfile.self, "language", defaults) ?? .default
        defaultTemplateID = defaults.string(forKey: "defaultTemplateID").flatMap(UUID.init(uuidString:))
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

extension AppSettings {
    /// Estimated USD per hour of audio for the current configuration.
    ///
    /// Shown because a two-pass setup transcribes every meeting twice, and that
    /// is not obvious from the toggles alone.
    var estimatedCostPerHourUSD: Double {
        var total = liveEngine.costPerHourUSD
        if finalPassEnabled { total += finalPassEngine.costPerHourUSD }
        return total
    }

    /// Engines valid as a final pass, given what is configured.
    var availableFinalPassEngines: [EngineChoice] {
        EngineChoice.allCases.filter(\.supportsFinalPass)
    }

    /// The engine a retry should reach for first.
    ///
    /// The configured final-pass engine when there is one, then the live engine
    /// if it can work from a file, and WhisperKit as the last resort — it needs
    /// no key and no network, which is exactly what a retry after a failed
    /// cloud call usually wants.
    var retranscriptionEngine: EngineChoice {
        if finalPassEnabled, finalPassEngine.supportsFinalPass { return finalPassEngine }
        if liveEngine.supportsFinalPass { return liveEngine }
        return .whisperKit
    }
}
