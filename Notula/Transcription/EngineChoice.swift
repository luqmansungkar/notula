import Foundation

/// Which transcription engine the app should use.
///
/// Local is the default so the app is private, free and offline unless the user
/// deliberately opts out. The cloud engines exist because they are markedly more
/// accurate on Indonesian — that is a trade worth offering, but not one to make
/// on the user's behalf.
enum EngineChoice: String, Codable, Sendable, CaseIterable, Identifiable {
    case whisperKit
    case elevenLabs
    case deepgram
    case openAICompatible

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .whisperKit: "WhisperKit — on this Mac"
        case .elevenLabs: "ElevenLabs Scribe v2"
        case .deepgram: "Deepgram Nova-3"
        case .openAICompatible: "OpenAI-compatible (batch)"
        }
    }

    /// Shown in Settings so the trade-off is explicit at the point of choosing.
    var guidance: String {
        switch self {
        case .whisperKit:
            "Private and free. Audio never leaves this Mac. Least accurate on Bahasa Indonesia of the options here."
        case .elevenLabs:
            "Most accurate on Bahasa Indonesia (rated ≤5% WER). Audio is sent to ElevenLabs. Roughly $0.40/hour."
        case .deepgram:
            "Fastest and cheapest cloud option, around $0.35/hour. Audio is sent to Deepgram. Use the multilingual model for Indonesian."
        case .openAICompatible:
            "Any /v1/audio/transcriptions endpoint. Returns text only after recording stops, so live Q&A is unavailable."
        }
    }

    var keychainAccount: String? {
        switch self {
        case .whisperKit: nil
        case .elevenLabs: "elevenlabs"
        case .deepgram: "deepgram"
        case .openAICompatible: "openai-stt"
        }
    }

    var requiresKey: Bool { keychainAccount != nil }

    /// False for batch engines — surfaced in Settings so the user understands
    /// why picking one disables the Ask panel.
    var supportsLiveQA: Bool { self != .openAICompatible }
}
