//
//  StoryImportView.swift
//  DrawThingsStudio
//
//  "New Comic from Story…" — paste a story (+ optional lorebook), let the LLM draft
//  characters/settings/chapters/panels, review/edit the draft, then create a Story Studio project.
//

import SwiftUI
import SwiftData
import Combine

// MARK: - View Model

@MainActor
final class StoryImportViewModel: ObservableObject {
    enum Phase {
        case input
        case running(done: Int, total: Int)
        case review(ImportDraft)
        case failed(String)
    }

    static let artStylePresets = [
        "Manga, black and white ink, screentone",
        "Western comic, bold inks, flat colors",
        "Graphic novel, painted",
        "Webtoon, clean lineart, soft colors"
    ]

    @Published var storyText = ""
    @Published var lorebookText = ""
    @Published var projectName = ""
    @Published var artStyle = StoryImportViewModel.artStylePresets[0]
    @Published var phase: Phase = .input
    /// Chapter currently being re-run (phase stays `.review`).
    @Published var rerunningChapterID: UUID?
    /// Non-fatal error from a chapter re-run.
    @Published var rerunError: String?

    private var task: Task<Void, Never>?
    private let llmFactory: @MainActor () -> any LLMProvider

    init(llmFactory: @escaping @MainActor () -> any LLMProvider = { AppSettings.shared.createLLMClient() }) {
        self.llmFactory = llmFactory
    }

    var canRun: Bool {
        !storyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isBusy: Bool {
        if case .running = phase { return true }
        return rerunningChapterID != nil
    }

    /// The editable draft while in `.review`; nil otherwise.
    var draft: ImportDraft? {
        get { if case .review(let d) = phase { return d } else { return nil } }
        set { if let v = newValue { phase = .review(v) } }
    }

    // MARK: Run / cancel

    func run() {
        guard canRun, task == nil else { return }
        let importer = StoryImporter(llm: llmFactory())
        let story = storyText
        let lore = lorebookText.trimmingCharacters(in: .whitespacesAndNewlines)
        let style = artStyle
        phase = .running(done: 0, total: 1)
        task = Task { [weak self] in
            do {
                let result = try await importer.importStory(story, lorebook: lore.isEmpty ? nil : lore, artStyle: style) { done, total in
                    guard !Task.isCancelled else { return }
                    self?.phase = .running(done: done, total: total)
                }
                guard !Task.isCancelled else { return }
                self?.phase = .review(result)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self?.phase = .failed(error.localizedDescription)
            }
            self?.task = nil
        }
    }

    func rerunChapter(id: UUID) {
        guard task == nil, let current = draft, let chapter = current.chapters.first(where: { $0.id == id }) else { return }
        let importer = StoryImporter(llm: llmFactory())
        let style = artStyle
        rerunningChapterID = id
        rerunError = nil
        task = Task { [weak self] in
            do {
                let fresh = try await importer.breakdown(chapterTitle: chapter.title, text: chapter.sourceText,
                                                         characters: current.characters, settings: current.settings,
                                                         artStyle: style)
                guard !Task.isCancelled, let self else { return }
                if var d = self.draft, let idx = d.chapters.firstIndex(where: { $0.id == id }) {
                    d.chapters[idx].panels = fresh.panels
                    self.draft = d
                }
            } catch {
                if !Task.isCancelled && !(error is CancellationError) {
                    self?.rerunError = error.localizedDescription
                }
            }
            self?.rerunningChapterID = nil
            self?.task = nil
        }
    }

    /// Cancels the in-flight task. A full run returns to `.input`; a chapter re-run keeps the draft.
    func cancel() {
        task?.cancel()
        task = nil
        if rerunningChapterID != nil {
            rerunningChapterID = nil
        } else if case .running = phase {
            phase = .input
        }
    }

    func startOver() {
        cancel()
        phase = .input
    }

    // MARK: Draft editing

    func mergeCharacter(_ from: UUID, into: UUID) {
        guard from != into, var d = draft,
              let source = d.characters.first(where: { $0.id == from }),
              let target = d.characters.first(where: { $0.id == into }) else { return }
        func same(_ a: String, _ b: String) -> Bool {
            a.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(b.trimmingCharacters(in: .whitespaces)) == .orderedSame
        }
        for ci in d.chapters.indices {
            for pi in d.chapters[ci].panels.indices {
                var panel = d.chapters[ci].panels[pi]
                var names: [String] = []
                for n in panel.characters {
                    let mapped = same(n, source.name) ? target.name : n
                    if !names.contains(where: { same($0, mapped) }) { names.append(mapped) }
                }
                panel.characters = names
                for di in panel.dialogue.indices where same(panel.dialogue[di].speaker, source.name) {
                    panel.dialogue[di].speaker = target.name
                }
                d.chapters[ci].panels[pi] = panel
            }
        }
        d.characters.removeAll { $0.id == from }
        draft = d
    }

    private static func same(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return a.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(b.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    /// Renames a character and rewrites panel `characters` and dialogue `speaker` that referenced the old name.
    func renameCharacter(id: UUID, to newName: String) {
        guard var d = draft, let idx = d.characters.firstIndex(where: { $0.id == id }) else { return }
        let old = d.characters[idx].name
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, old != trimmed else { return }
        for ci in d.chapters.indices {
            for pi in d.chapters[ci].panels.indices {
                for n in d.chapters[ci].panels[pi].characters.indices where Self.same(d.chapters[ci].panels[pi].characters[n], old) {
                    d.chapters[ci].panels[pi].characters[n] = trimmed
                }
                for di in d.chapters[ci].panels[pi].dialogue.indices where Self.same(d.chapters[ci].panels[pi].dialogue[di].speaker, old) {
                    d.chapters[ci].panels[pi].dialogue[di].speaker = trimmed
                }
            }
        }
        d.characters[idx].name = trimmed
        draft = d
    }

    /// Renames a setting and rewrites panel `setting` references to the old name.
    func renameSetting(id: UUID, to newName: String) {
        guard var d = draft, let idx = d.settings.firstIndex(where: { $0.id == id }) else { return }
        let old = d.settings[idx].name
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, old != trimmed else { return }
        for ci in d.chapters.indices {
            for pi in d.chapters[ci].panels.indices where Self.same(d.chapters[ci].panels[pi].setting, old) {
                d.chapters[ci].panels[pi].setting = trimmed
            }
        }
        d.settings[idx].name = trimmed
        draft = d
    }

    /// Deletes a character and removes it from panel `characters`. Dialogue lines are kept; their
    /// speaker names stay as-is (they become unmatched speakers).
    func deleteCharacter(id: UUID) {
        guard var d = draft, let c = d.characters.first(where: { $0.id == id }) else { return }
        for ci in d.chapters.indices {
            for pi in d.chapters[ci].panels.indices {
                d.chapters[ci].panels[pi].characters.removeAll { Self.same($0, c.name) }
            }
        }
        d.characters.removeAll { $0.id == id }
        draft = d
    }

    func deletePanel(chapterID: UUID, panelID: UUID) {
        guard !isBusy else { return }
        guard var d = draft, let ci = d.chapters.firstIndex(where: { $0.id == chapterID }) else { return }
        d.chapters[ci].panels.removeAll { $0.id == panelID }
        draft = d
    }

    // MARK: Create

    /// Builds the project in `context`. Defaults come from a preset (applied after creation) or an existing project.
    /// Mapping a `ModelConfig` onto a transient `StoryProject` is awkward (it is a SwiftData model), so for a
    /// preset the project is created with `defaults: nil` and the preset's model/sampler/steps/guidance/shift/size
    /// are then applied to it, exactly like ProjectSettingsSheet.loadPreset.
    @discardableResult
    func create(in context: ModelContext, preset: ModelConfig? = nil, defaultsProject: StoryProject? = nil) -> StoryProject? {
        guard let d = draft else { return nil }
        let name = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        let project = d.makeProject(name: name.isEmpty ? "Untitled Comic" : name,
                                    artStyle: artStyle,
                                    defaults: preset == nil ? defaultsProject : nil,
                                    in: context)
        if let config = preset {
            project.baseModelName = config.modelName
            project.outputWidth = config.width
            project.outputHeight = config.height
            project.baseSteps = config.steps
            project.baseGuidanceScale = config.guidanceScale
            project.baseSampler = config.samplerName
            if let shift = config.shift { project.baseShift = shift }
        }
        try? context.save()
        return project
    }
}

// MARK: - Sheet

struct StoryImportSheet: View {
    @StateObject private var vm = StoryImportViewModel()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ModelConfig.name) private var modelConfigs: [ModelConfig]
    @Query(sort: \StoryProject.modifiedAt, order: .reverse) private var projects: [StoryProject]

    /// Called after the project is created (caller opens it in Story Studio).
    let onCreated: (StoryProject) -> Void

    /// "" = app defaults, "preset:<uuid>", "project:<uuid>"
    @State private var defaultsChoice = ""

    var body: some View {
        VStack(spacing: 16) {
            Text("New Comic from Story")
                .font(.title2).fontWeight(.semibold)

            switch vm.phase {
            case .input, .failed:
                inputForm
            case .running(let done, let total):
                runningView(done: done, total: total)
            case .review:
                reviewView
            }
        }
        .padding(24)
        .frame(width: 760, height: 680)
        .neuBackground()
        .onDisappear { vm.cancel() }
    }

    // MARK: Input

    private var inputForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Story").font(.headline)
                TextEditor(text: $vm.storyText)
                    .font(.body)
                    .frame(minHeight: 200)
                    .padding(4)
                    .background(Color.neuSurface)
                    .cornerRadius(6)
                    .accessibilityIdentifier("storyImport.storyText")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Lorebook (optional)").font(.headline)
                TextEditor(text: $vm.lorebookText)
                    .font(.body)
                    .frame(height: 90)
                    .padding(4)
                    .background(Color.neuSurface)
                    .cornerRadius(6)
                    .accessibilityIdentifier("storyImport.lorebookText")
            }
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Project Name").font(.headline)
                    TextField("My Comic", text: $vm.projectName)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("storyImport.projectName")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Art Style").font(.headline)
                    HStack {
                        TextField("Art style", text: $vm.artStyle)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("storyImport.artStyle")
                        Menu {
                            ForEach(StoryImportViewModel.artStylePresets, id: \.self) { style in
                                Button(style) { vm.artStyle = style }
                            }
                        } label: { Image(systemName: "paintpalette") }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }
            }
            if case .failed(let message) = vm.phase {
                Text(message)
                    .font(.callout).foregroundColor(.red)
                    .accessibilityIdentifier("storyImport.error")
            }
            Spacer(minLength: 0)
            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Analyze Story") { vm.run() }
                    .buttonStyle(NeumorphicButtonStyle(isProminent: true))
                    .disabled(!vm.canRun)
                    .accessibilityIdentifier("storyImport.run")
            }
        }
    }

    private func runningView(done: Int, total: Int) -> some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView(value: Double(done), total: Double(max(total, 1)))
                .frame(width: 320)
            Text("Analyzing… \(done) / \(total)")
                .foregroundColor(.neuTextSecondary)
                .accessibilityIdentifier("storyImport.progress")
            Button("Cancel") { vm.cancel() }
                .accessibilityIdentifier("storyImport.cancel")
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Review

    private var draftBinding: Binding<ImportDraft> {
        Binding(get: { vm.draft ?? ImportDraft(characters: [], settings: [], chapters: []) },
                set: { vm.draft = $0 })
    }

    private var reviewView: some View {
        VStack(spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    charactersSection
                    settingsSection
                    chaptersSection
                    defaultsSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let err = vm.rerunError {
                Text(err).font(.callout).foregroundColor(.red)
            }
            HStack {
                Button("Back") { vm.startOver() }
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if vm.rerunningChapterID != nil {
                    Button("Stop Re-run") { vm.cancel() }
                }
                Button("Create Project") { createProject() }
                    .buttonStyle(NeumorphicButtonStyle(isProminent: true))
                    .disabled(vm.isBusy)
                    .accessibilityIdentifier("storyImport.create")
            }
        }
    }

    private var charactersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            NeuSectionHeader("Characters (\(draftBinding.wrappedValue.characters.count))", icon: "person.2")
            ForEach(draftBinding.characters) { $character in
                HStack(alignment: .top, spacing: 8) {
                    CommitTextField(title: "Name", value: character.name) { vm.renameCharacter(id: character.id, to: $0) }
                        .frame(width: 150)
                    TextField("Prompt fragment", text: $character.promptFragment, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                    Menu {
                        ForEach(draftBinding.wrappedValue.characters.filter { $0.id != character.id }) { other in
                            Button("Merge into \(other.name)") { vm.mergeCharacter(character.id, into: other.id) }
                        }
                        Divider()
                        Button("Delete", role: .destructive) {
                            vm.deleteCharacter(id: character.id)
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .disabled(vm.isBusy)
                }
            }
        }
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            NeuSectionHeader("Settings (\(draftBinding.wrappedValue.settings.count))", icon: "map")
            ForEach(draftBinding.settings) { $setting in
                HStack(alignment: .top, spacing: 8) {
                    CommitTextField(title: "Name", value: setting.name) { vm.renameSetting(id: setting.id, to: $0) }
                        .frame(width: 150)
                    TextField("Prompt fragment", text: $setting.promptFragment, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        vm.draft?.settings.removeAll { $0.id == setting.id }
                    } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .disabled(vm.isBusy)
                }
            }
        }
    }

    private var chaptersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            NeuSectionHeader("Chapters (\(draftBinding.wrappedValue.chapters.count))", icon: "book")
            ForEach(draftBinding.chapters) { $chapter in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(chapter.panels.enumerated()), id: \.element.id) { index, panel in
                            HStack(alignment: .top, spacing: 8) {
                                Text("\(index + 1).").foregroundColor(.neuTextSecondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(panel.action)
                                    ForEach(Array(panel.dialogue.enumerated()), id: \.offset) { _, line in
                                        Text("\(line.speaker): \(line.text)")
                                            .font(.caption).foregroundColor(.neuTextSecondary)
                                    }
                                }
                                Spacer()
                                Button {
                                    vm.deletePanel(chapterID: chapter.id, panelID: panel.id)
                                } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                                .disabled(vm.isBusy)
                                .help("Delete panel")
                            }
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    HStack {
                        TextField("Title", text: $chapter.title)
                            .textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                        Text("\(chapter.panels.count) panels")
                            .font(.caption).foregroundColor(.neuTextSecondary)
                        Spacer()
                        if vm.rerunningChapterID == chapter.id {
                            ProgressView().controlSize(.small)
                        }
                        Button("Re-run") { vm.rerunChapter(id: chapter.id) }
                            .disabled(vm.isBusy)
                            .help("Re-generate this chapter's panels")
                    }
                }
            }
        }
    }

    private var defaultsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            NeuSectionHeader("Generation Defaults", icon: "slider.horizontal.3")
            Picker("Use settings from", selection: $defaultsChoice) {
                Text("App defaults").tag("")
                if !modelConfigs.isEmpty {
                    Section("Config presets") {
                        ForEach(modelConfigs) { Text($0.name).tag("preset:\($0.id.uuidString)") }
                    }
                }
                if !projects.isEmpty {
                    Section("Existing projects") {
                        ForEach(projects) { Text($0.name).tag("project:\($0.id.uuidString)") }
                    }
                }
            }
            .accessibilityIdentifier("storyImport.defaults")
        }
    }

    private func createProject() {
        let preset = modelConfigs.first { defaultsChoice == "preset:\($0.id.uuidString)" }
        let source = projects.first { defaultsChoice == "project:\($0.id.uuidString)" }
        if let project = vm.create(in: modelContext, preset: preset, defaultsProject: source) {
            dismiss()
            onCreated(project)
        }
    }
}

/// Text field that edits a local copy and commits on return or focus loss (not per keystroke).
private struct CommitTextField: View {
    let title: String
    let value: String
    let onCommit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onAppear { text = value }
            .onChange(of: value) { _, new in if !focused { text = new } }
            .onSubmit { commit() }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
    }

    private func commit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { text = value } else if trimmed != value { onCommit(trimmed) }
    }
}
