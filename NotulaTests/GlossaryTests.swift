import Testing
@testable import Notula

/// The correction pass is the *reliable* half of glossary handling — biasing via
/// promptTokens can fail outright (argmax-oss-swift #372) — so its matching
/// rules need to be exact.
struct GlossaryTests {
    @Test("Known mistranscriptions are repaired")
    func correctsVariants() {
        let glossary = Glossary(terms: [
            GlossaryTerm(term: "Tokopedia", variants: ["toko pedia", "tokopidia"]),
        ])
        #expect(glossary.correct("Nanti kita kirim ke toko pedia dulu")
                == "Nanti kita kirim ke Tokopedia dulu")
        #expect(glossary.correct("integrasi tokopidia") == "integrasi Tokopedia")
    }

    @Test("Matching respects word boundaries")
    func doesNotCorruptLongerWords() {
        let glossary = Glossary(terms: [GlossaryTerm(term: "Ana", variants: ["anna"])])
        // "Analytics" must survive untouched.
        #expect(glossary.correct("the Analytics dashboard") == "the Analytics dashboard")
        #expect(glossary.correct("anna will do it") == "Ana will do it")
    }

    @Test("Correction is case-insensitive, since ASR capitalisation is inconsistent")
    func caseInsensitive() {
        let glossary = Glossary(terms: [GlossaryTerm(term: "Gojek", variants: ["go jek"])])
        #expect(glossary.correct("pakai Go Jek aja") == "pakai Gojek aja")
    }

    @Test("Bias prompt is capped so it cannot degrade decoding")
    func biasPromptIsBounded() {
        let terms = (0..<200).map { GlossaryTerm(term: "term\($0)") }
        let prompt = try! #require(Glossary(terms: terms).biasPrompt(limit: 40))
        #expect(prompt.components(separatedBy: ", ").count == 40)
    }

    @Test("An empty glossary produces no bias prompt")
    func emptyGlossary() {
        #expect(Glossary().biasPrompt() == nil)
        #expect(Glossary().correct("unchanged") == "unchanged")
    }
}
