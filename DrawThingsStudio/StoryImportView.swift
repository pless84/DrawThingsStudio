//
//  StoryImportView.swift
//  DrawThingsStudio
//
//  "New Comic from Story…" — paste a story (+ optional lorebook), let the LLM draft
//  characters/settings/chapters/panels, review/edit the draft, then create a Story Studio project.
//

import AppKit
import SwiftUI
import SwiftData
import Combine
import UniformTypeIdentifiers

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
        "Illustrated comic, bold ink outlines, painterly cel shading, warm golden light, rich detail",
        "Graphic novel, painted",
        "Webtoon, clean lineart, soft colors",
        "Photorealistic painterly digital illustration, soft painted rendering, no ink outlines, no line art, realistic skin texture, natural shadows, detailed backgrounds, softly blurred background, no lettering or panel borders"
    ]

    @Published var storyText = ""
    @Published var lorebookText = ""
    @Published var projectName = ""
    @Published var artStyle = StoryImportViewModel.artStylePresets[0]
    @Published var phase: Phase = .input {
        didSet { if case .running = phase { stepStartedAt = Date() } }
    }
    /// Chapter currently being re-run (phase stays `.review`).
    @Published var rerunningChapterID: UUID? {
        didSet { if rerunningChapterID != nil { stepStartedAt = Date() } }
    }
    /// When the current LLM request (import step or chapter re-run) started.
    @Published private(set) var stepStartedAt: Date?

    /// "Still waiting" line for a slow model; nil for the first 10 seconds.
    static func waitingText(elapsed: TimeInterval) -> String? {
        guard elapsed >= 10 else { return nil }
        let seconds = Int(elapsed)
        let time = seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(String(format: "%02d", seconds % 60)) s"
        return "Waiting for the model: \(time). Large local models can take several minutes per chapter."
    }
    /// Non-fatal error from a chapter re-run.
    @Published var rerunError: String?
    /// Error from the last "Open file…" (cleared by a later successful load).
    @Published var fileError: String?

    private var task: Task<Void, Never>?
    /// The draft as the import produced it, to tell whether the review has been edited.
    private var importedDraft: ImportDraft?
    /// Token of the current run / re-run. The LLM clients ignore cancellation, so a cancelled task
    /// can finish later; only the task holding the current token may write state.
    private var runToken = UUID()
    /// Name-field text typed but not committed yet (field still focused), applied by `create`.
    private var pendingCharacterRenames: [UUID: String] = [:]
    private var pendingSettingRenames: [UUID: String] = [:]
    private let llmFactory: @MainActor () -> any LLMProvider
    /// The project new chapters are added to; nil when the import creates a new project.
    let target: StoryProject?
    /// The target project's characters and locations as of the last run: shown to the model as already
    /// known, so the draft lists only new ones while panels can use both.
    private(set) var knownCast: StoryImporter.Cast = ([], [])

    init(target: StoryProject? = nil,
         llmFactory: @escaping @MainActor () -> any LLMProvider = { AppSettings.shared.createLLMClient() }) {
        self.target = target
        self.llmFactory = llmFactory
        if let target { artStyle = target.artStyle ?? "" }
    }

    var isAddingChapters: Bool { target != nil }

    /// The target project's cast as draft entries (for the import prompts).
    static func cast(of project: StoryProject) -> StoryImporter.Cast {
        let characters = project.characters.sorted { $0.sortOrder < $1.sortOrder }.map {
            DraftCharacter(name: $0.name, promptFragment: $0.promptFragment,
                           physicalDescription: $0.physicalDescription, clothingDefault: $0.clothingDefault)
        }
        let settings = project.settings.sorted { $0.sortOrder < $1.sortOrder }.map {
            DraftSetting(name: $0.name, promptFragment: $0.promptFragment,
                         timeOfDay: $0.timeOfDay, lighting: $0.lighting)
        }
        return (characters, settings)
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
        let known = target.map(Self.cast(of:)) ?? ([], [])
        knownCast = known
        let firstChapterNumber = (target?.chapters.count ?? 0) + 1
        phase = .running(done: 0, total: 1)
        let token = UUID()
        runToken = token
        task = Task { [weak self] in
            do {
                let result = try await importer.importStory(story, lorebook: lore.isEmpty ? nil : lore, artStyle: style,
                                                            known: known, firstChapterNumber: firstChapterNumber) { done, total in
                    guard self?.isCurrent(token) == true else { return }
                    self?.phase = .running(done: done, total: total)
                }
                guard let self, self.isCurrent(token) else { return }
                self.importedDraft = result
                self.phase = .review(result)
            } catch {
                guard let self, self.isCurrent(token), !(error is CancellationError) else { return }
                self.phase = .failed(error.localizedDescription)
            }
            guard let self, self.isCurrent(token) else { return }
            self.task = nil
        }
    }

    private func isCurrent(_ token: UUID) -> Bool {
        runToken == token && !Task.isCancelled
    }

    func rerunChapter(id: UUID) {
        guard task == nil, let current = draft, let chapter = current.chapters.first(where: { $0.id == id }) else { return }
        let importer = StoryImporter(llm: llmFactory())
        let style = artStyle
        let known = knownCast
        rerunningChapterID = id
        rerunError = nil
        let token = UUID()
        runToken = token
        task = Task { [weak self] in
            do {
                let fresh = try await importer.breakdown(chapterTitle: chapter.title, text: chapter.sourceText,
                                                         characters: known.characters + current.characters,
                                                         settings: known.settings + current.settings,
                                                         artStyle: style)
                guard let self, self.isCurrent(token) else { return }
                if var d = self.draft, let idx = d.chapters.firstIndex(where: { $0.id == id }) {
                    d.chapters[idx].panels = fresh.panels
                    d.chapters[idx].failure = nil
                    self.draft = d
                }
            } catch {
                guard let self, self.isCurrent(token) else { return }
                if !(error is CancellationError) {
                    self.rerunError = error.localizedDescription
                }
            }
            // A stale (cancelled) re-run must not clear a newer run's state.
            guard let self, self.isCurrent(token) else { return }
            self.rerunningChapterID = nil
            self.task = nil
        }
    }

    /// Cancels the in-flight task. A full run returns to `.input`; a chapter re-run keeps the draft.
    func cancel() {
        task?.cancel()
        task = nil
        runToken = UUID()
        if rerunningChapterID != nil {
            rerunningChapterID = nil
        } else if case .running = phase {
            phase = .input
        }
    }

    func startOver() {
        cancel()
        pendingCharacterRenames.removeAll()
        pendingSettingRenames.removeAll()
        importedDraft = nil
        phase = .input
    }

    /// The review differs from what the import produced (any edit, re-run or staged rename),
    /// so going Back would lose work. A draft not produced by `run` counts as edited.
    var hasReviewEdits: Bool {
        guard let d = draft else { return false }
        return d != importedDraft || !pendingCharacterRenames.isEmpty || !pendingSettingRenames.isEmpty
    }

    // MARK: File input

    enum FileLoadError: LocalizedError, Equatable {
        case notPlainText

        var errorDescription: String? {
            "This file doesn't look like plain text (unsupported encoding). Save it as UTF-8 and try again."
        }
    }

    /// Reads a .txt/.md file: strict UTF-8 first (a leading BOM is dropped), else the encoding
    /// Foundation detects (BOM / extended attributes). Text containing NUL characters (e.g. UTF-16
    /// without a BOM, which is technically valid UTF-8) is rejected with `FileLoadError.notPlainText`.
    nonisolated static func loadText(from url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if var text = String(data: data, encoding: .utf8), !text.contains("\u{0}") {
            if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
            return text
        }
        var encoding = String.Encoding.utf8
        var text = try String(contentsOf: url, usedEncoding: &encoding)
        guard !text.contains("\u{0}") else { throw FileLoadError.notPlainText }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    enum FileTarget { case story, lorebook }

    /// Loads a file into the story or lorebook field. A read error is shown in `fileError` (the
    /// field keeps its text); a later successful load of either field clears it.
    func loadFile(from url: URL, into target: FileTarget) {
        do {
            let text = try Self.loadText(from: url)
            switch target {
            case .story: storyText = text
            case .lorebook: lorebookText = text
            }
            fileError = nil
        } catch {
            fileError = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    // MARK: Pending renames

    /// Records name-field text that is not committed yet; `create` applies it.
    func stageCharacterRename(id: UUID, to name: String) {
        guard !isBusy else { return }
        pendingCharacterRenames[id] = name
    }

    func stageSettingRename(id: UUID, to name: String) {
        guard !isBusy else { return }
        pendingSettingRenames[id] = name
    }

    /// Applies staged renames (a name field may still have focus when Create is clicked).
    func commitPendingRenames() {
        let characters = pendingCharacterRenames, settings = pendingSettingRenames
        for (id, name) in characters { renameCharacter(id: id, to: name) }
        for (id, name) in settings { renameSetting(id: id, to: name) }
        pendingCharacterRenames.removeAll()
        pendingSettingRenames.removeAll()
    }

    // MARK: Draft editing

    func mergeCharacter(_ from: UUID, into: UUID) {
        // Not during a re-run: it was started with the old cast and would bring the name back.
        guard !isBusy, from != into, var d = draft,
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
        guard !isBusy else { return }
        pendingCharacterRenames[id] = nil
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
        guard !isBusy else { return }
        pendingSettingRenames[id] = nil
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
        guard !isBusy, var d = draft, let c = d.characters.first(where: { $0.id == id }) else { return }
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

    /// Adds the reviewed chapters (and new characters/locations) to `target`.
    @discardableResult
    func addChapters(in context: ModelContext) -> StoryProject? {
        commitPendingRenames()
        guard let d = draft, let project = target else { return nil }
        d.appendChapters(to: project, in: context)
        try? context.save()
        return project
    }

    /// Builds the project in `context`. Defaults come from a preset (applied after creation) or an existing project.
    /// Mapping a `ModelConfig` onto a transient `StoryProject` is awkward (it is a SwiftData model), so for a
    /// preset the project is created with `defaults: nil` and the preset's model/sampler/steps/guidance/shift/size
    /// are then applied to it, exactly like ProjectSettingsSheet.loadPreset.
    @discardableResult
    func create(in context: ModelContext, preset: ModelConfig? = nil, defaultsProject: StoryProject? = nil) -> StoryProject? {
        commitPendingRenames()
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
    @StateObject private var vm: StoryImportViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ModelConfig.name) private var modelConfigs: [ModelConfig]
    @Query(sort: \StoryProject.modifiedAt, order: .reverse) private var projects: [StoryProject]

    /// Called after the project is created, or after chapters were added to `target`
    /// (caller opens it in Story Studio).
    let onCreated: (StoryProject) -> Void

    /// `target`: add the story's chapters to this project instead of creating a new one.
    init(target: StoryProject? = nil, onCreated: @escaping (StoryProject) -> Void) {
        _vm = StateObject(wrappedValue: StoryImportViewModel(target: target))
        self.onCreated = onCreated
    }

    /// "" = app defaults, "preset:<uuid>", "project:<uuid>"
    @State private var defaultsChoice = ""
    @State private var confirmBack = false
    @State private var confirmCancel = false

    var body: some View {
        VStack(spacing: 16) {
            Text(vm.isAddingChapters ? "Add Chapters from Story" : "New Comic from Story")
                .font(.title2).fontWeight(.semibold)
            if let target = vm.target {
                Text("Adds the story's chapters after the \(target.chapters.count) chapter\(target.chapters.count == 1 ? "" : "s") "
                     + "of \(target.name). Its characters and locations are reused; only new ones are added.")
                    .font(.callout).foregroundColor(.neuTextSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .accessibilityIdentifier("storyImport.addChaptersInfo")
            }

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
                HStack {
                    Text("Story").font(.headline)
                    Spacer()
                    Button("Open file…") { openTextFile(into: .story) }
                        .buttonStyle(NeumorphicButtonStyle())
                        .help("Load the story from a .txt or .md file")
                        .accessibilityIdentifier("storyImport.openStoryFile")
                }
                TextEditor(text: $vm.storyText)
                    .font(.body)
                    .frame(minHeight: 200)
                    .padding(4)
                    .background(Color.neuSurface)
                    .cornerRadius(6)
                    .accessibilityIdentifier("storyImport.storyText")
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Lorebook (optional)").font(.headline)
                    Spacer()
                    Button("Open file…") { openTextFile(into: .lorebook) }
                        .buttonStyle(NeumorphicButtonStyle())
                        .help("Load the lorebook from a .txt or .md file")
                        .accessibilityIdentifier("storyImport.openLorebookFile")
                }
                TextEditor(text: $vm.lorebookText)
                    .font(.body)
                    .frame(height: 90)
                    .padding(4)
                    .background(Color.neuSurface)
                    .cornerRadius(6)
                    .accessibilityIdentifier("storyImport.lorebookText")
            }
            if !vm.isAddingChapters {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Project Name").font(.headline)
                    TextField("My Comic", text: $vm.projectName)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("storyImport.projectName")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Art Style").font(.headline)
                    ArtStyleField(text: $vm.artStyle, placeholder: "Art style",
                                  accessibilityID: "storyImport.artStyle")
                }
            }
            }
            if let message = vm.fileError {
                Text(message)
                    .font(.callout).foregroundColor(.red)
                    .accessibilityIdentifier("storyImport.fileError")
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

    /// NSOpenPanel limited to plain text and markdown; the file's text replaces the field.
    private func openTextFile(into target: StoryImportViewModel.FileTarget) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType.plainText] + [UTType(filenameExtension: "md")].compactMap { $0 }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        vm.loadFile(from: url, into: target)
    }

    /// Ticks once a second while a request runs, so a slow model doesn't look stuck.
    @ViewBuilder private var waitingLine: some View {
        if let started = vm.stepStartedAt {
            TimelineView(.periodic(from: started, by: 1)) { context in
                if let text = StoryImportViewModel.waitingText(elapsed: context.date.timeIntervalSince(started)) {
                    Text(text)
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                        .accessibilityIdentifier("storyImport.waiting")
                }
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
            waitingLine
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
                    if !vm.isAddingChapters { defaultsSection }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if vm.rerunningChapterID != nil {
                waitingLine
            }
            if let err = vm.rerunError {
                Text(err).font(.callout).foregroundColor(.red)
            }
            HStack {
                Button("Back") {
                    if vm.hasReviewEdits { confirmBack = true } else { vm.startOver() }
                }
                .confirmationDialog("Discard your changes to this review?", isPresented: $confirmBack) {
                    Button("Discard and Go Back", role: .destructive) { vm.startOver() }
                    Button("Keep Reviewing", role: .cancel) {}
                } message: {
                    Text("Going back to run the import again loses the renames, merges, deletions and re-runs made here.")
                }
                .accessibilityIdentifier("storyImport.back")
                // Cancel (and Esc) closes the sheet; with review edits it asks first, like Back.
                Button("Cancel") {
                    if vm.hasReviewEdits { confirmCancel = true } else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
                .confirmationDialog("Discard this import?", isPresented: $confirmCancel) {
                    Button("Discard and Close", role: .destructive) { dismiss() }
                    Button("Keep Reviewing", role: .cancel) {}
                } message: {
                    Text("Closing loses the imported draft and the renames, merges, deletions and re-runs made here.")
                }
                .accessibilityIdentifier("storyImport.cancelReview")
                Spacer()
                if vm.rerunningChapterID != nil {
                    Button("Stop Re-run") { vm.cancel() }
                }
                Button(vm.isAddingChapters ? "Add Chapters" : "Create Project") { createProject() }
                    .buttonStyle(NeumorphicButtonStyle(isProminent: true))
                    .disabled(vm.isBusy)
                    .accessibilityIdentifier("storyImport.create")
            }
        }
    }

    private var charactersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            NeuSectionHeader("\(vm.isAddingChapters ? "New Characters" : "Characters") (\(draftBinding.wrappedValue.characters.count))",
                             icon: "person.2")
            if vm.isAddingChapters, !vm.knownCast.characters.isEmpty {
                Text("Already in the project: \(vm.knownCast.characters.map(\.name).joined(separator: ", ")). "
                     + "Rename a new character to one of these names to use the existing one.")
                    .font(.caption).foregroundColor(.neuTextSecondary)
                    .lineLimit(4)
                    .accessibilityIdentifier("storyImport.knownCharacters")
            }
            let failedParts = draftBinding.wrappedValue.failedCastParts
            if failedParts > 0 {
                Label("\(failedParts) part\(failedParts == 1 ? "" : "s") of the story could not be scanned for "
                      + "characters and locations, so some may be missing. Click Back and run the import again "
                      + "to pick them up (edits made in this review are lost). A character added later in Story "
                      + "Studio has to be set as speaker and added to its scenes by hand.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundColor(.orange)
                    .accessibilityIdentifier("storyImport.failedCastParts")
            }
            ForEach(draftBinding.characters) { $character in
                HStack(alignment: .top, spacing: 8) {
                    CommitTextField(title: "Name", value: character.name,
                                    onEdit: { vm.stageCharacterRename(id: character.id, to: $0) }) {
                        vm.renameCharacter(id: character.id, to: $0)
                    }
                    .frame(width: 150)
                    .disabled(vm.isBusy)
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
                    .help("Merge or delete this character")
                    .accessibilityLabel("Character actions")
                    .disabled(vm.isBusy)
                }
            }
        }
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            NeuSectionHeader("\(vm.isAddingChapters ? "New Settings" : "Settings") (\(draftBinding.wrappedValue.settings.count))",
                             icon: "map")
            ForEach(draftBinding.settings) { $setting in
                HStack(alignment: .top, spacing: 8) {
                    CommitTextField(title: "Name", value: setting.name,
                                    onEdit: { vm.stageSettingRename(id: setting.id, to: $0) }) {
                        vm.renameSetting(id: setting.id, to: $0)
                    }
                    .frame(width: 150)
                    .disabled(vm.isBusy)
                    TextField("Prompt fragment", text: $setting.promptFragment, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        vm.draft?.settings.removeAll { $0.id == setting.id }
                    } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Delete setting")
                    .accessibilityLabel("Delete setting")
                    .disabled(vm.isBusy)
                }
            }
        }
    }

    private var chaptersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            NeuSectionHeader("Chapters (\(draftBinding.wrappedValue.chapters.count))", icon: "book")
            let failed = draftBinding.wrappedValue.chapters.filter { $0.failure != nil }.count
            if failed > 0 {
                Label("\(failed) chapter\(failed == 1 ? "" : "s") could not be broken into panels. Re-run "
                      + "\(failed == 1 ? "it" : "them") before creating, or \(failed == 1 ? "it" : "they") will be empty.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundColor(.orange)
                    .accessibilityIdentifier("storyImport.failedChapters")
            }
            ForEach(draftBinding.chapters) { $chapter in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        if let failure = chapter.failure {
                            Text(failure)
                                .font(.caption).foregroundColor(.orange)
                                .textSelection(.enabled)
                        }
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
                                .accessibilityLabel("Delete panel")
                            }
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    HStack {
                        TextField("Title", text: $chapter.title)
                            .textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                        if chapter.failure != nil {
                            Label("Failed", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundColor(.orange)
                                .help(chapter.failure ?? "")
                        } else {
                            Text("\(chapter.panels.count) panels")
                                .font(.caption).foregroundColor(.neuTextSecondary)
                        }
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
        // End editing so a focused name field commits; `create` also applies any staged rename.
        NSApp.keyWindow?.makeFirstResponder(nil)
        if vm.isAddingChapters {
            if let project = vm.addChapters(in: modelContext) {
                dismiss()
                onCreated(project)
            }
            return
        }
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
    /// Called on each edit while focused (lets the owner stage an uncommitted value).
    var onEdit: (String) -> Void = { _ in }
    let onCommit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onAppear { text = value }
            .onChange(of: text) { _, new in if focused { onEdit(new) } }
            .onChange(of: value) { _, new in if !focused { text = new } }
            .onSubmit { commit() }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
    }

    private func commit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { text = value } else if trimmed != value { onCommit(trimmed) }
    }
}

// MARK: - Art Style Field

/// Art style text field with a menu of preset styles. Used when importing a story, creating a
/// project and in project settings, so the presets are offered wherever the style is set.
struct ArtStyleField: View {
    @Binding var text: String
    var placeholder = "Comic book, Watercolor..."
    var accessibilityID = "artStyle"

    var body: some View {
        HStack {
            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier(accessibilityID)
            Menu {
                ForEach(StoryImportViewModel.artStylePresets, id: \.self) { style in
                    Button(style) { text = style }
                }
            } label: { Image(systemName: "paintpalette") }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose a preset art style")
            .accessibilityLabel("Art style presets")
            .accessibilityIdentifier(accessibilityID + ".presets")
        }
    }
}
