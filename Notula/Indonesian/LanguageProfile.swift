import Foundation

/// How a meeting should be transcribed and written up.
///
/// This is the app's reason for existing, so it is a first-class part of the
/// meeting model rather than a buried preference.
struct LanguageProfile: Codable, Sendable, Hashable {
    /// What the transcriber assumes is being spoken. Defaults to Indonesian and
    /// deliberately not to auto-detect — see `TranscriptionLanguage`.
    var spoken: TranscriptionLanguage = .indonesian

    /// What language the summary, action items and chat answers come back in.
    /// Independent of `spoken`: transcribing Indonesian but writing minutes in
    /// English is a legitimate combination for a mixed team.
    var output: OutputLanguage = .indonesian

    /// Whether to leave English technical vocabulary alone.
    ///
    /// Indonesian tech meetings code-switch constantly ("nanti kita deploy dulu
    /// ke staging"). Models left to their own devices will earnestly translate
    /// "continuous deployment" into "penerapan berkelanjutan", which no engineer
    /// says and no reader wants. On by default.
    var preserveTechnicalTerms: Bool = true

    enum OutputLanguage: String, Codable, Sendable, CaseIterable {
        case indonesian = "id"
        case english = "en"
        /// Match whatever was predominantly spoken.
        case matchSpoken

        var displayName: String {
            switch self {
            case .indonesian: "Bahasa Indonesia"
            case .english: "English"
            case .matchSpoken: "Match the meeting"
            }
        }
    }

    static let `default` = LanguageProfile()

    /// The instruction appended to every summarisation and chat prompt.
    func outputInstruction(spokenFallback: TranscriptionLanguage) -> String {
        let target: String
        switch output {
        case .indonesian:
            target = "Bahasa Indonesia"
        case .english:
            target = "English"
        case .matchSpoken:
            target = spokenFallback == .english ? "English" : "Bahasa Indonesia"
        }

        var instruction = "Write your entire response in \(target)."
        if preserveTechnicalTerms {
            instruction += """

                Keep English technical terms, product names, and industry jargon \
                exactly as they were spoken — do not translate them. Terms like \
                "deploy", "staging", "pull request", "sprint", "deadline", \
                "meeting", and "follow up" should stay in English, because that \
                is how the speakers actually say them. Translating them makes the \
                notes harder to read, not easier.
                """
        }
        return instruction
    }
}
