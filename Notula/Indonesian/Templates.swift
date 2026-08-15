import Foundation

/// A summarisation style: what sections the write-up should have and how it
/// should read.
struct NoteTemplate: Codable, Sendable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    /// Shown in the picker.
    var summary: String
    /// The body of the system prompt describing the desired structure.
    var instructions: String
    /// Templates written for Indonesian meetings default the output language,
    /// so picking "Notulen Rapat" does the obvious thing without extra config.
    var preferredOutput: LanguageProfile.OutputLanguage?
    var isBuiltIn: Bool = true
}

extension NoteTemplate {
    /// Shipped templates. The Indonesian ones are first-class rather than
    /// translations of the English ones — `notulen` has its own conventions
    /// (PIC, tenggat, tindak lanjut) that a translated English template misses.
    static let builtIns: [NoteTemplate] = [
        notulenRapat, standupHarian, catatanKlien, generalMeeting, oneOnOne,
    ]

    static let notulenRapat = NoteTemplate(
        name: "Notulen Rapat",
        summary: "Notulen formal: agenda, pembahasan, keputusan, tindak lanjut",
        instructions: """
            Susun notulen rapat yang rapi dengan struktur berikut:

            ## Ringkasan
            Dua sampai tiga kalimat tentang inti rapat.

            ## Pembahasan
            Poin-poin utama yang dibahas, dikelompokkan per topik.

            ## Keputusan
            Keputusan yang diambil. Jika sesuatu dibahas tapi belum diputuskan, \
            tulis di bagian "Belum Diputuskan" — jangan mengarang kesimpulan.

            ## Tindak Lanjut
            Tabel dengan kolom: Tindakan | PIC | Tenggat.
            Kosongkan PIC atau Tenggat jika memang tidak disebutkan dalam rapat. \
            Jangan menebak siapa penanggung jawabnya.

            ## Belum Diputuskan
            Hal yang masih menggantung, jika ada.
            """,
        preferredOutput: .indonesian
    )

    static let standupHarian = NoteTemplate(
        name: "Standup Harian",
        summary: "Ringkas per orang: kemarin, hari ini, blocker",
        instructions: """
            Ringkas standup ini per orang. Untuk setiap peserta yang berbicara:

            **Nama**
            - Kemarin: ...
            - Hari ini: ...
            - Blocker: ... (tulis "tidak ada" jika memang tidak disebut)

            Di akhir, tambahkan bagian "Blocker yang Perlu Perhatian" yang \
            mengumpulkan semua blocker. Kalau tidak ada yang menyebut blocker, \
            tulis bagian itu kosong — jangan dikarang.
            """,
        preferredOutput: .indonesian
    )

    static let catatanKlien = NoteTemplate(
        name: "Catatan Klien",
        summary: "Kebutuhan klien, keberatan, komitmen, langkah berikutnya",
        instructions: """
            Susun catatan pertemuan dengan klien:

            ## Konteks
            Siapa yang hadir dan apa tujuan pertemuan.

            ## Kebutuhan Klien
            Apa yang mereka minta atau butuhkan, dengan kutipan langsung bila ada \
            kalimat yang penting.

            ## Keberatan & Kekhawatiran
            Hal yang mereka ragukan, termasuk soal harga atau waktu.

            ## Komitmen
            Apa yang dijanjikan oleh masing-masing pihak, dan oleh siapa.

            ## Langkah Berikutnya
            Tindakan konkret beserta tenggat jika disebutkan.
            """,
        preferredOutput: .indonesian
    )

    static let generalMeeting = NoteTemplate(
        name: "General Meeting",
        summary: "Summary, discussion, decisions, action items",
        instructions: """
            Write up this meeting with the following structure:

            ## Summary
            Two or three sentences on what the meeting was about.

            ## Discussion
            The main points, grouped by topic.

            ## Decisions
            What was actually decided. If something was discussed but left open, \
            put it under "Open Questions" instead — do not invent a conclusion.

            ## Action Items
            A table with columns: Action | Owner | Due.
            Leave Owner or Due blank when the meeting did not say. Do not guess \
            who is responsible.

            ## Open Questions
            Anything still unresolved.
            """,
        preferredOutput: .english
    )

    static let oneOnOne = NoteTemplate(
        name: "1:1",
        summary: "Topics, feedback, follow-ups",
        instructions: """
            Write up this one-on-one:

            ## Topics Discussed
            ## Feedback Exchanged
            ## Follow-ups
            Action items with owners.

            Keep it brief and factual. One-on-ones are often candid — do not \
            editorialise or soften what was said.
            """,
        preferredOutput: .english
    )
}
