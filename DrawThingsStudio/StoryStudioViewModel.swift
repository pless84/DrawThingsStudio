//
//  StoryStudioViewModel.swift
//  DrawThingsStudio
//
//  State management for Story Studio
//

import Foundation
import AppKit
import SwiftUI
import SwiftData
import Combine
import UniformTypeIdentifiers
import OSLog

/// ViewModel managing Story Studio state
@MainActor
final class StoryStudioViewModel: ObservableObject {

    private let logger = Logger(subsystem: "com.drawthingsstudio", category: "story-studio")

    // MARK: - Selection State

    /// Story Studio's centre and right columns: scene editing, or the comic page layout.
    enum StudioMode { case scenes, comic }
    @Published var studioMode: StudioMode = .scenes
    /// Shows the Script column (the chapter's original story text) beside the editor.
    @Published var showingScript = false

    /// The chapter the Script column shows: the selected scene's chapter, else the selected chapter.
    var scriptChapter: StoryChapter? {
        selectedScene?.chapter ?? selectedChapter ?? selectedProject?.sortedChapters.first
    }

    // Changing the selected project, chapter or scene clears the neutral `statusMessage`
    // (it describes the previous selection); re-selecting the same item keeps it.
    @Published var selectedProject: StoryProject? {
        didSet { if oldValue?.id != selectedProject?.id { statusMessage = nil } }
    }
    @Published var selectedChapter: StoryChapter? {
        didSet { if oldValue?.id != selectedChapter?.id { statusMessage = nil } }
    }
    @Published var selectedScene: StoryScene? {
        didSet { if oldValue?.id != selectedScene?.id { statusMessage = nil } }
    }

    // MARK: - Editor State

    @Published var showingCharacterEditor = false
    @Published var showingSettingEditor = false
    @Published var showingNewProjectSheet = false
    @Published var showingNewChapterSheet = false
    @Published var showingProjectSettings = false
    /// "Add Chapters from Story…" sheet for the selected project.
    @Published var showingChapterImport = false
    @Published var editingCharacter: StoryCharacter?
    @Published var editingSetting: StorySetting?

    // MARK: - Generation State

    @Published var isGenerating = false
    @Published var progress: GenerationProgress = .starting
    @Published var progressFraction: Double = 0
    /// Set while a chapter/all batch is running ("Panel n of N").
    @Published var batchProgress: (done: Int, total: Int)?
    @Published var connectionStatus: DrawThingsConnectionStatus = .disconnected
    @Published var errorMessage: String?
    /// Neutral (non-error) generation status, e.g. "All panels already generated".
    @Published var statusMessage: String?
    /// Non-blocking warning, e.g. when the model can't be checked against Draw Things' local models.
    @Published var modelWarning: String?

    // MARK: - Character Reference Generation State

    /// A message about one character's or setting's reference image, shown only in its editor.
    struct ReferenceNote: Equatable {
        /// ID of the character or setting.
        let subjectID: UUID
        let message: String
    }

    /// The character or setting whose reference image is being generated (nil = none).
    /// One reference image generates at a time, whichever kind.
    @Published var referenceSubjectID: UUID?
    /// Name of that character or setting, for "wait for ..." hints in other editors.
    @Published var referenceSubjectName: String?
    @Published var referenceProgressFraction: Double = 0
    /// Error from the last reference image generation, kept until that subject's next run.
    @Published var referenceError: ReferenceNote?
    /// Model-check warning from the last reference image generation, for that subject's editor.
    @Published var referenceWarning: ReferenceNote?
    var isGeneratingReference: Bool { referenceSubjectID != nil }

    // MARK: - Assembled Prompt Preview

    @Published var assembledPromptPreview: String = ""
    @Published var editablePrompt: String = ""

    // MARK: - Private

    /// Internal (not private) so unit tests can inject a fake provider.
    var client: (any DrawThingsProvider)?
    /// Filenames of Draw Things' local models (empty = unknown). Injectable for unit tests.
    var localModelFilenames: () -> Set<String> = { DrawThingsAssetManager.shared.localModelFilenames }
    /// Starts reloading the local model list when it is unknown. Injectable for unit tests.
    var reloadLocalModels: () -> Void = { DrawThingsAssetManager.shared.reloadLocalModelsIfUnknown() }
    private var generationTask: Task<Void, Never>?
    /// Project of the current scene/batch generation (deleting it cancels the run).
    private var generationProjectID: UUID?
    private var referenceTask: Task<Void, Never>?
    /// Token of the current reference run; a cancelled run that finishes late must not write.
    private var referenceRunID = UUID()
    /// Token of the current generation run. The clients ignore cancellation, so a cancelled run can
    /// still finish later; only the run whose token is current may write the trailing state.
    private var generationRunID = UUID()
    private var modelContext: ModelContext?

    /// Comic-layout hook: called after a scene's dialogue/narration edits and on approve/unapprove
    /// so the Comic tab can rebuild balloons (an unapproved scene keeps its placement as a grey
    /// placeholder). Kept as a closure to
    /// avoid coupling this view model to `ComicLayoutViewModel`.
    var onSceneChanged: ((StoryScene) -> Void)?
    /// Comic-layout hook: called just before a scene is deleted so the Comic tab can remove its
    /// placements and refresh the affected page thumbnails.
    var onSceneWillBeDeleted: ((StoryScene) -> Void)?
    /// Comic-layout hook: called just before a chapter is deleted so the Comic tab can close it
    /// at once (the view's selection observer only runs after the deletion).
    var onChapterWillBeDeleted: ((StoryChapter) -> Void)?
    /// Comic-layout hook: called just before a project is deleted, for the same reason.
    var onProjectWillBeDeleted: ((StoryProject) -> Void)?
    private var pendingSceneChange: (scene: StoryScene, task: Task<Void, Never>)?

    // MARK: - Setup

    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
    }

    // MARK: - Project Management

    func createProject(name: String, description: String = "", genre: String? = nil, artStyle: String? = nil) {
        guard let context = modelContext else { return }
        let project = StoryProject(
            name: name,
            description: description,
            genre: genre,
            artStyle: artStyle
        )
        // Insert project into context before establishing any relationships.
        // SwiftData 1.0 (macOS 14) crashes with EXC_BAD_INSTRUCTION if you set
        // inverse relationships between objects that are not yet managed by a
        // ModelContext.
        context.insert(project)

        let chapter = StoryChapter(title: "Chapter 1", sortOrder: 0)
        context.insert(chapter)
        chapter.project = project
        project.chapters.append(chapter)

        selectedProject = project
        selectedChapter = chapter
        selectedScene = nil
        logger.info("Created project: \(name)")
    }

    /// Deletes the project with its chapters, scenes, characters, settings and comic pages, and
    /// removes its generated scene images (PNG + JSON sidecar) from the Story Studio image folder.
    /// A generation running for the project is cancelled first.
    func deleteProject(_ project: StoryProject) {
        guard let context = modelContext else { return }
        if isGenerating && generationProjectID == project.id {
            cancelGeneration()
        }
        if let id = referenceSubjectID,
           project.characters.contains(where: { $0.id == id }) || project.settings.contains(where: { $0.id == id }) {
            cancelReferenceGeneration()
        }
        let files = imageFilesToDelete(for: project, in: context)
        onProjectWillBeDeleted?(project)
        if selectedProject?.id == project.id {
            selectedProject = nil
            selectedChapter = nil
            selectedScene = nil
        }
        let name = project.name
        context.delete(project)
        // Save before removing files: an unsaved delete could come back (quit, crash) without images.
        do {
            try saveContext(context)
        } catch {
            context.rollback()
            errorMessage = "Could not delete \"\(name)\": \(error.localizedDescription)"
            logger.error("Deleting project \(name) failed: \(error.localizedDescription)")
            return
        }
        removeFiles(files)
        logger.info("Deleted project \(name) and \(files.count) image files")
    }

    /// Saves the store. Injectable for unit tests.
    var saveContext: (ModelContext) throws -> Void = { try $0.save() }

    /// Text for the delete confirmation: what goes with the project.
    static func deleteConfirmationMessage(for project: StoryProject) -> String {
        func count(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        let variants = project.chapters.flatMap(\.scenes).flatMap(\.variants)
        let files = Set(variants.compactMap(\.imagePath)).count
        let stored = variants.filter { $0.imagePath == nil && $0.imageData != nil }.count
        let pages = project.chapters.flatMap(\.pages).count
        var parts = [
            count(project.chapters.count, "chapter"), count(project.totalSceneCount, "scene"),
            count(project.characters.count, "character"), count(project.settings.count, "setting")
        ]
        if pages > 0 { parts.append(count(pages, "comic page")) }
        if stored > 0 { parts.append(count(stored, "stored image")) }
        var text = "\"\(project.name)\" will be deleted with its " + parts.joined(separator: ", ") + "."
        if files > 0 { text += " \(count(files, "generated image file")) will be removed from disk." }
        return text + " This can't be undone."
    }

    /// The Story Studio image folder. Injectable for unit tests.
    var storyImagesDirectory: () -> URL = { ImageStorageManager.shared.storyStudioDirectory }
    /// Removes files (off the main actor; missing files are ignored). Injectable for unit tests.
    var removeFiles: ([URL]) -> Void = { urls in
        guard !urls.isEmpty else { return }
        Task.detached(priority: .utility) {
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Moves files to the Trash (off the main actor; missing files are ignored). Injectable for unit tests.
    var trashFiles: ([URL]) -> Void = { urls in
        guard !urls.isEmpty else { return }
        Task.detached(priority: .utility) {
            for url in urls { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        }
    }

    /// Image files of `project`'s variants, with their JSON sidecars: only files inside the
    /// Story Studio image folder that no variant of another project still uses.
    private func imageFilesToDelete(for project: StoryProject, in context: ModelContext) -> [URL] {
        imageFilesToDelete(for: project.chapters.flatMap(\.scenes).flatMap(\.variants), in: context)
    }

    /// Image files of `variants`, with their JSON sidecars: only files inside the
    /// Story Studio image folder that no other variant still uses.
    private func imageFilesToDelete(for variants: [SceneVariant], in context: ModelContext) -> [URL] {
        let paths = Set(variants.compactMap(\.imagePath))
        guard !paths.isEmpty else { return [] }
        let ownIDs = Set(variants.map(\.id))
        // Only the path column: old variants keep their image inline, which must not be loaded.
        // (A predicate on the optional path can't be turned into SQL and would throw an exception.)
        var sharing = FetchDescriptor<SceneVariant>()
        sharing.propertiesToFetch = [\.imagePath]
        // If the lookup fails, keep every file rather than risk deleting a shared one.
        guard let found = try? context.fetch(sharing) else { return [] }
        let usedElsewhere = Set(found.filter { !ownIDs.contains($0.id) }.compactMap(\.imagePath))
        return Self.imageFiles(paths: paths.subtracting(usedElsewhere), directory: storyImagesDirectory())
    }

    /// `paths` inside `directory` (after resolving `..` and symlinks), each with its `.json` sidecar.
    static func imageFiles(paths: Set<String>, directory: URL) -> [URL] {
        let dir = directory.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = dir.hasSuffix("/") ? dir : dir + "/"
        return paths.sorted().flatMap { path -> [URL] in
            let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
            guard url.path.hasPrefix(prefix) else { return [] }
            return [url, url.deletingPathExtension().appendingPathExtension("json")]
        }
    }

    func selectProject(_ project: StoryProject) {
        selectedProject = project
        selectedChapter = project.sortedChapters.first
        selectedScene = selectedChapter?.sortedScenes.first
        updateAssembledPrompt()
    }

    // MARK: - Chapter Management

    /// After "Add Chapters from Story…": opens the first chapter of `project` whose id is not in `existing`.
    func selectFirstChapter(of project: StoryProject, notIn existing: Set<UUID>) {
        guard selectedProject?.id == project.id,
              let chapter = project.sortedChapters.first(where: { !existing.contains($0.id) }) else { return }
        selectedChapter = chapter
        selectedScene = chapter.sortedScenes.first
        updateAssembledPrompt()
    }

    /// The title for a new chapter: what the user typed, trimmed, else "Chapter <n>".
    static func chapterTitle(_ typed: String, existing count: Int) -> String {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Chapter \(count + 1)" : trimmed
    }

    func addChapter(title: String) {
        guard let context = modelContext else {
            assertionFailure("addChapter called before modelContext was set")
            return
        }
        guard let project = selectedProject else { return }
        let nextOrder = (project.chapters.map(\.sortOrder).max() ?? -1) + 1
        let chapter = StoryChapter(title: title, sortOrder: nextOrder)
        // Insert into context before establishing any relationships.
        // SwiftData 1.0 (macOS 14) crashes with EXC_BAD_INSTRUCTION if you set
        // inverse relationships between objects not yet managed by a ModelContext.
        context.insert(chapter)
        chapter.project = project
        project.chapters.append(chapter)
        project.modifiedAt = Date()
        selectedChapter = chapter
        selectedScene = nil
    }

    func deleteChapter(_ chapter: StoryChapter) {
        guard let context = modelContext, let project = selectedProject else { return }
        onChapterWillBeDeleted?(chapter)
        if selectedChapter?.id == chapter.id {
            selectedChapter = nil
            selectedScene = nil
        }
        project.chapters.removeAll { $0.id == chapter.id }
        project.modifiedAt = Date()
        // context.delete triggers the cascade delete rule on StoryProject.chapters,
        // removing all nested scenes, presences, and variants from the store.
        context.delete(chapter)
    }

    // MARK: - Scene Management

    func addScene(title: String, to chapter: StoryChapter? = nil) {
        guard let context = modelContext else {
            assertionFailure("addScene called before modelContext was set")
            return
        }
        guard let targetChapter = chapter ?? selectedChapter else { return }
        let nextOrder = (targetChapter.scenes.map(\.sortOrder).max() ?? -1) + 1
        let scene = StoryScene(title: title, sortOrder: nextOrder)
        context.insert(scene)
        scene.chapter = targetChapter
        targetChapter.scenes.append(scene)
        selectedProject?.modifiedAt = Date()
        selectedScene = scene
        updateAssembledPrompt()
    }

    func deleteScene(_ scene: StoryScene) {
        guard let context = modelContext, let chapter = scene.chapter else { return }
        onSceneWillBeDeleted?(scene)
        if selectedScene?.id == scene.id {
            selectedScene = nil
        }
        chapter.scenes.removeAll { $0.id == scene.id }
        selectedProject?.modifiedAt = Date()
        updateAssembledPrompt()
        // context.delete triggers cascade rules on StoryScene, removing all
        // characterPresences and variants from the store.
        context.delete(scene)
    }

    func selectScene(_ scene: StoryScene) {
        selectedScene = scene
        selectedChapter = scene.chapter
        updateAssembledPrompt()
    }

    // MARK: - Keyboard Navigation

    /// The project's scenes in reading order: chapters in order, then scenes in order.
    var orderedScenes: [StoryScene] {
        selectedProject?.sortedChapters.flatMap(\.sortedScenes) ?? []
    }

    /// The scene `offset` steps from the selected one, across chapters; nil past either end.
    /// With no scene selected, moving forward starts at the first scene.
    func adjacentScene(by offset: Int) -> StoryScene? {
        let scenes = orderedScenes
        guard let current = selectedScene,
              let index = scenes.firstIndex(where: { $0.id == current.id }) else {
            return offset > 0 ? scenes.first : nil
        }
        let target = index + offset
        return scenes.indices.contains(target) ? scenes[target] : nil
    }

    /// Selects the scene `offset` steps away. Returns false (and changes nothing) past either end.
    @discardableResult
    func selectAdjacentScene(by offset: Int) -> Bool {
        guard let scene = adjacentScene(by: offset) else { return false }
        selectScene(scene)
        return true
    }

    /// The selected scene's variant `offset` steps from the selected one, in generation order;
    /// nil past either end. With no variant selected, moving forward starts at the first.
    func adjacentVariant(by offset: Int) -> SceneVariant? {
        guard let variants = selectedScene?.sortedVariants, !variants.isEmpty else { return nil }
        guard let index = variants.firstIndex(where: { $0.isSelected }) else {
            return offset > 0 ? variants.first : nil
        }
        let target = index + offset
        return variants.indices.contains(target) ? variants[target] : nil
    }

    /// Selects the variant `offset` steps away. Returns false (and changes nothing) past either end.
    @discardableResult
    func selectAdjacentVariant(by offset: Int) -> Bool {
        guard let variant = adjacentVariant(by: offset) else { return false }
        selectVariant(variant)
        return true
    }

    /// Approves the selected scene's selected variant, or unapproves it if it is approved (⇧⌘A).
    /// Returns false when there is no selected variant.
    @discardableResult
    func toggleApprovalOfSelectedVariant() -> Bool {
        guard let variant = selectedScene?.selectedVariant else { return false }
        if variant.isApproved { unapproveVariant(variant) } else { approveVariant(variant) }
        return true
    }

    /// Generate Panel (⌘↩) is available: a scene and a project are selected and nothing is running.
    var canGenerateSelectedScene: Bool {
        selectedScene != nil && selectedProject != nil && !isGenerating
    }

    // MARK: - Character Management

    func addCharacter(name: String, promptFragment: String) {
        guard let context = modelContext else {
            assertionFailure("addCharacter called before modelContext was set")
            return
        }
        guard let project = selectedProject else { return }
        let nextOrder = (project.characters.map(\.sortOrder).max() ?? -1) + 1
        let character = StoryCharacter(
            name: name,
            promptFragment: promptFragment,
            sortOrder: nextOrder
        )
        context.insert(character)
        character.project = project
        project.characters.append(character)
        project.modifiedAt = Date()
    }

    /// Default name of a character made with New Character in a story.
    static let newCharacterName = "New Character"

    /// The character New Character made, until its editor closes and it goes into Character Studio.
    private(set) var newStoryCharacterID: UUID?

    /// Adds an empty character to `project` and opens it in the character editor.
    func newStoryCharacter(in project: StoryProject) {
        guard let context = modelContext else {
            assertionFailure("newStoryCharacter called before modelContext was set")
            return
        }
        let nextOrder = (project.characters.map(\.sortOrder).max() ?? -1) + 1
        let character = StoryCharacter(name: Self.newCharacterName, sortOrder: nextOrder)
        context.insert(character)
        character.project = project
        project.characters.append(character)
        project.modifiedAt = Date()
        newStoryCharacterID = character.id
        editingCharacter = character
        showingCharacterEditor = true
    }

    /// When the character editor closes: refreshes the prompt and puts a character just made
    /// with New Character into Character Studio (or links it to the one of that name there).
    /// A character still called "New Character" or without a name is left out.
    func characterEditorDidClose() {
        updateAssembledPrompt()
        guard let id = newStoryCharacterID else { return }
        newStoryCharacterID = nil
        guard let context = modelContext,
              let character = selectedProject?.characters.first(where: { $0.id == id }),
              character.modelContext != nil, !character.isDeleted,
              character.libraryCharacterId == nil else { return }
        let name = character.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != Self.newCharacterName else { return }
        CharacterLibrary.addToLibrary(character, in: context)
    }

    func deleteCharacter(_ character: StoryCharacter) {
        guard let context = modelContext, let project = selectedProject else { return }
        // SceneCharacterPresence stores characterId as a plain UUID (not a
        // @Relationship), so there is no cascade path from StoryCharacter to
        // its presences. Collect and delete them explicitly before removing the
        // character, so they don't accumulate as orphans in the SQLite store.
        for chapter in project.chapters {
            for scene in chapter.scenes {
                let toDelete = scene.characterPresences.filter { $0.characterId == character.id }
                scene.characterPresences.removeAll { $0.characterId == character.id }
                toDelete.forEach { context.delete($0) }
            }
        }
        project.characters.removeAll { $0.id == character.id }
        project.modifiedAt = Date()
        updateAssembledPrompt()
        // Cascade delete rule on StoryCharacter.appearances removes appearances too.
        context.delete(character)
    }

    // MARK: - Setting Management

    func addSetting(name: String, promptFragment: String) {
        guard let context = modelContext else {
            assertionFailure("addSetting called before modelContext was set")
            return
        }
        guard let project = selectedProject else { return }
        let nextOrder = (project.settings.map(\.sortOrder).max() ?? -1) + 1
        let setting = StorySetting(
            name: name,
            promptFragment: promptFragment,
            sortOrder: nextOrder
        )
        context.insert(setting)
        setting.project = project
        project.settings.append(setting)
        project.modifiedAt = Date()
    }

    func deleteSetting(_ setting: StorySetting) {
        guard let context = modelContext, let project = selectedProject else { return }
        // Clear setting from scenes that use it
        for chapter in project.chapters {
            for scene in chapter.scenes {
                if scene.settingId == setting.id {
                    scene.settingId = nil
                }
            }
        }
        project.settings.removeAll { $0.id == setting.id }
        project.modifiedAt = Date()
        updateAssembledPrompt()
        context.delete(setting)
    }

    // MARK: - Character Presence in Scenes

    func addCharacterToScene(_ character: StoryCharacter) {
        guard let context = modelContext else {
            assertionFailure("addCharacterToScene called before modelContext was set")
            return
        }
        guard let scene = selectedScene else { return }
        // Don't add if already present
        guard !scene.characterPresences.contains(where: { $0.characterId == character.id }) else { return }
        let presence = SceneCharacterPresence(characterId: character.id)
        context.insert(presence)
        presence.scene = scene
        scene.characterPresences.append(presence)
        selectedProject?.modifiedAt = Date()
        updateAssembledPrompt()
    }

    func removeCharacterFromScene(_ presence: SceneCharacterPresence) {
        guard let context = modelContext, let scene = selectedScene else { return }
        scene.characterPresences.removeAll { $0.id == presence.id }
        selectedProject?.modifiedAt = Date()
        updateAssembledPrompt()
        context.delete(presence)
    }

    // MARK: - Prompt Assembly

    func updateAssembledPrompt() {
        guard let scene = selectedScene,
              let project = selectedProject else {
            assembledPromptPreview = ""
            editablePrompt = ""
            return
        }

        let assembled = PromptAssembler.assemble(
            scene: scene,
            project: project,
            characters: project.characters,
            settings: project.settings
        )
        assembledPromptPreview = PromptAssembler.preview(
            scene: scene,
            project: project,
            characters: project.characters,
            settings: project.settings
        )
        editablePrompt = assembled.positivePrompt
    }

    // MARK: - Generation

    func generateScene() {
        guard let scene = selectedScene,
              let project = selectedProject else {
            errorMessage = "No scene selected"
            return
        }

        guard !project.baseModelName.isEmpty else {
            errorMessage = "Please set a model in project settings"
            return
        }

        guard !isGenerating else { return }
        guard !isGeneratingReference else {
            statusMessage = "Wait for the reference image to finish"
            return
        }

        guard passesLocalModelCheck(project) else { return }

        errorMessage = nil
        statusMessage = nil
        isGenerating = true
        progressFraction = 0
        progress = .starting

        let runID = UUID()
        generationRunID = runID
        generationProjectID = project.id
        // Project settings, characters or settings may have changed since the scene was
        // selected (e.g. a new art style); rebuild so the stored prompt isn't stale.
        updateAssembledPrompt()
        let prompt = editablePrompt.isEmpty ? nil : editablePrompt
        generationTask = Task {
            do {
                try await generate(scene: scene, project: project, promptOverride: prompt, runID: runID)
            } catch is CancellationError {
                // User-initiated cancel: cancelGeneration() already reset the state; not an error.
            } catch let error as DrawThingsError {
                if isCurrentRun(runID) {
                    progress = .failed(error.localizedDescription)
                    errorMessage = error.localizedDescription
                    connectionStatus = .error(error.localizedDescription)
                }
            } catch {
                if isCurrentRun(runID) {
                    progress = .failed(error.localizedDescription)
                    errorMessage = error.localizedDescription
                }
            }

            guard isCurrentRun(runID) else { return }
            isGenerating = false
            generationTask = nil
        }
    }

    private func isCurrentRun(_ runID: UUID) -> Bool {
        generationRunID == runID && !Task.isCancelled
    }

    /// The scene still exists (not deleted from its context).
    private func isLive(_ scene: StoryScene) -> Bool {
        scene.modelContext != nil && !scene.isDeleted
    }

    /// Checks the project model, and the refiner model when the transport sends it, against
    /// Draw Things' local model files. Sets `errorMessage` and returns false when one is not
    /// installed; otherwise sets `modelWarning` for models that can't be checked, starts
    /// reloading the local list, and returns true.
    private func passesLocalModelCheck(_ project: StoryProject) -> Bool {
        if let error = localModelCheckError(project) {
            errorMessage = error
            statusMessage = nil
            return false
        }
        return true
    }

    /// The model check without presenting its error: returns the error (and clears
    /// `modelWarning`), or nil after setting `modelWarning` and starting a reload when needed.
    private func localModelCheckError(_ project: StoryProject) -> String? {
        let models = LocalModelCheck.sentModels(
            model: project.baseModelName, refinerModel: project.baseRefinerModel ?? "",
            sendsRefiner: LocalModelCheck.sendsRefiner(
                client: client?.transport, settings: AppSettings.shared.drawThingsTransportType
            ),
            modelRole: "project model", refinerRole: "project refiner model"
        )
        let result = LocalModelCheck.evaluate(models, localFilenames: localModelFilenames())
        if let error = result.error {
            modelWarning = nil
            return error + " (Project settings)"
        }
        modelWarning = result.warnings.isEmpty ? nil : result.warnings.joined(separator: "\n")
        if !result.warnings.isEmpty {
            reloadLocalModels()
        }
        return nil
    }

    /// Generates one image for `scene` and appends it as a variant.
    /// `promptOverride` replaces the assembled positive prompt (nil = use assembled prompt).
    /// Throws on connection/generation failure; callers own error presentation.
    /// `runID` (from generateScene/runBatch) stops a stale run from writing progress.
    func generate(scene: StoryScene, project: StoryProject, promptOverride: String?,
                  runID: UUID? = nil) async throws {
        let isCurrent: () -> Bool = { [weak self] in
            guard let runID else { return true }
            return self?.generationRunID == runID
        }
        let settings = AppSettings.shared
        if client == nil {
            client = settings.createDrawThingsClient()
        }

        guard let client = client else {
            throw DrawThingsError.connectionFailed("No client available")
        }

        let connected = await client.checkConnection()
        guard connected else {
            throw DrawThingsError.connectionFailed("Draw Things is not reachable")
        }
        if isCurrent() { connectionStatus = .connected }

        // Assemble prompt
        let assembled = PromptAssembler.assemble(
            scene: scene,
            project: project,
            characters: project.characters,
            settings: project.settings
        )

        // Use editable prompt if user modified it
        let finalPrompt = promptOverride ?? assembled.positivePrompt

        var config = assembled.toGenerationConfig(project: project, scene: scene)
        config.negativePrompt = assembled.negativePrompt

        // Apply LoRAs
        config.loras = assembled.loras.map {
            DrawThingsGenerationConfig.LoRAConfig(file: $0.file, weight: $0.weight)
        }

        // Always generate exactly one image per call — same as ImageGenerationViewModel.
        // Without this Draw Things may return multiple images if its own batch
        // count is > 1, which would create unwanted duplicate variants.
        config.batchCount = 1
        config.batchSize = 1

        // A pose reference is the starting canvas, at the panel's size.
        let poseCanvas = assembled.sourceImage.flatMap {
            PoseReference.canvas(from: $0, width: config.width, height: config.height)
        }
        if assembled.sourceImage != nil, poseCanvas == nil {
            logger.warning("Pose reference could not be read; generating without it")
            config.strength = 1.0
        }

        let images = try await client.generateImage(
            prompt: finalPrompt,
            sourceImage: poseCanvas,
            mask: nil,
            config: config,
            onProgress: { [weak self] progress in
                guard isCurrent() else { return }
                self?.progress = progress
                self?.progressFraction = progress.fraction
            }
        )

        // The clients don't observe cancellation, so honour it here, before any variant is saved.
        try Task.checkCancellation()
        // The scene may have been deleted while Draw Things was generating.
        guard isLive(scene) else {
            logger.info("Scene was deleted during generation; result discarded")
            return
        }

        // Save variants and persist to GeneratedImages on disk.
        // Images are stored as files via ImageStorageManager (not as Data
        // blobs in SwiftData) to prevent SQLite store bloat. The variant
        // only stores the file path; imageData is intentionally nil.
        // The resolved seed is stored (config.seed == -1 means random; the
        // actual seed used is unknowable without Draw Things returning it,
        // so we store 0 as a placeholder rather than the -1 sentinel which
        // would make variants appear non-reproducible in the UI).
        for image in images {
            let savedURL = await ImageStorageManager.shared.saveImageForStoryStudio(
                image,
                prompt: finalPrompt,
                negativePrompt: assembled.negativePrompt,
                config: config
            )
            let resolvedSeed = config.seed >= 0 ? config.seed : 0
            let variant = SceneVariant(
                prompt: finalPrompt,
                negativePrompt: assembled.negativePrompt,
                seed: resolvedSeed,
                imageData: nil,
                imagePath: savedURL?.path,
                isSelected: scene.variants.isEmpty
            )
            // Insert into context before establishing any relationships.
            // SwiftData 1.0 (macOS 14) crashes with EXC_BAD_INSTRUCTION if you
            // set inverse relationships between objects not yet managed by a
            // ModelContext.
            modelContext?.insert(variant)
            variant.scene = scene
            scene.variants.append(variant)

            // generatedImageData is not populated for new variants;
            // views load the image via imageForVariant() using variant.imagePath.
        }

        project.modifiedAt = Date()
        if isCurrent() {
            progress = .complete
            progressFraction = 1.0
        }
        logger.info("Generated scene: \(scene.title)")
    }

    // MARK: - Batch generation

    /// Generate every scene in `chapter` that has no variants yet.
    func generateChapter(_ chapter: StoryChapter) {
        guard let project = selectedProject else { errorMessage = "No project selected"; return }
        runBatch(scenes: chapter.sortedScenes, project: project)
    }

    /// Generate every scene without variants across all chapters, in order.
    func generateAllUngenerated() {
        guard let project = selectedProject else { errorMessage = "No project selected"; return }
        runBatch(scenes: project.sortedChapters.flatMap { $0.sortedScenes }, project: project)
    }

    /// Sequential batch. Skips scenes that already have variants or were deleted (also when deleted
    /// mid-batch). With nothing to generate, statusMessage says so. Cancel cancels the task,
    /// aborting the in-flight panel (no partial variant is saved) and skipping the rest.
    /// If one panel fails the batch continues with the next one; at the end errorMessage
    /// reads "<k> of <N> panels failed: <last error>". Draw Things being unreachable will
    /// thus fail each panel quickly rather than abort.
    private func runBatch(scenes: [StoryScene], project: StoryProject) {
        guard !isGenerating else { return }
        guard !isGeneratingReference else {
            statusMessage = "Wait for the reference image to finish"
            return
        }
        guard !project.baseModelName.isEmpty else {
            errorMessage = "Please set a model in project settings"
            return
        }
        guard passesLocalModelCheck(project) else { return }
        let live = scenes.filter(isLive)
        let pending = live.filter { $0.variants.isEmpty }
        guard !pending.isEmpty else {
            errorMessage = nil
            statusMessage = live.isEmpty ? "No panels to generate" : "All panels already generated"
            return
        }

        errorMessage = nil
        statusMessage = nil
        isGenerating = true
        progressFraction = 0
        progress = .starting
        batchProgress = (done: 0, total: pending.count)

        let runID = UUID()
        generationRunID = runID
        generationProjectID = project.id
        generationTask = Task {
            var failures = 0
            var lastError = ""
            for (index, scene) in pending.enumerated() {
                if !isCurrentRun(runID) { break }
                guard isLive(scene) else { continue }       // deleted while the batch was running
                batchProgress = (done: index, total: pending.count)
                progressFraction = 0
                do {
                    try await generate(scene: scene, project: project, promptOverride: nil, runID: runID)
                } catch is CancellationError {
                    break
                } catch {
                    if !isCurrentRun(runID) { break }
                    failures += 1
                    lastError = "\(scene.title): \(error.localizedDescription)"
                }
            }
            guard isCurrentRun(runID) else { return }
            if failures > 0 {
                errorMessage = "\(failures) of \(pending.count) panels failed: \(lastError)"
            } else {
                progress = .complete
            }
            batchProgress = nil
            isGenerating = false
            generationTask = nil
        }
    }

    // MARK: - Character reference image

    /// Generates a reference image for `character` (see `CharacterReference`) and stores it as
    /// its primary reference image, replacing the old one. Errors and model-check warnings go to
    /// `referenceError` / `referenceWarning` for that character's editor; a failure while that
    /// editor is closed is also reported in `errorMessage`.
    /// Not started while scenes or another reference image are generating.
    /// `styleProject` gives a Character Studio character (no project) the art style and model.
    func generateReferenceImage(for character: StoryCharacter, styleProject: StoryProject? = nil) {
        let project = character.project ?? styleProject ?? selectedProject
        let missingProject = character.isInLibrary
            ? "Choose a story whose style to use for the reference"
            : "The character has no project"
        runReference(
            subjectID: character.id, name: character.name, project: project, missingProject: missingProject,
            request: { (CharacterReference.prompt(for: character, project: $0), CharacterReference.config(for: character, project: $0)) },
            isLive: { character.modelContext != nil && !character.isDeleted },
            store: { data in
                character.primaryReferenceImageData = data
                // A Character Studio character only borrows the style; that story is unchanged.
                character.project?.modifiedAt = Date()
            },
            reportElsewhere: { [weak self] message in
                guard let self, !self.isEditing(character) else { return }
                self.errorMessage = "Reference image for \(character.name) failed: \(message)"
            }
        )
    }

    // MARK: - Setting reference image

    /// Generates a reference image for `setting` (see `SettingReference`): the empty location in
    /// the project's art style, stored as the setting's reference image, which scenes set there
    /// send to Draw Things as a moodboard image. Errors go to `referenceError` for the Setting
    /// editor, and also to `errorMessage` when no Setting editor shows this setting.
    func generateReferenceImage(for setting: StorySetting) {
        runReference(
            subjectID: setting.id, name: setting.name, project: setting.project ?? selectedProject,
            missingProject: "The setting has no project",
            request: { (SettingReference.prompt(for: setting, project: $0), SettingReference.config(for: setting, project: $0)) },
            isLive: { setting.modelContext != nil && !setting.isDeleted },
            store: { data in
                setting.referenceImageData = data
                setting.project?.modifiedAt = Date()
            },
            reportElsewhere: { [weak self] message in
                guard let self, !(self.showingSettingEditor && self.editingSetting?.id == setting.id) else { return }
                self.errorMessage = "Reference image for \(setting.name) failed: \(message)"
            }
        )
    }

    /// Runs one reference image generation for a character or setting (`subjectID`).
    /// Not started while scenes or another reference image are generating.
    private func runReference(
        subjectID: UUID,
        name: String,
        project: StoryProject?,
        missingProject: String,
        request: (StoryProject) -> (prompt: String, config: DrawThingsGenerationConfig),
        isLive: @escaping () -> Bool,
        store: @escaping (Data) -> Void,
        reportElsewhere: @escaping (String) -> Void
    ) {
        guard !isGenerating, !isGeneratingReference else { return }
        let note = { (message: String) in ReferenceNote(subjectID: subjectID, message: message) }
        referenceWarning = nil
        guard let project else {
            referenceError = note(missingProject)
            return
        }
        guard !project.baseModelName.isEmpty else {
            referenceError = note("Please set a model in project settings")
            return
        }
        if let error = localModelCheckError(project) {
            referenceError = note(error)
            return
        }
        referenceWarning = modelWarning.map(note)

        referenceError = nil
        referenceProgressFraction = 0
        referenceSubjectID = subjectID
        referenceSubjectName = name
        let runID = UUID()
        referenceRunID = runID
        let (prompt, config) = request(project)

        referenceTask = Task {
            let isCurrent = { [weak self] in self?.referenceRunID == runID && !Task.isCancelled }
            do {
                if client == nil { client = AppSettings.shared.createDrawThingsClient() }
                guard let client else { throw DrawThingsError.connectionFailed("No client available") }
                guard await client.checkConnection() else {
                    throw DrawThingsError.connectionFailed("Draw Things is not reachable")
                }
                let images = try await client.generateImage(
                    prompt: prompt, config: config,
                    onProgress: { [weak self] progress in
                        guard isCurrent() else { return }
                        self?.referenceProgressFraction = progress.fraction
                    }
                )
                try Task.checkCancellation()
                guard isCurrent() else { return }
                guard isLive() else {
                    logger.info("\(name) was deleted during reference generation; result discarded")
                    finishReference()
                    return
                }
                guard let image = images.first, let data = Self.pngData(image) else {
                    throw DrawThingsError.invalidResponse
                }
                store(data)
            } catch is CancellationError {
                // cancelReferenceGeneration() already reset the state.
                return
            } catch {
                guard isCurrent() else { return }
                referenceError = note(error.localizedDescription)
                reportElsewhere(error.localizedDescription)
            }
            guard isCurrent() else { return }
            finishReference()
        }
    }

    /// Cancels the reference image generation; its late result is ignored.
    func cancelReferenceGeneration() {
        referenceTask?.cancel()
        referenceRunID = UUID()
        finishReference()
    }

    private func finishReference() {
        referenceTask = nil
        referenceSubjectID = nil
        referenceSubjectName = nil
        referenceProgressFraction = 0
    }

    /// Character shown in Character Studio's editor, which shows its own errors.
    @Published var characterStudioCharacterID: UUID?

    /// The Character Editor for `character` is open (as a sheet or in Character Studio).
    private func isEditing(_ character: StoryCharacter) -> Bool {
        (showingCharacterEditor && editingCharacter?.id == character.id)
            || characterStudioCharacterID == character.id
    }

    private static func pngData(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    /// Cancels the current run. Its late result is ignored (see `generationRunID`); a user cancel
    /// shows a neutral status, not an error.
    func cancelGeneration() {
        generationTask?.cancel()
        generationTask = nil
        generationRunID = UUID()
        batchProgress = nil
        isGenerating = false
        progress = .failed("Cancelled")
        statusMessage = "Generation cancelled"
    }

    func checkConnection() async {
        let settings = AppSettings.shared
        client = settings.createDrawThingsClient()
        connectionStatus = .connecting

        guard let client = client else {
            connectionStatus = .error("No client configured")
            return
        }

        let connected = await client.checkConnection()
        connectionStatus = connected ? .connected : .error("Cannot reach Draw Things")
    }

    // MARK: - Variant Management

    func selectVariant(_ variant: SceneVariant) {
        guard let scene = selectedScene else { return }
        // Deselect all variants for this scene
        for v in scene.variants {
            v.isSelected = (v.id == variant.id)
        }
        // Load image from file path (preferred) or fall back to legacy blob.
        scene.generatedImageData = imageDataForVariant(variant)
        selectedProject?.modifiedAt = Date()
    }

    /// Deletes the variant and moves its image file (PNG + JSON sidecar) to the Trash, unless
    /// another variant still uses that file.
    func deleteVariant(_ variant: SceneVariant) {
        guard let context = modelContext, let scene = selectedScene else { return }
        let files = imageFilesToDelete(for: [variant], in: context)
        let wasSelected = variant.isSelected
        let wasApproved = variant.isApproved
        scene.variants.removeAll { $0.id == variant.id }
        if wasApproved {
            scene.isApproved = scene.variants.contains(where: { $0.isApproved })
        }

        if wasSelected, let first = scene.variants.first {
            first.isSelected = true
            scene.generatedImageData = imageDataForVariant(first)
        } else if scene.variants.isEmpty {
            scene.generatedImageData = nil
        }
        selectedProject?.modifiedAt = Date()
        context.delete(variant)
        if wasApproved { onSceneChanged?(scene) }
        guard !files.isEmpty else { return }
        // Save before moving files: an unsaved delete could come back (quit, crash) without its image.
        do {
            try saveContext(context)
        } catch {
            logger.error("Saving after deleting a variant failed, keeping its image: \(error.localizedDescription)")
            return
        }
        trashFiles(files)
    }

    /// Load image data for a variant from its file path (preferred) or legacy imageData blob.
    func imageDataForVariant(_ variant: SceneVariant) -> Data? {
        if let path = variant.imagePath {
            return try? Data(contentsOf: URL(fileURLWithPath: path))
        }
        return variant.imageData
    }

    /// Load NSImage for a variant, using file path when available.
    func imageForVariant(_ variant: SceneVariant) -> NSImage? {
        if let path = variant.imagePath,
           let data = try? Data(contentsOf: URL(fileURLWithPath: path)) {
            return NSImage(data: data)
        }
        if let data = variant.imageData {
            return NSImage(data: data)
        }
        return nil
    }

    func approveVariant(_ variant: SceneVariant) {
        guard let scene = selectedScene else { return }
        for v in scene.variants { v.isApproved = false }
        variant.isApproved = true
        scene.isApproved = true
        selectedProject?.modifiedAt = Date()
        onSceneChanged?(scene)
    }

    func unapproveVariant(_ variant: SceneVariant) {
        guard let scene = selectedScene else { return }
        variant.isApproved = false
        scene.isApproved = scene.variants.contains(where: { $0.isApproved })
        selectedProject?.modifiedAt = Date()
        onSceneChanged?(scene)
    }

    /// Notifies `onSceneChanged` immediately.
    func sceneContentChanged(_ scene: StoryScene) {
        onSceneChanged?(scene)
    }

    /// Debounced (300 ms) notification for per-keystroke scene edits. A pending change for a
    /// different scene is flushed first so it is not lost.
    func scheduleSceneContentChanged(_ scene: StoryScene) {
        if let pending = pendingSceneChange {
            pending.task.cancel()
            if pending.scene.id != scene.id, isLive(pending.scene) { onSceneChanged?(pending.scene) }
        }
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self else { return }
            self.pendingSceneChange = nil
            // The scene may have been deleted during the debounce window.
            guard self.isLive(scene) else { return }
            self.onSceneChanged?(scene)
        }
        pendingSceneChange = (scene, task)
    }

    // MARK: - Reference Image Handling

    func setCharacterReferenceImage(_ character: StoryCharacter, imageData: Data) {
        character.primaryReferenceImageData = imageData
        selectedProject?.modifiedAt = Date()
    }

    func setSettingReferenceImage(_ setting: StorySetting, imageData: Data) {
        setting.referenceImageData = imageData
        selectedProject?.modifiedAt = Date()
    }

    func importReferenceImage(for character: StoryCharacter) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsMultipleSelection = false
        panel.message = "Select a reference image for \(character.name)"

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            // Load off the main actor with a size ceiling to prevent OOM crashes
            // from accidentally large files (allowedContentTypes is a UI hint only).
            Task { [weak self] in
                guard let self else { return }
                let maxBytes = 10 * 1024 * 1024  // 10 MB
                do {
                    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                    let fileSize = (attrs[.size] as? Int) ?? 0
                    guard fileSize <= maxBytes else {
                        self.errorMessage = "Image is too large to use as a reference (max 10 MB)"
                        return
                    }
                    let data = try Data(contentsOf: url)
                    character.primaryReferenceImageData = data
                    self.selectedProject?.modifiedAt = Date()
                } catch {
                    self.errorMessage = "Could not load image: \(error.localizedDescription)"
                }
            }
        }
    }

    func importPoseReference(for scene: StoryScene) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsMultipleSelection = false
        panel.message = "Select an image with the layout and poses for \(scene.title)"

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { [weak self] in
                guard let self else { return }
                let maxBytes = 10 * 1024 * 1024  // 10 MB
                do {
                    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                    let fileSize = (attrs[.size] as? Int) ?? 0
                    guard fileSize <= maxBytes else {
                        self.errorMessage = "Image is too large to use as a pose reference (max 10 MB)"
                        return
                    }
                    let data = try Data(contentsOf: url)
                    guard NSImage(data: data) != nil else {
                        self.errorMessage = "Could not read \(url.lastPathComponent) as an image"
                        return
                    }
                    scene.poseReferenceImageData = data
                    self.selectedProject?.modifiedAt = Date()
                    self.updateAssembledPrompt()
                } catch {
                    self.errorMessage = "Could not load image: \(error.localizedDescription)"
                }
            }
        }
    }

    func importReferenceImage(for setting: StorySetting) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsMultipleSelection = false
        panel.message = "Select a reference image for \(setting.name)"

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            // Load off the main actor with a size ceiling to prevent OOM crashes
            // from accidentally large files (allowedContentTypes is a UI hint only).
            Task { [weak self] in
                guard let self else { return }
                let maxBytes = 10 * 1024 * 1024  // 10 MB
                do {
                    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                    let fileSize = (attrs[.size] as? Int) ?? 0
                    guard fileSize <= maxBytes else {
                        self.errorMessage = "Image is too large to use as a reference (max 10 MB)"
                        return
                    }
                    let data = try Data(contentsOf: url)
                    setting.referenceImageData = data
                    self.selectedProject?.modifiedAt = Date()
                } catch {
                    self.errorMessage = "Could not load image: \(error.localizedDescription)"
                }
            }
        }
    }
}
