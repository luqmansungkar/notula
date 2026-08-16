import Testing
@testable import Notula

/// Built from failures observed on real Indonesian meeting audio, not from
/// theory: Whisper emitted "Terima kasih telah menonton" (a YouTube sign-off it
/// learned in training) and a ~100-token "ya ya ya…" loop.
///
/// The asymmetry these tests enforce: inventing text is bad, but deleting real
/// speech is worse, because a summary can reason around noise and cannot
/// recover a decision that was removed.
struct HallucinationFilterTests {
    let filter = HallucinationFilter()

    @Test("The YouTube sign-off Whisper invents over silence is dropped")
    func dropsKnownIndonesianArtifact() {
        #expect(filter.clean("Terima kasih telah menonton") == nil)
        #expect(filter.clean("Terima kasih telah menonton video ini.") == nil)
        #expect(filter.clean("Thanks for watching") == nil)
    }

    @Test("A genuine thank-you inside real speech survives")
    func keepsRealGratitude() {
        // The exact phrase this filter targets is also normal Indonesian, so
        // it must only fire on a whole segment, never mid-sentence.
        let real = "Terima kasih semuanya, nanti kita lanjut minggu depan ya"
        #expect(filter.clean(real) == real)

        let opening = "Halo semuanya, terima kasih sudah bergabung di meeting hari ini."
        #expect(filter.clean(opening) == opening)
    }

    @Test("Repetition loops are dropped")
    func dropsRepetitionLoop() {
        let loop = Array(repeating: "ya", count: 40).joined(separator: " ")
        #expect(filter.clean(loop) == nil)
    }

    @Test("Emphatic repetition is collapsed, not deleted")
    func collapsesShortRepetition() {
        // People really do say this; it should read naturally, not vanish.
        let cleaned = filter.clean("ya ya ya ya ya ya betul itu yang saya maksud")
        let text = try! #require(cleaned)
        #expect(text.contains("betul itu yang saya maksud"))
        #expect(text.lowercased().components(separatedBy: "ya ").count - 1 <= 3)
    }

    @Test("A long segment dominated by a real sentence is kept")
    func keepsLongMixedSegment() {
        let mixed = "oke oke oke jadi nanti kita deploy dulu ke staging sebelum rilis ke production ya"
        let text = try! #require(filter.clean(mixed))
        #expect(text.contains("deploy"))
        #expect(text.contains("staging"))
        #expect(text.contains("production"))
    }

    @Test("Empty and whitespace-only input yields nil")
    func handlesEmpty() {
        #expect(filter.clean("") == nil)
        #expect(filter.clean("   \n  ") == nil)
    }

    @Test("Code-switched technical vocabulary is never touched")
    func preservesCodeSwitching() {
        // The whole point of the app; the filter must not become a new way to
        // lose these.
        let real = "nanti gue kirim pull request nya sebelum deadline hari Jumat"
        #expect(filter.clean(real) == real)
    }
}

/// Phrase-loop tests, added after Whisper emitted "Kita mau menangis" twelve
/// times on real meeting audio. Single-token dominance could not see it: each
/// of the three words is only a third of the text.
struct PhraseRepetitionTests {
    let filter = HallucinationFilter()

    @Test("A repeated phrase loop is dropped")
    func dropsPhraseLoop() {
        let loop = Array(repeating: "Kita mau menangis", count: 12).joined(separator: " ")
        #expect(filter.clean(loop) == nil)
    }

    @Test("A phrase loop next to real speech is trimmed, not deleted")
    func trimsLoopKeepsSpeech() {
        let text = "oke jadi "
            + Array(repeating: "kita mau menangis", count: 10).joined(separator: " ")
            + " terus kita deploy ke production hari Jumat"
        let cleaned = try! #require(filter.clean(text))
        // The real content on both sides has to survive.
        #expect(cleaned.contains("oke jadi"))
        #expect(cleaned.contains("deploy ke production hari Jumat"))
        // And the loop must be cut down.
        #expect(cleaned.components(separatedBy: "menangis").count - 1 <= 2)
    }

    @Test("Repeating a phrase twice is normal speech, not a loop")
    func keepsNaturalRepetition() {
        let natural = "iya betul iya betul memang begitu rencananya"
        #expect(filter.clean(natural) == natural)
    }

    @Test("Loop detection reports the phrase length it found")
    func reportsPhraseLength() {
        let words = Array(repeating: "kita mau menangis", count: 8)
            .joined(separator: " ")
            .split(separator: " ")
        let result = filter.longestPhraseRepeat(words)
        #expect(result.phraseLength == 3)
        #expect(result.repeats == 8)
        #expect(result.coverage > 0.9)
    }
}

/// Artefacts observed on a real recording made with the finished app.
struct ObservedArtifactTests {
    let filter = HallucinationFilter()

    @Test("Sign-offs Whisper emitted over real quiet audio are dropped")
    func dropsObservedArtifacts() {
        #expect(filter.clean("Selamat menikmati.") == nil)
        #expect(filter.clean("Sampai jumpa") == nil)
    }

    @Test("Garbled variants are caught too")
    func catchesGarbledVariant() {
        // Whisper produced this exact misspelling in a live recording.
        #expect(filter.clean("Selamat menikmah.") == nil)
    }

    @Test("Similar-looking real speech is not dropped")
    func doesNotOverreach() {
        // Close in spelling to an artefact, but a real thing to say.
        let real = "selamat pagi semuanya"
        #expect(filter.clean(real) == real)
        let alsoReal = "selamat datang di meeting hari ini"
        #expect(filter.clean(alsoReal) == alsoReal)
    }

    @Test("A real sentence containing an artefact phrase survives")
    func keepsArtifactInsideRealSentence() {
        let real = "oke sampai jumpa minggu depan ya setelah deploy selesai"
        #expect(filter.clean(real) == real)
    }
}
