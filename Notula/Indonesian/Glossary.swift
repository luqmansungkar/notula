import Foundation

/// A term the transcriber should get right: a colleague's name, a product, an
/// internal acronym.
struct GlossaryTerm: Codable, Sendable, Hashable, Identifiable {
    var id: UUID = UUID()
    /// The correct spelling.
    var term: String
    /// Known mistranscriptions to repair. Matched case-insensitively.
    var variants: [String] = []
    /// Optional note shown in the UI; not sent to any model.
    var note: String?
}

/// Two-layer defence for domain vocabulary.
///
/// Layer 1 biases the decoder toward the terms. Layer 2 repairs the output after
/// the fact. Layer 2 is the *reliable* one and layer 1 is the enhancement, which
/// is the opposite of what you would expect — there is an open WhisperKit bug
/// (argmax-oss-swift issue #372) where supplying `promptTokens` can make
/// transcription return nothing at all. Losing a meeting's transcript to a
/// vocabulary hint is a far worse outcome than a misspelled product name, so
/// biasing is applied defensively and the correction pass always runs.
struct Glossary: Sendable {
    var terms: [GlossaryTerm]

    init(terms: [GlossaryTerm] = []) {
        self.terms = terms
    }

    /// The bias text handed to an engine. Kept short: overlong prompts degrade
    /// Whisper's output quality and increase the chance of hitting #372.
    func biasPrompt(limit: Int = 40) -> String? {
        let names = terms.prefix(limit).map(\.term)
        guard !names.isEmpty else { return nil }
        return names.joined(separator: ", ")
    }

    /// Repair known mistranscriptions in a finished chunk of text.
    ///
    /// Word-boundary matched so "Ana" cannot corrupt "Analytics", and
    /// case-insensitive because Whisper's capitalisation of proper nouns is
    /// inconsistent, especially mid-sentence in Indonesian.
    func correct(_ text: String) -> String {
        var result = text
        for term in terms {
            for variant in term.variants where !variant.isEmpty {
                result = Self.replacingWholeWords(in: result, of: variant, with: term.term)
            }
        }
        return result
    }

    static func replacingWholeWords(in text: String, of needle: String, with replacement: String) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: needle)
        // \b is unreliable next to non-ASCII, so bound on non-letter/digit
        // instead. Indonesian is Latin-script but names often are not.
        let pattern = "(?<![\\p{L}\\p{N}])\(escaped)(?![\\p{L}\\p{N}])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(
            in: text,
            options: [],
            range: range,
            withTemplate: NSRegularExpression.escapedTemplate(for: replacement)
        )
    }
}
