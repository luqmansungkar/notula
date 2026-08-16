import Foundation

/// The Whisper model catalogue, kept free of any WhisperKit import so settings
/// and UI can reference it without pulling in the engine.
enum WhisperModels {
    /// Offered models, most-recommended first.
    static let available = [
        "openai_whisper-large-v3",
        "openai_whisper-large-v3-v20240930_turbo",
        "openai_whisper-medium",
        "openai_whisper-small",
    ]

    /// Default chosen by measurement on a real Indonesian meeting, not by
    /// reputation.
    ///
    /// Turbo was the provisional default on the assumption that large-v3 was too
    /// slow. That assumption came from benchmarking a Debug build: in Release,
    /// large-v3 runs at 1.8x realtime and turbo at 4.4x (against 0.2x and 0.8x
    /// in Debug). Both keep ahead of a live meeting, which removes speed as a
    /// reason to prefer turbo — and on the same audio large-v3 transcribed
    /// noticeably more coherently, which matters more for Indonesian, where
    /// distillation costs more than it does for English.
    static let `default` = available[0]

    static func displayName(_ id: String) -> String {
        switch id {
        case "openai_whisper-large-v3": "Large v3 — recommended"
        case "openai_whisper-large-v3-v20240930_turbo": "Large v3 Turbo — faster, less accurate"
        case "openai_whisper-medium": "Medium — smaller download"
        case "openai_whisper-small": "Small — fastest, least accurate"
        default: id
        }
    }

    static func guidance(_ id: String) -> String {
        switch id {
        case "openai_whisper-large-v3":
            "The strongest Whisper model for Bahasa Indonesia, and still about 1.8x faster than realtime, so it keeps up with a live meeting."
        case "openai_whisper-large-v3-v20240930_turbo":
            "Around 4.4x realtime, but distilled — it loses more accuracy on Indonesian than on English. Worth it only on an older Mac that struggles with Large v3."
        default:
            "Smaller models trade accuracy for speed and disk space. Rarely worth it for meetings."
        }
    }
}
