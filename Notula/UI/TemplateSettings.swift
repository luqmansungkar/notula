import SwiftUI

/// Add, edit and delete the write-up templates, and choose which one new
/// meetings use.
///
/// A template is just a prompt fragment, so this is the one place in the app
/// where the user can change what the model is actually asked to do. Editing is
/// live rather than modal: the meeting picker reads the same list, so a change
/// here is one "Write Up Again" away from being visible on a real meeting.
struct TemplateSettings: View {
    let recorder: RecordingCoordinator

    @State private var settings = AppSettings.shared
    @State private var selection: NoteTemplate.ID?

    private var templates: [NoteTemplate] { recorder.templates }
    private var selected: NoteTemplate? { templates.first { $0.id == selection } }

    var body: some View {
        HSplitView {
            list
                .frame(minWidth: 200, maxWidth: 260)

            Group {
                if let selected {
                    TemplateEditor(template: selected) { recorder.save($0) }
                        .id(selected.id)
                } else {
                    ContentUnavailableView(
                        "No template selected",
                        systemImage: "doc.text",
                        description: Text("Pick one to edit what the model is asked to write.")
                    )
                }
            }
            .frame(minWidth: 320, maxWidth: .infinity)
        }
        .task {
            recorder.reloadTemplates()
            if selection == nil { selection = defaultTemplate?.id }
        }
    }

    private var defaultTemplate: NoteTemplate? {
        templates.first { $0.id == settings.defaultTemplateID }
            ?? templates.first { $0.name == NoteTemplate.notulenRapat.name }
            ?? templates.first
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(templates, selection: $selection) { template in
                HStack(spacing: 8) {
                    Text(template.icon ?? "📄")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(template.name)
                        Text(template.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    // The default is the one every new meeting gets, so it is
                    // worth being able to see at a glance which that is.
                    if template.id == defaultTemplate?.id {
                        Image(systemName: "star.fill")
                            .foregroundStyle(.secondary)
                            .help("New meetings use this template")
                    }
                }
                .tag(template.id)
            }

            Divider()

            HStack(spacing: 4) {
                Button("New template", systemImage: "plus", action: addTemplate)
                    .labelStyle(.iconOnly)
                    .help("Add a template")

                Button("Duplicate", systemImage: "doc.on.doc") {
                    guard let selected else { return }
                    var copy = selected
                    copy.id = UUID()
                    copy.name = "\(selected.name) copy"
                    copy.isBuiltIn = false
                    recorder.save(copy)
                    selection = copy.id
                }
                .labelStyle(.iconOnly)
                .disabled(selected == nil)
                .help("Copy this template as a starting point")

                Button("Delete", systemImage: "minus", role: .destructive) {
                    guard let selected else { return }
                    recorder.delete(selected)
                    selection = defaultTemplate?.id
                }
                .labelStyle(.iconOnly)
                .disabled(selected == nil || templates.count <= 1)
                .help("Delete this template")

                Spacer()

                Button("Use by default") {
                    settings.defaultTemplateID = selection
                }
                .disabled(selected == nil || selected?.id == settings.defaultTemplateID)
                .help("New meetings will be written up with this template")
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }

    private func addTemplate() {
        let template = NoteTemplate(
            name: "New template",
            icon: "📄",
            summary: "",
            instructions: NoteTemplate.starterInstructions,
            preferredOutput: nil,
            isBuiltIn: false
        )
        recorder.save(template)
        selection = template.id
    }
}

/// The editor for one template.
///
/// Edits are held locally and written on change rather than on a Save button,
/// which is the macOS convention for a settings pane — but see `commit`: an
/// edit to a shipped template has to clear `isBuiltIn`, or the next launch
/// silently overwrites it with the shipped wording again.
private struct TemplateEditor: View {
    let template: NoteTemplate
    let save: (NoteTemplate) -> Void

    @State private var draft: NoteTemplate

    init(template: NoteTemplate, save: @escaping (NoteTemplate) -> Void) {
        self.template = template
        self.save = save
        _draft = State(initialValue: template)
    }

    var body: some View {
        Form {
            Section {
                TextField("Icon", text: Binding(
                    get: { draft.icon ?? "" },
                    set: { draft.icon = $0.isEmpty ? nil : String($0.prefix(2)) }
                ))
                .frame(width: 60)

                TextField("Name", text: $draft.name)
                TextField("Description", text: $draft.summary, prompt: Text("Shown under the name"))

                Picker("Write in", selection: $draft.preferredOutput) {
                    Text("Follow the meeting's setting").tag(LanguageProfile.OutputLanguage?.none)
                    Text("Bahasa Indonesia").tag(LanguageProfile.OutputLanguage?.some(.indonesian))
                    Text("English").tag(LanguageProfile.OutputLanguage?.some(.english))
                }
            }

            Section {
                TextEditor(text: $draft.instructions)
                    .font(.system(.callout, design: .monospaced))
                    .frame(minHeight: 200)
            } header: {
                Text("Instructions")
            } footer: {
                Text("""
                    Sent to the model as part of the prompt. Describe the \
                    sections you want and what goes in them. The shared rules — \
                    points rather than paragraphs, never inventing an owner or a \
                    date, keeping English technical terms — are added \
                    automatically, so this only needs to cover the structure.
                    """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            if template.isBuiltIn {
                Label(
                    "Editing a built-in template makes it your own copy. It will stop being updated when Notula ships a better version.",
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: draft) { _, _ in commit() }
    }

    private func commit() {
        guard draft != template else { return }
        var edited = draft
        // The flag is the only thing standing between a user's wording and
        // `syncBuiltInTemplates` writing the shipped text back over it on the
        // next launch. Clearing it here is what makes an edited built-in stick.
        edited.isBuiltIn = false
        save(edited)
    }
}

extension NoteTemplate {
    /// What a brand-new template starts as: the shape rather than a blank box,
    /// because an empty prompt produces a write-up with no structure at all and
    /// gives the user nothing to react to.
    static let starterInstructions = """
        Write this meeting up as points grouped by topic.

        Section headings (##) are the topics the meeting actually covered, in \
        the order they came up.

        Under each topic:
        - one point per fact, led by the person it belongs to when the meeting says
        - numbers, dates and specifics in sub-points underneath
        - fragments, not full sentences

        ## Action Items
        A table with columns: Action | Owner | Due.
        """
}
