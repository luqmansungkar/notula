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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("""
                Names, products and jargon that transcription tends to get wrong. \
                These bias the transcriber and are also corrected afterwards, so \
                they survive even when biasing is ignored.
                """)
            .font(.callout)
            .foregroundStyle(.secondary)

            HStack {
                TextField("Add a term…", text: $newTerm)
                    .onSubmit(add)
                Button("Add", action: add).disabled(newTerm.isEmpty)
            }

            Table(terms) {
                TableColumn("Term", value: \.term)
                TableColumn("Also heard as") { term in
                    Text(term.variants.joined(separator: ", "))
                }
            }
        }
        .padding()
    }

    private func add() {
        let trimmed = newTerm.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        terms.append(GlossaryTerm(term: trimmed))
        newTerm = ""
    }
}
