import Foundation

/// Names a meeting from what was actually said.
///
/// Recordings are created as "Sunday 08:58", which is enough to tell them apart
/// while one is running and useless a week later when you are looking for the
/// conversation about pricing. A title drawn from the content is what makes the
/// meeting list navigable at all.
struct TitleGenerator: Sendable {
    let client: LLMClient

    func title(
        notes: String,
        transcript: [TranscriptChunk],
        language: LanguageProfile,
        endpoint: LLMEndpoint,
        apiKey: String?
    ) async -> String? {
        // The opening minutes carry the agenda; the rest rarely changes what the
        // meeting was about, and sending an hour of transcript to name it is
        // waste.
        let opening = transcript.prefix(60)
        guard !opening.isEmpty || !notes.isEmpty else { return nil }

        let system = """
            You name meetings. Reply with the title only — no quotes, no \
            punctuation at the end, no preamble.

            Five words at most. Name the specific subject, not the format: \
            "Roblox campaign & country redirection" is useful, "Weekly Meeting" \
            and "Team Discussion" are not. If several topics came up, name the \
            one that took the most time.

            \(language.outputInstruction(spokenFallback: language.spoken))
            """

        let body = """
            \(notes.isEmpty ? "" : "Participant's notes:\n\(notes)\n\n")\
            Opening of the transcript:
            \(LiveContextBuffer.render(Array(opening)))
            """

        guard let raw = try? await client.complete(
            messages: [
                LLMMessage(role: .system, content: system),
                LLMMessage(role: .user, content: body),
            ],
            endpoint: endpoint,
            apiKey: apiKey,
            temperature: 0.3
        ) else { return nil }

        return Self.tidy(raw)
    }

    /// Models like to wrap titles in quotes or add a trailing full stop.
    static func tidy(_ raw: String) -> String? {
        var title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Take the first line only, in case it explains itself afterwards.
        title = title.split(separator: "\n").first.map(String.init) ?? title
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’ "))
        while let last = title.last, ".!,;:".contains(last) { title.removeLast() }
        title = title.trimmingCharacters(in: .whitespaces)

        guard !title.isEmpty, title.count <= 80 else { return nil }
        return title
    }
}
