import Foundation

/// The Whisper model catalogue, kept free of any WhisperKit import so settings
/// and UI can reference it without pulling in the engine.
enum WhisperModels {
    /// Offered models, most-recommended first.
    static let available = [
        "openai_whisper-large-v3-v20240930_turbo",
        "openai_whisper-large-v3",
        "openai_whisper-medium",
        "openai_whisper-small",
    ]

    /// Provisional default only.
    ///
    /// `large-v3-turbo` is distilled: much faster, but distillation costs more
    /// accuracy on non-English languages than on English. For an
    /// Indonesian-first app that is a real trade rather than a free win, so this
    /// should be re-decided against recordings of actual meetings rather than
    /// left on trust.
    static let `default` = available[0]

    static func displayName(_ id: String) -> String {
        switch id {
        case "openai_whisper-large-v3-v20240930_turbo": "Large v3 Turbo — fastest"
        case "openai_whisper-large-v3": "Large v3 — most accurate"
        case "openai_whisper-medium": "Medium — smaller download"
        case "openai_whisper-small": "Small — fastest, least accurate"
        default: id
        }
    }

    static func guidance(_ id: String) -> String {
        switch id {
        case "openai_whisper-large-v3-v20240930_turbo":
            "Distilled for speed. Compare it against Large v3 on your own Indonesian audio before trusting it — distillation costs more accuracy on non-English languages."
        case "openai_whisper-large-v3":
            "Slower and a larger download, but the strongest Whisper model for Bahasa Indonesia."
        default:
            "Smaller models trade accuracy for speed and disk space. Rarely worth it for meetings."
        }
    }
}
