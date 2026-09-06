import SwiftUI

struct SettingsView: View {
    let recorder: RecordingCoordinator

    var body: some View {
        TabView {
            TranscriptionSettings()
                .tabItem { Label("Transcription", systemImage: "waveform") }
            LanguageSettings()
                .tabItem { Label("Language", systemImage: "character.bubble") }
            ModelSettings()
                .tabItem { Label("Models", systemImage: "brain") }
            TemplateSettings(recorder: recorder)
                .tabItem { Label("Templates", systemImage: "doc.text") }
            GlossarySettings()
                .tabItem { Label("Glossary", systemImage: "textformat.abc") }
        }
        // Taller than the other panes strictly need, because the template
        // editor holds a prompt: a four-line box makes editing one miserable.
        .frame(width: 700, height: 560)
    }
}

// MARK: - Transcription

struct TranscriptionSettings: View {
    @State private var settings = AppSettings.shared
    @State private var apiKeyDraft = ""

    var body: some View {
        Form {
            Section {
                Picker("Engine", selection: $settings.liveEngine) {
                    ForEach(EngineChoice.allCases) { choice in
                        Text(choice.displayName).tag(choice)
                    }
                }
                Text(settings.liveEngine.guidance)
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if !settings.liveEngine.supportsLiveQA {
                    Label(
                        "This engine returns text only after recording stops, so \"What did I miss?\" is unavailable during meetings.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.callout)
                    .foregroundStyle(.orange)
                }

                if settings.liveEngine == .whisperKit {
                    Picker("Whisper model", selection: $settings.whisperModel) {
                        ForEach(WhisperModels.available, id: \.self) { model in
                            Text(WhisperModels.displayName(model)).tag(model)
                        }
                    }
                    Text(WhisperModels.guidance(settings.whisperModel))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("While recording")
            } footer: {
                Text("""
                    Produces the transcript you watch during the meeting and the \
                    one \"What did I miss?\" reads. Speed matters more than \
                    perfection here.
                    """)
                .font(.callout)
            }

            Section {
                Toggle("Re-transcribe when recording stops", isOn: $settings.finalPassEnabled)

                if settings.finalPassEnabled {
                    Picker("Final model", selection: $settings.finalPassEngine) {
                        ForEach(settings.availableFinalPassEngines) { choice in
                            Text(choice.displayName).tag(choice)
                        }
                    }
                    Text(settings.finalPassEngine.finalPassGuidance)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("After recording")
            } footer: {
                Text("""
                    Live transcription sends audio one utterance at a time, so \
                    each is transcribed with no surrounding conversation. \
                    Transcribing the finished recording in one pass restores \
                    that context — mainly consistent spelling of names and \
                    better sentence boundaries. This version is what gets saved \
                    and summarised.

                    A common setup is a local live transcript with an accurate \
                    cloud final pass: instant during the meeting, free while it \
                    runs, and only paying the cloud once.
                    """)
                .font(.callout)
            }

            Section("Cost") {
                LabeledContent("Estimated") {
                    Text(settings.estimatedCostPerHourUSD == 0
                         ? "Free — nothing leaves this Mac"
                         : String(format: "$%.2f per hour of meeting", settings.estimatedCostPerHourUSD))
                        .foregroundStyle(settings.estimatedCostPerHourUSD == 0 ? .green : .primary)
                }
                if settings.finalPassEnabled,
                   settings.liveEngine.costPerHourUSD > 0,
                   settings.finalPassEngine.costPerHourUSD > 0 {
                    Label(
                        "Both passes use a paid engine, so every meeting is transcribed twice at full price. Using the local engine live avoids that.",
                        systemImage: "info.circle"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }

            ForEach(neededKeys, id: \.self) { account in
                Section("API key — \(account)") {
                    SecureField("API key", text: $apiKeyDraft)
                    HStack {
                        Button("Save") {
                            settings.setAPIKey(apiKeyDraft, for: account)
                            apiKeyDraft = ""
                        }
                        .disabled(apiKeyDraft.isEmpty)
                        if settings.hasAPIKey(for: account) {
                            Label("Stored in Keychain", systemImage: "checkmark.seal")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }
                }
            }

            if settings.liveEngine == .openAICompatible || settings.finalPassEngine == .openAICompatible {
                Section("Custom endpoint") {
                    TextField("Base URL", text: $settings.customSTTBaseURL)
                }
            }
        }
        .formStyle(.grouped)
    }

    /// Keys actually required by the current configuration, so the pane does not
    /// ask for credentials the user has no need to provide.
    private var neededKeys: [String] {
        var accounts: [String] = []
        if let a = settings.liveEngine.keychainAccount { accounts.append(a) }
        if settings.finalPassEnabled, let a = settings.finalPassEngine.keychainAccount,
           !accounts.contains(a) { accounts.append(a) }
        return accounts
    }
}

// MARK: - Language

struct LanguageSettings: View {
    @State private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("Spoken language") {
                Picker("Meetings are in", selection: $settings.language.spoken) {
                    ForEach(TranscriptionLanguage.allCases, id: \.self) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                Text("""
                    Auto-detect is not recommended. Whisper decides the language \
                    from roughly the first 30 seconds, so a meeting that opens \
                    with English small talk can end up transcribed as English \
                    throughout. Forcing the language avoids that entirely.
                    """)
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            Section("Written notes") {
                Picker("Write notes in", selection: $settings.language.output) {
                    ForEach(LanguageProfile.OutputLanguage.allCases, id: \.self) { language in
                        Text(language.displayName).tag(language)
                    }
                }

                Toggle("Keep English technical terms", isOn: $settings.language.preserveTechnicalTerms)
                Text("""
                    Leaves words like "deploy", "staging" and "pull request" as \
                    spoken instead of translating them. Without this, summaries \
                    come back with phrases no engineer actually says.
                    """)
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Models

struct ModelSettings: View {
    @State private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                EndpointEditor(endpoint: $settings.enhancementEndpoint)
            } header: {
                Text("Write-up model")
            } footer: {
                Text("""
                    Used once, at the end of a meeting. Quality matters more than \
                    speed here. Frontier models handle Bahasa Indonesia \
                    noticeably better than small local ones; among local models, \
                    prefer the Qwen family at a given size.
                    """)
                .font(.callout)
            }

            Section {
                EndpointEditor(endpoint: $settings.liveEndpoint)
            } header: {
                Text("Live answer model")
            } footer: {
                Text("""
                    Used for "What did I miss?" and questions during a meeting. \
                    Latency matters more than depth — someone on the call is \
                    waiting. A fast small model usually beats a slow strong one here.
                    """)
                .font(.callout)
            }
        }
        .formStyle(.grouped)
    }
}

struct EndpointEditor: View {
    @Binding var endpoint: LLMEndpoint
    @State private var keyDraft = ""

    var body: some View {
        TextField("Name", text: $endpoint.name)
        TextField("Base URL", value: $endpoint.baseURL, format: .url)
        TextField("Model", text: $endpoint.model)

        if !endpoint.isLocal, let account = endpoint.keychainAccount {
            SecureField("API key", text: $keyDraft)
                .onSubmit { try? KeychainStore.set(keyDraft, for: account) }
        }

        HStack(spacing: 12) {
            Button("OpenRouter") { endpoint = .openRouter }
            Button("Ollama (local)") { endpoint = .ollama }
        }
        .buttonStyle(.link)
        .font(.callout)
    }
}

// MARK: - Glossary

struct GlossarySettings: View {
    @State private var terms: [GlossaryTerm] = []
    @State private var newTerm = ""
    @State private var newVariants = ""
    @State private var selection: GlossaryTerm.ID?

    private let store = MeetingStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("""
                Names, products and jargon that transcription gets wrong. These \
                are sent to the transcriber as bias terms and applied again as a \
                correction afterwards, so they survive even when biasing is \
                ignored. This is the single most effective setting for accuracy \
                on Indonesian meetings — the surrounding sentence is usually \
                fine; it is the proper nouns that break.
                """)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                TextField("Term, e.g. GoGoGo", text: $newTerm)
                    .onSubmit(add)
                TextField("Also heard as (comma separated)", text: $newVariants)
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(newTerm.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            Table(terms, selection: $selection) {
                TableColumn("Term") { Text($0.term) }
                TableColumn("Also heard as") { term in
                    Text(term.variants.joined(separator: ", "))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 180)

            HStack {
                Button("Remove", role: .destructive, action: removeSelected)
                    .disabled(selection == nil)
                Spacer()
                Text("\(terms.count) terms")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .task { reload() }
    }

    private func reload() {
        terms = ((try? store.glossary()) ?? Glossary()).terms.sorted { $0.term < $1.term }
    }

    private func add() {
        let trimmed = newTerm.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let variants = newVariants
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // Persisted immediately. An earlier version kept these in view state
        // only, so every term the user typed was discarded when the window
        // closed — silently turning the most effective accuracy setting in the
        // app into a no-op.
        try? store.save(GlossaryTerm(term: trimmed, variants: variants))
        newTerm = ""
        newVariants = ""
        reload()
    }

    private func removeSelected() {
        guard let id = selection, let term = terms.first(where: { $0.id == id }) else { return }
        try? store.delete(term)
        selection = nil
        reload()
    }
}
