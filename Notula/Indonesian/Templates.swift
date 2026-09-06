import Foundation

/// A summarisation style: what sections the write-up should have and how it
/// should read.
struct NoteTemplate: Codable, Sendable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    /// An emoji shown beside the name, so the picker is scannable at a glance
    /// rather than a column of similar words.
    var icon: String?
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
    ///
    /// All of them are written around headings taken from the meeting's own
    /// topics rather than fixed labels like "Pembahasan". A fixed set of
    /// headings pushes the model towards summarising *about* the meeting in
    /// paragraphs; naming the actual subjects makes it list what was said under
    /// each one, which is the form these notes get read in.
    static let builtIns: [NoteTemplate] = [
        notulenRapat, standupHarian, catatanKlien, generalMeeting, oneOnOne,
    ]

    static let notulenRapat = NoteTemplate(
        name: "Notulen Rapat",
        icon: "📝",
        summary: "Poin per topik, lalu keputusan dan tindak lanjut",
        instructions: """
            Susun notulen sebagai poin-poin per topik.

            Judul bagian (##) adalah topik yang benar-benar dibahas, sesuai \
            urutan rapat — misalnya "Rilis 4.25", "Anggaran Q4", "Rekrutmen \
            Backend". Bukan label generik seperti "Pembahasan" atau "Ringkasan", \
            dan tidak perlu paragraf pembuka.

            Di bawah setiap topik:
            - satu poin untuk satu fakta, diawali nama orang atau tim kalau \
              rapat menyebutkannya: "Rani: inbox-by-scene selesai, masuk 4.25"
            - angka, tanggal, versi, dan rincian per item ditulis sebagai \
              sub-poin di bawah poin induknya
            - frasa singkat, bukan kalimat lengkap

            Setelah semua topik, tambahkan bagian berikut bila ada isinya:

            ## Keputusan
            Satu poin per keputusan. Kalau sesuatu dibahas tapi belum diputuskan, \
            taruh di "Belum Diputuskan" — jangan mengarang kesimpulan.

            ## Tindak Lanjut
            Tabel dengan kolom: Tindakan | PIC | Tenggat.
            Kosongkan PIC atau Tenggat kalau memang tidak disebutkan dalam rapat. \
            Jangan menebak siapa penanggung jawabnya.

            ## Belum Diputuskan
            Hal yang masih menggantung.
            """,
        preferredOutput: .indonesian
    )

    static let standupHarian = NoteTemplate(
        name: "Standup Harian",
        icon: "🧍",
        summary: "Ringkas per orang: kemarin, hari ini, blocker",
        instructions: """
            Ringkas standup ini per orang. Untuk setiap peserta yang berbicara, \
            nama orangnya menjadi judul bagian (##):

            - Kemarin: ...
            - Hari ini: ...
            - Blocker: ... (tulis "tidak ada" kalau memang tidak disebut)

            Rincian teknis — nomor ticket, nama service, angka — ditulis sebagai \
            sub-poin di bawah poin yang bersangkutan.

            Di akhir, tambahkan "## Blocker yang Perlu Perhatian" yang \
            mengumpulkan semua blocker beserta siapa yang terhambat. Kalau tidak \
            ada yang menyebut blocker, lewati bagian itu — jangan dikarang.
            """,
        preferredOutput: .indonesian
    )

    static let catatanKlien = NoteTemplate(
        name: "Catatan Klien",
        icon: "🤝",
        summary: "Kebutuhan klien, keberatan, komitmen, langkah berikutnya",
        instructions: """
            Susun catatan pertemuan dengan klien sebagai poin-poin:

            ## Konteks
            Siapa yang hadir dan apa tujuan pertemuan — satu poin masing-masing.

            ## Kebutuhan Klien
            Apa yang mereka minta atau butuhkan. Kalau ada kalimat penting yang \
            sebaiknya dikutip persis, tulis kutipannya sebagai sub-poin.

            ## Keberatan & Kekhawatiran
            Hal yang mereka ragukan, termasuk soal harga atau waktu.

            ## Komitmen
            Apa yang dijanjikan, oleh siapa, dan kapan.

            ## Langkah Berikutnya
            Tindakan konkret beserta PIC dan tenggat kalau disebutkan.

            Lewati bagian yang tidak ada isinya.
            """,
        preferredOutput: .indonesian
    )

    static let generalMeeting = NoteTemplate(
        name: "General Meeting",
        icon: "📋",
        summary: "Points per topic, then decisions and action items",
        instructions: """
            Write this meeting up as points grouped by topic.

            Section headings (##) are the topics the meeting actually covered, \
            in the order they came up — "Release 4.25", "Q4 Budget", "Backend \
            Hiring". Not generic labels like "Discussion" or "Summary", and no \
            opening paragraph.

            Under each topic:
            - one point per fact, led by the person or team it belongs to when \
              the meeting says: "Rani: inbox-by-scene done, shipped in 4.25"
            - numbers, dates, versions and per-item breakdowns go in sub-points \
              under the point they belong to
            - fragments, not full sentences

            After the topics, add these sections when there is anything to put \
            in them:

            ## Decisions
            One point per decision. If something was discussed but left open, \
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
        icon: "👥",
        summary: "Topics, feedback, follow-ups",
        instructions: """
            Write up this one-on-one as points, with a ## heading per topic \
            discussed, then:

            ## Feedback
            Given and received, attributed to whoever said it.

            ## Follow-ups
            Action items with owners and dates where they were stated.

            Keep it brief and factual — fragments, not sentences. One-on-ones \
            are often candid: do not editorialise or soften what was said, and \
            do not smooth it into a narrative.
            """,
        preferredOutput: .english
    )
}
