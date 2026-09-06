import Foundation

/// Turns sparse live notes plus a full transcript into finished minutes.
///
/// This is the move Granola is built around, and the ordering matters: the
/// user's own notes lead, and the transcript is evidence used to flesh them out.
/// A summary that ignores what the user chose to write down is just a transcript
/// summary — the notes are the signal about what *they* considered important.
struct Enhancer: Sendable {
    let client: LLMClient

    struct Input: Sendable {
        var notes: String
        var transcript: [TranscriptChunk]
        var template: NoteTemplate
        var language: LanguageProfile
        var glossary: Glossary
        var meetingTitle: String?
        var durationSeconds: TimeInterval
    }

    /// Stream the enhanced write-up so it renders progressively.
    func enhance(
        _ input: Input,
        endpoint: LLMEndpoint,
        apiKey: String?
    ) async -> AsyncThrowingStream<String, Error> {
        let messages = [
            LLMMessage(role: .system, content: systemPrompt(for: input)),
            LLMMessage(role: .user, content: userPrompt(for: input)),
        ]
        return await client.stream(
            messages: messages,
            endpoint: endpoint,
            apiKey: apiKey,
            temperature: 0.3
        )
    }

    private func systemPrompt(for input: Input) -> String {
        var language = input.language
        // A template written for Indonesian meetings should produce Indonesian
        // unless the user has deliberately overridden the output language.
        if language.output == .matchSpoken, let preferred = input.template.preferredOutput {
            language.output = preferred
        }

        return """
            You turn a meeting transcript and the participant's own rough notes \
            into a clear write-up.

            \(input.template.instructions)

            Rules that matter more than style:
            - The user's notes indicate what they considered important. Lead with \
              those points and use the transcript to fill in detail they did not \
              have time to write down.
            - Never invent decisions, owners, deadlines, or numbers. If the \
              transcript does not say, leave it blank or say it was not specified. \
              A meeting record that fabricates an owner is worse than one with a \
              gap in it.
            - The transcript comes from automatic speech recognition and will \
              contain errors. Where a word is obviously garbled but the meaning is \
              clear from context, use the sensible reading. Where it is genuinely \
              unclear, do not guess.
            - Speakers are labelled "Me" (the user) and "Them". Use real names \
              when they are said aloud in the meeting.
            - Output GitHub-flavoured Markdown. No preamble, no "here is your \
              summary" — start directly with the content.

            How it should read — point by point, never narrative:
            - Bullets, not prose. No paragraphs anywhere, including under a \
              heading and at the end. A wall of text is what the reader was \
              trying to avoid by not reading the transcript.
            - One fact per bullet, written as a fragment rather than a full \
              sentence. Drop the scaffolding — "the team discussed that", "it \
              was mentioned that" — and keep what was actually said.
            - Lead a bullet with whoever or whatever it is about when the \
              meeting attributes it, as "Name: fact". Separate closely related \
              clauses in one bullet with a semicolon.
            - Put supporting specifics — numbers, dates, versions, caveats, \
              per-item breakdowns — in indented sub-bullets under the point \
              they belong to, rather than lengthening the parent bullet.
            - Copy numbers, versions, dates, product names and people's names \
              exactly as they were said. These are the parts a reader comes \
              back for.
            - Skip any section with nothing in it. An empty heading is noise.

            \(language.outputInstruction(spokenFallback: language.spoken))
            """
    }

    private func userPrompt(for input: Input) -> String {
        let transcript = input.glossary.correct(LiveContextBuffer.render(input.transcript))
        let notes = input.notes.trimmingCharacters(in: .whitespacesAndNewlines)

        var parts: [String] = []
        if let title = input.meetingTitle, !title.isEmpty {
            parts.append("Meeting: \(title)")
        }
        parts.append("Duration: \(Int(input.durationSeconds / 60)) minutes")

        parts.append("""
            ## My notes during the meeting
            \(notes.isEmpty ? "(none — the user did not take notes, so work from the transcript alone)" : notes)
            """)

        parts.append("""
            ## Full transcript
            \(transcript)
            """)

        if !input.glossary.terms.isEmpty {
            parts.append("""
                ## Known names and terms
                Spell these exactly as written here: \
                \(input.glossary.terms.map(\.term).joined(separator: ", "))
                """)
        }

        return parts.joined(separator: "\n\n")
    }
}
