import Testing
@testable import Notula

struct LanguageProfileTests {
    @Test("Indonesian is forced by default rather than auto-detected")
    func defaultsToForcedIndonesian() {
        let profile = LanguageProfile.default
        #expect(profile.spoken == .indonesian)
        #expect(profile.spoken.languageCode == "id")
    }

    @Test("Auto-detect passes no language code")
    func autoSendsNoCode() {
        #expect(TranscriptionLanguage.auto.languageCode == nil)
    }

    @Test("Output instruction protects English technical vocabulary")
    func preservesTechnicalTerms() {
        var profile = LanguageProfile.default
        profile.output = .indonesian
        let instruction = profile.outputInstruction(spokenFallback: .indonesian)
        #expect(instruction.contains("Bahasa Indonesia"))
        #expect(instruction.contains("do not translate"))
    }

    @Test("Turning the guard off drops the preservation clause")
    func canDisablePreservation() {
        var profile = LanguageProfile.default
        profile.preserveTechnicalTerms = false
        let instruction = profile.outputInstruction(spokenFallback: .indonesian)
        #expect(!instruction.contains("do not translate"))
    }

    @Test("matchSpoken follows the spoken language")
    func matchSpokenFollowsSpoken() {
        var profile = LanguageProfile.default
        profile.output = .matchSpoken
        #expect(profile.outputInstruction(spokenFallback: .english).contains("English"))
        #expect(profile.outputInstruction(spokenFallback: .indonesian).contains("Bahasa Indonesia"))
    }
}
