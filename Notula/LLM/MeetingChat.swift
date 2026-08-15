import Foundation
import Observation

/// One turn in the mid-meeting conversation.
struct ChatMessage: Identifiable, Sendable, Codable {
    enum Kind: String, Sendable, Codable {
        case question
        case answer
        /// A catch-up, rendered differently in the UI because it was not a
        /// typed question.
        case catchUp
    }

    var id: UUID = UUID()
    var kind: Kind
    var text: String
    var createdAt: Date = Date()
    /// Meeting-clock position this message refers to, for scroll-to-context.
    var transcriptTime: TimeInterval?
}

/// Answers questions about a meeting that is still running.
///
/// Deliberately decoupled from the audio path: it reads an immutable snapshot of
/// `LiveContextBuffer` and never blocks it. Dropping an answer is an
/// inconvenience; dropping audio is data loss, so the pipeline always wins.
@MainActor
@Observable
final class MeetingChat {
    private(set) var messages: [ChatMessage] = []
    private(set) var isAnswering = false
    private(set) var lastError: String?

    private let buffer: LiveContextBuffer
    private let client: LLMClient
    private var endpoint: LLMEndpoint
    private var apiKey: String?
    private var language: LanguageProfile
    private var answerTask: Task<Void, Never>?

    init(
        buffer: LiveContextBuffer,
        client: LLMClient,
        endpoint: LLMEndpoint,
        apiKey: String?,
        language: LanguageProfile
    ) {
        self.buffer = buffer
        self.client = client
        self.endpoint = endpoint
        self.apiKey = apiKey
        self.language = language
    }

    func updateModel(endpoint: LLMEndpoint, apiKey: String?) {
        self.endpoint = endpoint
        self.apiKey = apiKey
    }

    // MARK: - Catch-up

    /// "What did I miss?" — the reason this feature exists.
    ///
    /// Scoped to what the user actually missed rather than the whole meeting,
    /// because the question is asked mid-call with someone waiting for an answer.
    func catchUp() {
        guard !isAnswering else { return }
        answerTask = Task { [weak self] in
            guard let self else { return }
            guard let (missed, leadIn) = await self.buffer.missedSinceLastSeen() else {
                self.append(ChatMessage(kind: .catchUp, text: Self.nothingMissed(self.language)))
                return
            }

            let context = """
                \(leadIn.isEmpty ? "" : "Context just before you stopped following:\n\(LiveContextBuffer.render(leadIn))\n\n")\
                What was said while you were away:
                \(LiveContextBuffer.render(missed))
                """

            await self.run(
                kind: .catchUp,
                system: Self.catchUpSystemPrompt(self.language),
                user: context,
                transcriptTime: missed.first?.startTime
            )
            await self.buffer.markCaughtUp()
        }
    }

    // MARK: - Free-form questions

    func ask(_ question: String) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isAnswering else { return }

        append(ChatMessage(kind: .question, text: trimmed))
        answerTask = Task { [weak self] in
            guard let self else { return }
            let context = await self.buffer.promptContext()
            await self.run(
                kind: .answer,
                system: Self.questionSystemPrompt(self.language),
                user: """
                    Meeting so far:
                    \(context)

                    Question: \(trimmed)
                    """,
                transcriptTime: nil
            )
        }
    }

    func cancel() {
        answerTask?.cancel()
        answerTask = nil
        isAnswering = false
    }

    // MARK: - Streaming

    private func run(kind: ChatMessage.Kind, system: String, user: String, transcriptTime: TimeInterval?) async {
        isAnswering = true
        lastError = nil
        defer { isAnswering = false }

        var message = ChatMessage(kind: kind, text: "", transcriptTime: transcriptTime)
        append(message)

        do {
            let stream = await client.stream(
                messages: [
                    LLMMessage(role: .system, content: system),
                    LLMMessage(role: .user, content: user),
                ],
                endpoint: endpoint,
                apiKey: apiKey,
                temperature: 0.2
            )
            for try await delta in stream {
                if Task.isCancelled { return }
                message.text += delta
                replaceLast(with: message)
            }
        } catch {
            lastError = error.localizedDescription
            message.text = message.text.isEmpty ? "—" : message.text
            replaceLast(with: message)
        }
    }

    private func append(_ message: ChatMessage) {
        messages.append(message)
    }

    private func replaceLast(with message: ChatMessage) {
        guard let index = messages.lastIndex(where: { $0.id == message.id }) else { return }
        messages[index] = message
    }

    // MARK: - Compaction

    /// Fold an older stretch of transcript into the running summary.
    ///
    /// Uses the same endpoint as chat but is not a chat turn — it never appears
    /// in `messages`. Throwing rather than swallowing errors is deliberate: the
    /// caller must know it failed so it can keep the verbatim chunks instead of
    /// discarding them for a summary that does not exist.
    func summariseForCompaction(existing: String, newText: String) async throws -> String {
        let system = """
            You maintain a running summary of a meeting that is still in progress.

            Merge the new transcript excerpt into the existing summary. Preserve \
            decisions, commitments, names, numbers and dates exactly. Drop small \
            talk and repetition. The result must stand alone as the record of \
            everything before the recent transcript, so do not refer to "the \
            excerpt" or "the summary" — just state what happened.

            Keep it under 400 words. Plain prose or short bullets, no headings.

            \(language.outputInstruction(spokenFallback: language.spoken))
            """

        let user = """
            Existing summary:
            \(existing.isEmpty ? "(nothing yet — this is the first compaction)" : existing)

            New transcript to fold in:
            \(newText)
            """

        return try await client.complete(
            messages: [
                LLMMessage(role: .system, content: system),
                LLMMessage(role: .user, content: user),
            ],
            endpoint: endpoint,
            apiKey: apiKey,
            temperature: 0.1
        )
    }

    // MARK: - Prompts

    private static func catchUpSystemPrompt(_ language: LanguageProfile) -> String {
        """
        You are helping someone who stepped away from a live meeting and needs to \
        rejoin it right now, mid-conversation. Someone may be waiting for them to \
        respond.

        Summarise only what they missed, in at most four short bullet points. Lead \
        with anything directed at them, any question asked of them, and any decision \
        made. Skip pleasantries and filler. If a name is mentioned, keep it.

        Be brief enough to read in five seconds. Do not preamble, do not apologise, \
        and do not restate the question.

        \(language.outputInstruction(spokenFallback: language.spoken))
        """
    }

    private static func questionSystemPrompt(_ language: LanguageProfile) -> String {
        """
        You answer questions about a meeting that is still in progress, using only \
        the transcript provided. If the transcript does not contain the answer, say \
        so plainly rather than guessing — a confident wrong answer during a live \
        call is worse than an honest gap.

        Be concise. Quote the relevant line when it helps.

        \(language.outputInstruction(spokenFallback: language.spoken))
        """
    }

    private static func nothingMissed(_ language: LanguageProfile) -> String {
        switch language.output {
        case .english: "Nothing new since you last checked."
        default: "Belum ada yang terlewat sejak terakhir kamu cek."
        }
    }
}
