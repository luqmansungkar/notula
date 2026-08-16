import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            TranscriptionSettings()
                .tabItem { Label("Transcription", systemImage: "waveform") }
            LanguageSettings()
                .tabItem { Label("Language", systemImage: "character.bubble") }
            ModelSettings()
                .tabItem { Label("Models", systemImage: "brain") }
            GlossarySettings()
                .tabItem { Label("Glossary", systemImage: "textformat.abc") }
        }
        .frame(width: 620, height: 460)
    }
}

// MARK: - Transcription

struct TranscriptionSettings: View {
    @State private var settings = AppSettings.shared
    @State private var apiKeyDraft = ""

    var body: some View {
        Form {
            Section {
                Picker("Engine", selection: $settings.engine) {
                    ForEach(EngineChoice.allCases) { choice in
                        Text(choice.displayName).tag(choice)
                    }
                }
                Text(settings.engine.guidance)
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if !settings.engine.supportsLiveQA {
                    Label(
                        "This engine returns text only after recording stops, so \"What did I miss?\" is unavailable during meetings.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.callout)
                    .foregroundStyle(.orange)
                }
            }

            if settings.engine == .whisperKit {
                Section("Model") {
                    Picker("Whisper model", selection: $settings.whisperModel) {
                        ForEach(WhisperModels.available, id: \.self) { model in
                            Text(WhisperModels.displayName(model)).tag(model)
                        }
                    }
                    Text(WhisperModels.guidance(settings.whisperModel))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            if let account = settings.engine.keychainAccount {
                Section("API key") {
                    SecureField("API key", text: $apiKeyDraft)
                        .onSubmit { settings.setAPIKey(apiKeyDraft, for: account) }
                    HStack {
                        Button("Save") { settings.setAPIKey(apiKeyDraft, for: account) }
                            .disabled(apiKeyDraft.isEmpty)
                        if settings.hasAPIKey(for: account) {
                            Label("Key stored in Keychain", systemImage: "checkmark.seal")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }
                    if settings.engine == .openAICompatible {
                        TextField("Base URL", text: $settings.customSTTBaseURL)
                    }
                }
            }
        }
        .formStyle(.grouped)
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
