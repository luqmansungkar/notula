import Foundation

/// Removes text Whisper invented rather than heard.
///
/// Whisper was trained partly on YouTube subtitles, and when it is handed near
/// silence it falls back on what those subtitles say at quiet moments. In
/// Indonesian that means "Terima kasih telah menonton" — thanks for watching —
/// appearing verbatim in a business meeting. It also gets stuck in repetition
/// loops, emitting "ya ya ya ya…" dozens of times.
///
/// Both were observed on real meeting audio here, so this is a fix for a
/// measured failure rather than a theoretical one.
///
/// The guiding rule is asymmetric: dropping a real sentence is far worse than
/// keeping an invented one, because the summary that follows can reason around
/// noise but cannot recover a decision that was deleted. So every rule below
/// fires only when the *entire* segment is suspect — never mid-sentence.
struct HallucinationFilter: Sendable {
    /// Stock phrases Whisper emits over silence. Matched only as a whole
    /// segment: "terima kasih" on its own is a hallucination risk, but inside a
    /// real sentence it is just someone being polite.
    static let knownArtifacts: [String] = [
        // Indonesian — YouTube sign-offs.
        "terima kasih telah menonton",
        "terima kasih telah menonton video ini",
        "terima kasih telah menontonkan video ini",
        "jangan lupa like dan subscribe",
        "jangan lupa subscribe",
        "sampai jumpa di video selanjutnya",
        "sampai jumpa di video berikutnya",
        "terima kasih sudah menonton",
        // Observed on a real recording: Whisper emitted these over the quiet
        // moments at the start and end of a meeting. They are sign-offs from
        // its training data, not speech.
        "selamat menikmati",
        "selamat menonton",
        "selamat menikmah",
        "sampai jumpa",
        "sampai jumpa lagi",
        "selamat tinggal",
        "silakan berlangganan",
        // English — the same artefact class.
        "thanks for watching",
        "thank you for watching",
        "please subscribe",
        "subscribe to my channel",
    ]

    /// A token repeated at least this many times consecutively marks a loop.
    var repetitionRunLimit = 6
    /// Longest phrase considered when looking for a repeated-phrase loop.
    var maxLoopPhraseLength = 6
    /// Consecutive repeats of a phrase before it counts as a loop.
    var minLoopRepeats = 4
    /// Only a segment this thoroughly consumed by repetition is discarded
    /// outright. Below it, the loop is trimmed and the surrounding speech kept.
    var dropWholeSegmentCoverage = 0.9
    /// Segments where one token is at least this share of all tokens are loops.
    var repetitionDominanceRatio = 0.6
    /// Segments shorter than this are safe to drop entirely when suspect;
    /// longer ones are only trimmed, since they likely contain real speech too.
    var wholeSegmentDropWordLimit = 12

    /// Returns cleaned text, or nil if the whole segment was hallucinated.
    func clean(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if isKnownArtifact(trimmed) { return nil }

        // Loop detection must run on the original tokens. Collapsing first
        // turns forty "ya"s into two and hides the very thing being detected.
        let original = trimmed.split(whereSeparator: \.isWhitespace)
        guard !original.isEmpty else { return nil }

        // Detecting a loop and deleting the segment are separate decisions, and
        // conflating them costs real speech. A segment that is 79% loop still
        // has a fifth of it that someone actually said — and that fifth turned
        // out to contain a deployment decision when this was tested. Only a
        // segment that is essentially nothing but the loop gets dropped; the
        // rest are trimmed and kept.
        if loopCoverage(original) >= dropWholeSegmentCoverage { return nil }

        let collapsed = collapsePhraseRepeats(collapseRepetitions(trimmed))
        let remaining = collapsed.split(whereSeparator: \.isWhitespace)
        // Nothing meaningful survived the trim.
        guard remaining.count >= 2 else { return nil }
        return collapsed
    }

    // MARK: - Rules

    func isKnownArtifact(_ text: String) -> Bool {
        let normalised = text
            .lowercased()
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted.subtracting(.whitespaces))
            .replacingOccurrences(of: #"[.,!?]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)

        // Whisper garbles its own artefacts — a real recording produced
        // "Selamat menikmah" for "selamat menikmati" — so near-misses on short
        // whole segments count too. Still whole-segment only.
        if normalised.split(whereSeparator: \.isWhitespace).count <= 4,
           Self.knownArtifacts.contains(where: { Self.isNearMatch(normalised, $0) }) {
            return true
        }

        // Whole-segment match only, so a genuine "terima kasih" inside a
        // sentence survives.
        return Self.knownArtifacts.contains { artifact in
            normalised == artifact
                // Whisper often repeats the artefact two or three times.
                || normalised.split(separator: ".").allSatisfy {
                    $0.trimmingCharacters(in: .whitespaces) == artifact
                } && normalised.contains(artifact)
        }
    }

    /// Collapse "ya ya ya ya ya ya ya" down to a plausible "ya ya".
    ///
    /// Kept rather than deleted: people do repeat themselves for emphasis, and
    /// two occurrences read naturally where eighty do not.
    func collapseRepetitions(_ text: String) -> String {
        let words = text.split(separator: " ", omittingEmptySubsequences: true)
        var result: [Substring] = []
        var runToken: String?
        var runLength = 0

        for word in words {
            let key = word.lowercased()
            if key == runToken {
                runLength += 1
                if runLength > 2 { continue }
            } else {
                runToken = key
                runLength = 1
            }
            result.append(word)
        }
        return result.joined(separator: " ")
    }

    func isRepetitionLoop(_ words: [Substring]) -> Bool {
        loopCoverage(words) >= repetitionDominanceRatio
    }

    /// What share of the segment is taken up by repetition.
    func loopCoverage(_ words: [Substring]) -> Double {
        guard words.count >= 4 else { return 0 }

        // Single-token dominance catches "ya ya ya ya…".
        var counts: [String: Int] = [:]
        for word in words { counts[word.lowercased(), default: 0] += 1 }
        let tokenCoverage = counts.values.max().map { Double($0) / Double(words.count) } ?? 0

        // Phrase-level loops need their own check. Whisper produced "Kita mau
        // menangis" twelve times on real audio, and token dominance cannot see
        // it: each of the three words is only a third of the text, well under
        // any sane single-token threshold.
        return max(tokenCoverage, longestPhraseRepeat(words).coverage)
    }

    /// Longest run of a consecutively repeated n-gram, and the share of the
    /// segment it covers.
    func longestPhraseRepeat(_ words: [Substring]) -> (phraseLength: Int, repeats: Int, coverage: Double) {
        let lower = words.map { $0.lowercased() }
        var best = (phraseLength: 0, repeats: 0, coverage: 0.0)

        for n in 1...min(maxLoopPhraseLength, lower.count / 2) {
            var index = 0
            while index + n <= lower.count {
                let phrase = Array(lower[index..<index + n])
                var repeats = 1
                var next = index + n
                while next + n <= lower.count, Array(lower[next..<next + n]) == phrase {
                    repeats += 1
                    next += n
                }
                if repeats >= minLoopRepeats {
                    let coverage = Double(repeats * n) / Double(lower.count)
                    if coverage > best.coverage {
                        best = (n, repeats, coverage)
                    }
                }
                index = repeats > 1 ? next : index + 1
            }
        }
        return best
    }
}

extension HallucinationFilter {
    /// Reduce a consecutively repeated phrase to two occurrences.
    func collapsePhraseRepeats(_ text: String) -> String {
        var words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard words.count >= 4 else { return text }

        var n = min(maxLoopPhraseLength, words.count / 2)
        while n >= 1 {
            var index = 0
            while index + n * minLoopRepeats <= words.count {
                let phrase = words[index..<index + n].map { $0.lowercased() }
                var repeats = 1
                var next = index + n
                while next + n <= words.count,
                      words[next..<next + n].map({ $0.lowercased() }) == phrase {
                    repeats += 1
                    next += n
                }
                if repeats >= minLoopRepeats {
                    words.removeSubrange((index + n * 2)..<next)
                    index += n * 2
                } else {
                    index += 1
                }
            }
            n -= 1
        }
        return words.joined(separator: " ")
    }
}

extension HallucinationFilter {
    /// True when two short strings differ by at most a small edit distance,
    /// relative to their length.
    ///
    /// Guarded to short segments by the caller: over long text this would be
    /// both slow and far too eager.
    static func isNearMatch(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let lengthGap = abs(a.count - b.count)
        guard lengthGap <= 3, min(a.count, b.count) >= 8 else { return false }
        let budget = max(1, min(a.count, b.count) / 6)
        return editDistance(Array(a), Array(b), limit: budget) <= budget
    }

    /// Levenshtein distance, abandoned once it exceeds `limit`.
    static func editDistance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }

        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)

        for i in 1...a.count {
            current[0] = i
            var rowMin = current[0]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                rowMin = min(rowMin, current[j])
            }
            if rowMin > limit { return limit + 1 }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}
