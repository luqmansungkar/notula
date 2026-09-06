import Foundation
import Testing
@testable import Notula

/// Which template writes a meeting up is decided by a fallback chain, and the
/// last time it was one line long it picked whichever name sorted first — "1:1"
/// — so Indonesian meetings came back as English one-on-one notes. The order
/// matters, so it is pinned here.
@MainActor
struct TemplateResolutionTests {
    private func template(_ name: String) -> NoteTemplate {
        NoteTemplate(name: name, icon: nil, summary: "", instructions: "", preferredOutput: nil)
    }

    @Test("The meeting's own template wins")
    func explicitChoice() {
        let standup = template("Standup Harian")
        let all = [template("1:1"), standup, template("Notulen Rapat")]
        AppSettings.shared.defaultTemplateID = nil

        let resolved = RecordingCoordinator.template(for: standup.id, in: all)
        #expect(resolved.id == standup.id)
    }

    @Test("With no choice on the meeting, the user's default is used")
    func userDefault() {
        let klien = template("Catatan Klien")
        let all = [template("1:1"), klien, template("Notulen Rapat")]
        AppSettings.shared.defaultTemplateID = klien.id
        defer { AppSettings.shared.defaultTemplateID = nil }

        #expect(RecordingCoordinator.template(for: nil, in: all).id == klien.id)
    }

    @Test("A template that has been deleted falls through to the default")
    func danglingID() {
        // Deleting a template leaves every meeting written up with it pointing
        // at a row that is gone. That must resolve, not crash or pick at random.
        let klien = template("Catatan Klien")
        let all = [template("1:1"), klien]
        AppSettings.shared.defaultTemplateID = klien.id
        defer { AppSettings.shared.defaultTemplateID = nil }

        #expect(RecordingCoordinator.template(for: UUID(), in: all).id == klien.id)
    }

    @Test("With nothing chosen anywhere, the Indonesian default wins over the alphabet")
    func fallsBackToNotulenRapat() {
        let notulen = template("Notulen Rapat")
        // "1:1" sorts first, which is exactly the trap.
        let all = [template("1:1"), notulen, template("Standup Harian")]
        AppSettings.shared.defaultTemplateID = nil

        #expect(RecordingCoordinator.template(for: nil, in: all).name == "Notulen Rapat")
    }

    @Test("An empty template list still resolves")
    func emptyList() {
        AppSettings.shared.defaultTemplateID = nil
        #expect(RecordingCoordinator.template(for: nil, in: []).name == NoteTemplate.notulenRapat.name)
    }
}
