//
//  StoryStudioView.swift
//  DrawThingsStudio
//
//  3-column Story Studio view: Navigator | Scene Editor | Preview & Generation
//

import SwiftUI
import SwiftData

struct StoryStudioView: View {
    @ObservedObject var viewModel: StoryStudioViewModel
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StoryProject.modifiedAt, order: .reverse) private var projects: [StoryProject]
    @State private var showingImportSheet = false
    /// Chapters of the selected project when "Add Chapters from Story…" opened, to select the first added one.
    @State private var chapterIDsBeforeImport: Set<UUID> = []
    @State private var comicVM: ComicLayoutViewModel?
    /// Project waiting for the delete confirmation.
    @State private var projectToDelete: StoryProject?
    @Query(filter: #Predicate<StoryCharacter> { $0.isInLibrary }) private var libraryCharacters: [StoryCharacter]
    /// Story character waiting for the "Update from Character Studio" confirmation.
    @State private var characterToUpdate: StoryCharacter?
    /// The variant strip has keyboard focus (←/→ select, Space approves, ⌘⌫ deletes).
    @FocusState private var variantStripFocused: Bool
    /// The chapters list has keyboard focus (↑/↓ move between panels, across chapters).
    @FocusState private var panelListFocused: Bool
    @State private var newChapterTitle = ""

    typealias StudioMode = StoryStudioViewModel.StudioMode

    var body: some View {
        Group {
            if let project = viewModel.selectedProject {
                storyEditorLayout(project: project)
            } else {
                projectPickerView
            }
        }
        .onAppear {
            viewModel.setModelContext(modelContext)
            if comicVM == nil {
                let comic = ComicLayoutViewModel(context: modelContext)
                comicVM = comic
                viewModel.onSceneChanged = { [weak comic] scene in comic?.sceneDidChange(scene) }
                viewModel.onSceneWillBeDeleted = { [weak comic] scene in comic?.sceneWillBeDeleted(scene) }
                viewModel.onChapterWillBeDeleted = { [weak comic] chapter in comic?.chapterWillBeDeleted(chapter) }
                viewModel.onProjectWillBeDeleted = { [weak comic] project in comic?.projectWillBeDeleted(project) }
            }
            comicVM?.selectedProject = viewModel.selectedProject
            comicVM?.chapter = viewModel.selectedChapter
        }
        .onChange(of: viewModel.selectedChapter?.id) { _, _ in
            comicVM?.chapter = viewModel.selectedChapter
        }
        .onChange(of: viewModel.selectedProject?.id) { _, _ in
            comicVM?.selectedProject = viewModel.selectedProject
        }
        .onChange(of: viewModel.studioMode) { _, mode in
            if mode == .comic { comicVM?.chapter = viewModel.selectedChapter }
        }
        .sheet(isPresented: $viewModel.showingNewProjectSheet) {
            NewProjectSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showingImportSheet) {
            StoryImportSheet { project in viewModel.selectProject(project) }
        }
        .onChange(of: viewModel.showingChapterImport) { _, showing in
            if showing { chapterIDsBeforeImport = Set(viewModel.selectedProject?.chapters.map(\.id) ?? []) }
        }
        .sheet(isPresented: $viewModel.showingChapterImport) {
            if let project = viewModel.selectedProject {
                StoryImportSheet(target: project) { project in
                    viewModel.selectFirstChapter(of: project, notIn: chapterIDsBeforeImport)
                }
            }
        }
        .sheet(isPresented: $viewModel.showingCharacterEditor, onDismiss: viewModel.characterEditorDidClose) {
            if let character = viewModel.editingCharacter {
                CharacterEditorView(character: character, viewModel: viewModel)
            }
        }
        .sheet(isPresented: $viewModel.showingSettingEditor, onDismiss: viewModel.updateAssembledPrompt) {
            if let setting = viewModel.editingSetting {
                SettingEditorSheet(setting: setting, viewModel: viewModel)
            }
        }
        .sheet(isPresented: $viewModel.showingProjectSettings, onDismiss: viewModel.updateAssembledPrompt) {
            if let project = viewModel.selectedProject {
                ProjectSettingsSheet(project: project, viewModel: viewModel)
            }
        }
        .alert(
            "Delete Project?",
            isPresented: Binding(get: { projectToDelete != nil }, set: { if !$0 { projectToDelete = nil } }),
            presenting: projectToDelete
        ) { project in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { viewModel.deleteProject(project) }
                .accessibilityIdentifier("storyStudio_confirmDeleteProject")
        } message: { project in
            Text(StoryStudioViewModel.deleteConfirmationMessage(for: project))
        }
        .alert(
            "Update from Character Studio?",
            isPresented: Binding(get: { characterToUpdate != nil }, set: { if !$0 { characterToUpdate = nil } }),
            presenting: characterToUpdate
        ) { character in
            Button("Cancel", role: .cancel) {}
            Button("Update") {
                if let source = CharacterLibrary.source(of: character, in: libraryCharacters) {
                    CharacterLibrary.update(character, from: source, in: modelContext)
                    viewModel.updateAssembledPrompt()
                }
            }
            .accessibilityIdentifier("storyStudio_confirmUpdateCharacter")
        } message: { character in
            Text("\(character.name)'s details in this story are replaced with the Character Studio version. Scenes keep the character.")
        }
    }

    // MARK: - Project Picker (No Project Selected)

    private var projectPickerView: some View {
        VStack(spacing: 24) {
            Image(systemName: "book.pages")
                .font(.system(size: 48))
                .foregroundColor(.neuAccent)

            Text("Story Studio")
                .font(.title)
                .fontWeight(.semibold)

            Text("Create visual narratives with consistent characters")
                .font(.body)
                .foregroundColor(.neuTextSecondary)

            if projects.isEmpty {
                Button(action: { viewModel.showingNewProjectSheet = true }) {
                    Label("Create First Project", systemImage: "plus.circle.fill")
                }
                .buttonStyle(NeumorphicButtonStyle(isProminent: true))
                .accessibilityIdentifier("storyStudio_createFirstProject")
            } else {
                VStack(spacing: 12) {
                    Button(action: { viewModel.showingNewProjectSheet = true }) {
                        Label("New Project", systemImage: "plus.circle")
                    }
                    .buttonStyle(NeumorphicButtonStyle(isProminent: true))
                    .accessibilityIdentifier("storyStudio_newProject")

                    Divider().frame(width: 200)

                    Text("Recent Projects")
                        .font(.headline)
                        .foregroundColor(.neuTextSecondary)

                    ForEach(projects.prefix(5)) { project in
                        Button(action: { viewModel.selectProject(project) }) {
                            HStack(spacing: 12) {
                                if let coverData = project.coverImageData,
                                   let nsImage = NSImage(data: coverData) {
                                    Image(nsImage: nsImage)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .frame(width: 40, height: 40)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                } else {
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(Color.neuAccent.opacity(0.2))
                                        .frame(width: 40, height: 40)
                                        .overlay(
                                            Image(systemName: "book")
                                                .foregroundColor(.neuAccent)
                                        )
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(project.name)
                                        .fontWeight(.medium)
                                    Text("\(project.totalSceneCount) scenes")
                                        .font(.caption)
                                        .foregroundColor(.neuTextSecondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .foregroundColor(.neuTextSecondary)
                            }
                            .padding(10)
                            .frame(width: 300, alignment: .leading)
                        }
                        .buttonStyle(NeumorphicPlainButtonStyle())
                        .accessibilityIdentifier("storyStudio_project_\(project.name)")
                        .contextMenu {
                            Button("Delete…", role: .destructive) { projectToDelete = project }
                        }
                    }
                }
            }

            Button(action: { showingImportSheet = true }) {
                Label("New Comic from Story…", systemImage: "text.book.closed")
            }
            .buttonStyle(NeumorphicButtonStyle())
            .accessibilityIdentifier("storyStudio.newComicFromStory")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .neuBackground()
    }

    // MARK: - 3-Column Editor Layout

    private func storyEditorLayout(project: StoryProject) -> some View {
        HSplitView {
            // Column 1: Navigator
            navigatorColumn(project: project)
                .frame(minWidth: 220, idealWidth: 250, maxWidth: 300)

            if viewModel.studioMode == .comic, let comicVM {
                // Comic mode: page thumbnails | page editor | inspector
                withScript(ComicLayoutView(vm: comicVM))
                    .frame(minWidth: 760)
            } else if let scene = viewModel.selectedScene {
                // Column 2: Scene Editor
                withScript(SceneEditorView(
                    scene: scene,
                    project: project,
                    viewModel: viewModel
                ))
                .frame(minWidth: 350, idealWidth: 450)
            } else {
                withScript(noSceneSelectedView)
                    .frame(minWidth: 350, idealWidth: 450)
            }

            if viewModel.studioMode == .scenes {
                // Column 3: Preview & Generation
                previewColumn(project: project)
                    .frame(minWidth: 280, idealWidth: 320, maxWidth: 400)
            }
        }
    }

    /// The centre column's content with the Script panel beside it when shown. The panel lives
    /// inside the column, not as a split-view column of its own: inserting an `HSplitView` column
    /// squeezes the others to their minimum and pushes the preview column out of the window.
    private func withScript<Content: View>(_ content: Content) -> some View {
        HStack(spacing: 0) {
            // The editor keeps the width its content needs; the script takes what is left.
            content
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
            if viewModel.showingScript, let chapter = viewModel.scriptChapter {
                Divider()
                ChapterScriptView(chapter: chapter) { viewModel.showingScript = false }
                    .frame(minWidth: 220, maxWidth: 380)
            }
        }
    }

    // MARK: - Navigator Column

    private func navigatorColumn(project: StoryProject) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Project header: name and art style get the column's full width, buttons below.
            // (Side by side with the buttons, the text was squeezed to a letter per line whenever
            // the split view narrowed the navigator.)
            VStack(alignment: .leading, spacing: 6) {
                Text(project.name)
                    .font(.headline)
                    .lineLimit(2)
                if let style = project.artStyle, !style.isEmpty {
                    Text(style)
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                        .lineLimit(3)
                        .help(style)
                }
                HStack {
                    Button(action: {
                        viewModel.showingNewProjectSheet = true
                    }) {
                        Image(systemName: "plus.circle")
                            .foregroundColor(.neuTextSecondary)
                    }
                    .buttonStyle(NeumorphicIconButtonStyle())
                    .help("New project")
                    .accessibilityLabel("New project")
                    .accessibilityIdentifier("storyStudio_newProjectFromNav")

                    Button(action: { showingImportSheet = true }) {
                        Image(systemName: "text.book.closed")
                            .foregroundColor(.neuTextSecondary)
                    }
                    .buttonStyle(NeumorphicIconButtonStyle())
                    .help("New comic from story…")
                    .accessibilityLabel("New comic from story")
                    .accessibilityIdentifier("storyStudio.newComicFromStoryNav")

                    Button(action: {
                        viewModel.showingProjectSettings = true
                    }) {
                        Image(systemName: "gearshape")
                            .foregroundColor(.neuTextSecondary)
                    }
                    .buttonStyle(NeumorphicIconButtonStyle())
                    .help("Project settings")
                    .accessibilityLabel("Project settings")
                    .accessibilityIdentifier("storyStudio_projectSettings")

                    Button(action: { viewModel.showingScript.toggle() }) {
                        Image(systemName: "doc.text")
                            .foregroundColor(viewModel.showingScript ? .neuAccent : .neuTextSecondary)
                    }
                    .buttonStyle(NeumorphicIconButtonStyle())
                    .help(viewModel.showingScript ? "Hide original script" : "Show original script")
                    .accessibilityLabel(viewModel.showingScript ? "Hide original script" : "Show original script")
                    .accessibilityAddTraits(viewModel.showingScript ? .isSelected : [])
                    .accessibilityIdentifier("storyStudio.toggleScript")

                    Button(action: {
                        viewModel.selectedProject = nil
                        viewModel.selectedChapter = nil
                        viewModel.selectedScene = nil
                    }) {
                        Image(systemName: "xmark.circle")
                            .foregroundColor(.neuTextSecondary)
                    }
                    .buttonStyle(NeumorphicIconButtonStyle())
                    .help("Close project")
                    .accessibilityLabel("Close project")
                    .accessibilityIdentifier("storyStudio_closeProject")

                    Button(action: { projectToDelete = viewModel.selectedProject }) {
                        Image(systemName: "trash")
                            .foregroundColor(.neuTextSecondary)
                    }
                    .buttonStyle(NeumorphicIconButtonStyle())
                    .help("Delete project")
                    .accessibilityLabel("Delete project")
                    .accessibilityIdentifier("storyStudio_deleteProject")
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)

            modeSwitch
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // Chapters & Scenes
                    chaptersSection(project: project)

                    Divider().padding(.horizontal, 12)

                    // Characters
                    charactersSection(project: project)

                    Divider().padding(.horizontal, 12)

                    // Settings
                    settingsSection(project: project)
                }
                .padding(.vertical, 8)
            }
        }
        .neuBackground()
    }

    /// "Scenes | Comic" segmented switch (buttons, so each segment has its own identifier).
    private var modeSwitch: some View {
        HStack(spacing: 0) {
            modeButton("Scenes", icon: "film", target: .scenes, id: "storyStudio.modeScenes")
            modeButton("Comic", icon: "rectangle.3.group", target: .comic, id: "storyStudio.modeComic")
        }
        .padding(3)
        .neuInset(cornerRadius: 8)
    }

    private func modeButton(_ title: String, icon: String, target: StudioMode, id: String) -> some View {
        let active = viewModel.studioMode == target
        return Button {
            viewModel.studioMode = target
        } label: {
            Label(title, systemImage: icon)
                .font(.caption)
                .fontWeight(active ? .semibold : .regular)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? Color.neuAccent.opacity(0.2) : Color.clear)
                )
                .foregroundColor(active ? .neuAccent : .neuTextSecondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Shortcut.switchMode.tooltip(target == .comic ? "Show the comic page layout" : "Show the panel editor"))
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    // MARK: - Chapters Section

    private func chaptersSection(project: StoryProject) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                NeuSectionHeader("Chapters", icon: "book")
                Spacer()
                Button(action: {
                    newChapterTitle = ""
                    viewModel.showingNewChapterSheet = true
                }) {
                    Image(systemName: "plus")
                        .font(.caption)
                }
                .buttonStyle(NeumorphicIconButtonStyle())
                .help(Shortcut.newChapter.tooltip("New chapter"))
                .accessibilityIdentifier("storyStudio_addChapter")

                Button(action: { viewModel.showingChapterImport = true }) {
                    Image(systemName: "text.book.closed")
                        .font(.caption)
                }
                .buttonStyle(NeumorphicIconButtonStyle())
                .help("Add chapters from story…")
                .accessibilityLabel("Add chapters from story")
                .accessibilityIdentifier("storyStudio_addChaptersFromStory")
            }
            .padding(.horizontal, 12)

            ForEach(project.sortedChapters) { chapter in
                VStack(alignment: .leading, spacing: 2) {
                    // Chapter header
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundColor(.neuTextSecondary)
                        Text(chapter.title)
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .foregroundColor(viewModel.selectedChapter?.id == chapter.id ? .neuAccent : .primary)
                        Spacer()
                        Button(action: {
                            viewModel.selectedChapter = chapter
                            viewModel.addScene(title: "New Scene", to: chapter)
                        }) {
                            Image(systemName: "plus")
                                .font(.caption2)
                        }
                        .buttonStyle(NeumorphicIconButtonStyle())
                        .accessibilityIdentifier("storyStudio_addScene_\(chapter.title)")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        viewModel.selectedChapter = chapter
                    }
                    .contextMenu {
                        Button("Generate chapter") { viewModel.generateChapter(chapter) }
                            .disabled(viewModel.isGenerating)
                        Button("Generate all ungenerated") { viewModel.generateAllUngenerated() }
                            .disabled(viewModel.isGenerating)
                    }

                    // Scenes in chapter
                    ForEach(chapter.sortedScenes) { scene in
                        sceneRow(scene: scene)
                    }
                }
            }
            .focusable()
            .focused($panelListFocused)
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                guard press.modifiers.held.isEmpty else { return .ignored }
                viewModel.selectAdjacentScene(by: press.key == .upArrow ? -1 : 1)
                return .handled
            }
        }
        .alert("New Chapter", isPresented: $viewModel.showingNewChapterSheet) {
            TextField("Chapter title", text: $newChapterTitle)
            Button("Cancel", role: .cancel) {}
            Button("Add") {
                viewModel.addChapter(title: StoryStudioViewModel.chapterTitle(newChapterTitle, existing: project.chapters.count))
            }
        }
    }

    private func sceneRow(scene: StoryScene) -> some View {
        HStack(spacing: 8) {
            Image(systemName: scene.isApproved ? "checkmark.circle.fill" : "circle")
                .font(.caption)
                .foregroundColor(scene.isApproved ? .green : .neuTextSecondary)

            Text(scene.title)
                .font(.caption)
                .lineLimit(1)
                .foregroundColor(viewModel.selectedScene?.id == scene.id ? .neuAccent : .primary)

            Spacer()

            if scene.generatedImageData != nil {
                Image(systemName: "photo")
                    .font(.caption2)
                    .foregroundColor(.neuTextSecondary)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(viewModel.selectedScene?.id == scene.id ? Color.neuSurface : Color.clear)
        )
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.selectScene(scene)
            panelListFocused = true
        }
        .contextMenu {
            Button("Delete Scene", role: .destructive) {
                viewModel.deleteScene(scene)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(scene.title)
        .accessibilityValue(AccessibilityText.panelValue(isApproved: scene.isApproved,
                                                         hasImage: scene.generatedImageData != nil))
        .accessibilityAddTraits(viewModel.selectedScene?.id == scene.id ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { viewModel.selectScene(scene) }
        .accessibilityAction(named: "Delete Scene") { viewModel.deleteScene(scene) }
        .accessibilityIdentifier("storyStudio_scene_\(scene.title)")
    }

    // MARK: - Characters Section

    private var sortedLibraryCharacters: [StoryCharacter] {
        libraryCharacters.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func charactersSection(project: StoryProject) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                NeuSectionHeader("Characters", icon: "person.2")
                Spacer()
                Menu {
                    Button("New Character") {
                        viewModel.newStoryCharacter(in: project)
                    }
                    .accessibilityIdentifier("storyStudio_newCharacter")
                    Section("From Character Studio") {
                        if libraryCharacters.isEmpty {
                            Text("No characters in Character Studio")
                        }
                        ForEach(sortedLibraryCharacters) { source in
                            Button(source.name) {
                                CharacterLibrary.addToProject(source, project: project, in: modelContext)
                            }
                            .disabled(project.characters.contains { $0.libraryCharacterId == source.id })
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("New character, or one from Character Studio")
                .accessibilityLabel("Add character")
                .accessibilityIdentifier("storyStudio_addCharacter")
            }
            .padding(.horizontal, 12)

            ForEach(project.characters.sorted(by: { $0.sortOrder < $1.sortOrder })) { character in
                HStack(spacing: 8) {
                    CharacterThumbnail(character: character, size: 24)

                    Text(character.name)
                        .font(.caption)
                        .lineLimit(1)

                    Spacer()

                    if character.loraFilename != nil {
                        Image(systemName: "link")
                            .font(.caption2)
                            .foregroundColor(.neuTextSecondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.editingCharacter = character
                    viewModel.showingCharacterEditor = true
                }
                .contextMenu {
                    if viewModel.selectedScene != nil {
                        Button("Add to Current Scene") {
                            viewModel.addCharacterToScene(character)
                        }
                    }
                    Divider()
                    Button("Edit") {
                        viewModel.editingCharacter = character
                        viewModel.showingCharacterEditor = true
                    }
                    if CharacterLibrary.source(of: character, in: libraryCharacters) != nil {
                        Button("Update from Character Studio…") { characterToUpdate = character }
                    } else if let match = CharacterLibrary.sameNamed(as: character, in: libraryCharacters) {
                        Button("Link to \(match.name) in Character Studio") {
                            CharacterLibrary.addToLibrary(character, in: modelContext)
                        }
                    } else {
                        Button("Add to Character Studio") {
                            CharacterLibrary.addToLibrary(character, in: modelContext)
                        }
                    }
                    Divider()
                    Button("Delete", role: .destructive) {
                        viewModel.deleteCharacter(character)
                    }
                }
                .accessibilityIdentifier("storyStudio_character_\(character.name)")
            }
        }
    }

    // MARK: - Settings Section

    private func settingsSection(project: StoryProject) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                NeuSectionHeader("Settings", icon: "map")
                Spacer()
                Button(action: {
                    let setting = StorySetting(name: "New Setting", sortOrder: project.settings.count)
                    setting.project = project
                    project.settings.append(setting)
                    viewModel.editingSetting = setting
                    viewModel.showingSettingEditor = true
                }) {
                    Image(systemName: "plus")
                        .font(.caption)
                }
                .buttonStyle(NeumorphicIconButtonStyle())
                .accessibilityIdentifier("storyStudio_addSetting")
            }
            .padding(.horizontal, 12)

            ForEach(project.settings.sorted(by: { $0.sortOrder < $1.sortOrder })) { setting in
                HStack(spacing: 8) {
                    Image(systemName: "mappin.circle")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)

                    Text(setting.name)
                        .font(.caption)
                        .lineLimit(1)

                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.editingSetting = setting
                    viewModel.showingSettingEditor = true
                }
                .contextMenu {
                    Button("Edit") {
                        viewModel.editingSetting = setting
                        viewModel.showingSettingEditor = true
                    }
                    Button("Delete", role: .destructive) {
                        viewModel.deleteSetting(setting)
                    }
                }
                .accessibilityIdentifier("storyStudio_setting_\(setting.name)")
            }
        }
    }

    // MARK: - No Scene Selected

    private var noSceneSelectedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "text.below.photo")
                .font(.system(size: 36))
                .foregroundColor(.neuTextSecondary)
            Text("Select a Scene")
                .font(.title3)
            Text("Choose a scene from the navigator\nor create a new one.")
                .font(.callout)
                .foregroundColor(.neuTextSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .neuBackground()
    }

    // MARK: - Preview & Generation Column

    private func previewColumn(project: StoryProject) -> some View {
        VStack(spacing: 0) {
            // Connection status
            HStack {
                NeuStatusBadge(
                    color: connectionStatusColor,
                    text: viewModel.connectionStatus.displayText
                )
                .accessibilityLabel("Draw Things: \(viewModel.connectionStatus.displayText)")
                Spacer()
                Button(action: {
                    Task { await viewModel.checkConnection() }
                }) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.caption)
                }
                .buttonStyle(NeumorphicIconButtonStyle())
                .help("Check the connection to Draw Things")
                .accessibilityLabel("Check connection")
                .accessibilityIdentifier("storyStudio_checkConnection")
            }
            .padding(12)

            Divider()

            ScrollView {
                VStack(spacing: 16) {
                    // Image preview
                    imagePreviewSection

                    // Variants
                    if let scene = viewModel.selectedScene, !scene.variants.isEmpty {
                        variantsSection(scene: scene)
                    }

                    // Assembled prompt preview
                    if !viewModel.assembledPromptPreview.isEmpty {
                        promptPreviewSection
                    }

                    // Generation controls
                    generationControlsSection
                }
                .padding(12)
            }
        }
        .neuBackground()
    }

    private var imagePreviewSection: some View {
        VStack(spacing: 8) {
            if let scene = viewModel.selectedScene,
               let imageData = scene.generatedImageData,
               let nsImage = NSImage(data: imageData) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .neuCard(cornerRadius: 12)

                // Show the prompt the selected variant was generated with (#4)
                if let variant = scene.selectedVariant, !variant.prompt.isEmpty {
                    Text(variant.prompt)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(.neuTextSecondary)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                        .neuInset(cornerRadius: 6)
                }

                // Per-variant approve button (#6)
                if let variant = scene.selectedVariant {
                    HStack(spacing: 6) {
                        if variant.isApproved {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                            Text("Approved")
                                .font(.caption)
                                .foregroundColor(.green)
                            Spacer()
                            Button("Unapprove") { viewModel.unapproveVariant(variant) }
                                .buttonStyle(NeumorphicButtonStyle())
                                .help(Shortcut.approveVariant.tooltip("Unapprove this variant"))
                        } else {
                            Spacer()
                            Button(action: { viewModel.approveVariant(variant) }) {
                                Label("Approve", systemImage: "checkmark.circle")
                            }
                            .buttonStyle(NeumorphicButtonStyle())
                            .help(Shortcut.approveVariant.tooltip("Approve this variant"))
                        }
                    }
                }
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.neuBackground.opacity(0.5))
                    .frame(height: 200)
                    .overlay(
                        VStack(spacing: 8) {
                            Image(systemName: "photo")
                                .font(.title)
                                .foregroundColor(.neuTextSecondary)
                            Text("No image generated")
                                .font(.caption)
                                .foregroundColor(.neuTextSecondary)
                        }
                    )
                    .neuInset(cornerRadius: 12)
            }
        }
    }

    private func variantsSection(scene: StoryScene) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            NeuSectionHeader("Variants (\(scene.variants.count))")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(scene.sortedVariants) { variant in
                        variantThumbnail(variant: variant)
                    }
                }
                .padding(4)
            }
            .focusable()
            .focused($variantStripFocused)
            .onKeyPress(keys: [.leftArrow, .rightArrow, .space, .delete]) { press in
                handleVariantKey(press)
            }
            .help("Click a variant, then use ← → to choose, Space to approve, ⌘⌫ to delete")
        }
    }

    /// Keys on the focused variant strip. ⌘⌫ deletes the selected variant (its image goes to the Trash).
    private func handleVariantKey(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .leftArrow where press.modifiers.held.isEmpty:
            viewModel.selectAdjacentVariant(by: -1)
        case .rightArrow where press.modifiers.held.isEmpty:
            viewModel.selectAdjacentVariant(by: 1)
        case .space where press.modifiers.held.isEmpty:
            viewModel.toggleApprovalOfSelectedVariant()
        case .delete where press.modifiers.held == .command:
            guard let variant = viewModel.selectedScene?.selectedVariant else { return .ignored }
            viewModel.deleteVariant(variant)
        default:
            return .ignored
        }
        return .handled
    }

    private func variantThumbnail(variant: SceneVariant) -> some View {
        let variants = viewModel.selectedScene?.sortedVariants ?? []
        let index = variants.firstIndex(where: { $0.id == variant.id }) ?? 0
        return ZStack(alignment: .topTrailing) {
            Group {
                // Load from file path (preferred) or legacy imageData blob.
                if let nsImage = viewModel.imageForVariant(variant) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 60, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        // Tint selected thumbnail (#5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(variant.isSelected ? Color.neuAccent.opacity(0.18) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(variant.isSelected ? Color.neuAccent : Color.neuBackground.opacity(0.3), lineWidth: variant.isSelected ? 3 : 1)
                        )
                } else {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.neuBackground)
                        .frame(width: 60, height: 60)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(variant.isSelected ? Color.neuAccent : Color.clear, lineWidth: 3)
                        )
                }
            }

            // Approved checkmark badge (#6)
            if variant.isApproved {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundColor(.green)
                    .background(Circle().fill(Color.neuBackground).padding(1))
                    .offset(x: 4, y: -4)
            }
        }
        .onTapGesture {
            viewModel.selectVariant(variant)
            variantStripFocused = true
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AccessibilityText.variantLabel(index: index, count: variants.count))
        .accessibilityValue(AccessibilityText.variantValue(isApproved: variant.isApproved, isSelected: variant.isSelected))
        .accessibilityAddTraits(variant.isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { viewModel.selectVariant(variant) }
        .accessibilityAction(named: variant.isApproved ? "Unapprove" : "Approve") {
            if variant.isApproved { viewModel.unapproveVariant(variant) } else { viewModel.approveVariant(variant) }
        }
        .accessibilityAction(named: "Delete") { viewModel.deleteVariant(variant) }
        .contextMenu {
            Button("Select") { viewModel.selectVariant(variant) }
            Divider()
            if variant.isApproved {
                Button("Unapprove") { viewModel.unapproveVariant(variant) }
            } else {
                Button("Approve") { viewModel.approveVariant(variant) }
            }
            Divider()
            Button("Delete", role: .destructive) { viewModel.deleteVariant(variant) }
        }
    }

    private var promptPreviewSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            NeuSectionHeader("Assembled Prompt")
            Text(viewModel.assembledPromptPreview)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.neuTextSecondary)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .neuInset(cornerRadius: 8)
        }
    }

    private var generationControlsSection: some View {
        VStack(spacing: 10) {
            if viewModel.isGenerating {
                NeumorphicProgressBar(value: viewModel.progressFraction)
                if let batch = viewModel.batchProgress {
                    Text("Panel \(min(batch.done + 1, batch.total)) of \(batch.total)")
                        .font(.caption)
                        .fontWeight(.medium)
                        .accessibilityIdentifier("storyStudio_batchProgress")
                }
                Text(viewModel.progress.description)
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)

                Button("Cancel") {
                    viewModel.cancelGeneration()
                }
                .buttonStyle(NeumorphicButtonStyle())
            } else {
                HStack(spacing: 10) {
                    Button(action: { viewModel.generateScene() }) {
                        Label("Generate", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(NeumorphicButtonStyle(isProminent: true))
                    .disabled(viewModel.selectedScene == nil)
                    .help(Shortcut.generatePanel.tooltip("Generate this panel"))
                    .accessibilityIdentifier("storyStudio_generate")

                    Button {
                        ImageStorageManager.shared.openStoryStudioDirectory()
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(NeumorphicIconButtonStyle())
                    .help("Open Story Studio images folder")
                    .accessibilityLabel("Open Story Studio images folder")
                }

                HStack(spacing: 10) {
                    Button("Generate chapter") {
                        if let chapter = viewModel.selectedChapter { viewModel.generateChapter(chapter) }
                    }
                    .buttonStyle(NeumorphicButtonStyle())
                    .disabled(viewModel.selectedChapter == nil)
                    .accessibilityIdentifier("storyStudio_generateChapter")

                    Button("Generate all ungenerated") {
                        viewModel.generateAllUngenerated()
                    }
                    .buttonStyle(NeumorphicButtonStyle())
                    .accessibilityIdentifier("storyStudio_generateAll")
                }
            }

            if let error = viewModel.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .neuInset(cornerRadius: 6)
            } else if let status = viewModel.statusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("storyStudio_statusMessage")
            }

            if let warning = viewModel.modelWarning {
                Text(warning)
                    .font(.caption)
                    .foregroundColor(.orange)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .neuInset(cornerRadius: 6)
                    .accessibilityIdentifier("storyStudio_modelWarning")
            }
        }
    }

    private var connectionStatusColor: Color {
        switch viewModel.connectionStatus {
        case .disconnected: return .secondary
        case .connecting: return .orange
        case .connected: return .green
        case .error: return .red
        }
    }
}

// MARK: - New Project Sheet

struct NewProjectSheet: View {
    @ObservedObject var viewModel: StoryStudioViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var description = ""
    @State private var genre = ""
    @State private var artStyle = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(spacing: 20) {
            Text("New Story Project")
                .font(.title2)
                .fontWeight(.semibold)

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Project Name")
                        .font(.headline)
                    TextField("My Story", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .focused($nameFocused)
                        .onAppear { focusSoon($nameFocused) }
                        .onAppear { focusSoon($nameFocused) }
                        .accessibilityIdentifier("newProject_name")
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Description (optional)")
                        .font(.headline)
                    TextField("A brief description of your story", text: $description)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Genre")
                            .font(.headline)
                        TextField("Fantasy, Sci-Fi...", text: $genre)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Art Style")
                            .font(.headline)
                        ArtStyleField(text: $artStyle, accessibilityID: "newProject.artStyle")
                    }
                }
            }

            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Spacer()

                Button("Create") {
                    viewModel.createProject(
                        name: name.isEmpty ? "Untitled Project" : name,
                        description: description,
                        genre: genre.isEmpty ? nil : genre,
                        artStyle: artStyle.isEmpty ? nil : artStyle
                    )
                    dismiss()
                }
                .buttonStyle(NeumorphicButtonStyle(isProminent: true))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("newProject_create")
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}

// MARK: - Setting Editor Sheet

struct SettingEditorSheet: View {
    @Bindable var setting: StorySetting
    @ObservedObject var viewModel: StoryStudioViewModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(spacing: 20) {
            Text("Edit Setting")
                .font(.title2)
                .fontWeight(.semibold)

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Name")
                        .font(.headline)
                    TextField("Setting name", text: $setting.name)
                        .textFieldStyle(.roundedBorder)
                        .focused($nameFocused)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Prompt Fragment")
                        .font(.headline)
                    TextField("enchanted forest, tall trees, dappled light", text: $setting.promptFragment)
                        .textFieldStyle(.roundedBorder)
                    Text("Describes this location for prompt assembly")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                }

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Time of Day")
                            .font(.headline)
                        TextField("dawn, dusk...", text: Binding(
                            get: { setting.timeOfDay ?? "" },
                            set: { setting.timeOfDay = $0.isEmpty ? nil : $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Weather")
                            .font(.headline)
                        TextField("rainy, sunny...", text: Binding(
                            get: { setting.weather ?? "" },
                            set: { setting.weather = $0.isEmpty ? nil : $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Lighting")
                            .font(.headline)
                        TextField("dramatic, soft...", text: Binding(
                            get: { setting.lighting ?? "" },
                            set: { setting.lighting = $0.isEmpty ? nil : $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Negative Prompt Fragment (optional)")
                        .font(.headline)
                    TextField("Things to avoid in this setting", text: Binding(
                        get: { setting.negativePromptFragment ?? "" },
                        set: { setting.negativePromptFragment = $0.isEmpty ? nil : $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                }

                // Reference image
                VStack(alignment: .leading, spacing: 6) {
                    Text("Reference Image")
                        .font(.headline)

                    if let refData = setting.referenceImageData,
                       let nsImage = NSImage(data: refData) {
                        HStack {
                            Image(nsImage: nsImage)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxHeight: 100)
                                .clipShape(RoundedRectangle(cornerRadius: 8))

                            VStack(spacing: 8) {
                                Button("Replace") {
                                    viewModel.importReferenceImage(for: setting)
                                }
                                .buttonStyle(NeumorphicPlainButtonStyle())

                                Button("Remove") {
                                    setting.referenceImageData = nil
                                }
                                .buttonStyle(NeumorphicPlainButtonStyle())
                                .disabled(isGeneratingThisReference)
                            }
                        }
                    } else {
                        Button(action: { viewModel.importReferenceImage(for: setting) }) {
                            Label("Import Reference", systemImage: "photo.on.rectangle")
                        }
                        .buttonStyle(NeumorphicPlainButtonStyle())
                    }

                    generateReferenceControls
                    Text("Scenes set here send this image to Draw Things as a moodboard reference")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                }
            }

            HStack {
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private var isGeneratingThisReference: Bool {
        viewModel.referenceSubjectID == setting.id
    }

    @ViewBuilder
    private var generateReferenceControls: some View {
        HStack(spacing: 8) {
            if isGeneratingThisReference {
                ProgressView(value: viewModel.referenceProgressFraction)
                    .frame(width: 120)
                Button("Cancel") { viewModel.cancelReferenceGeneration() }
                    .buttonStyle(NeumorphicPlainButtonStyle())
                    .accessibilityIdentifier("settingEditor_cancelGenerateRef")
            } else {
                Button { viewModel.generateReferenceImage(for: setting) } label: {
                    Label(setting.referenceImageData == nil ? "Generate" : "Regenerate", systemImage: "wand.and.stars")
                }
                .buttonStyle(NeumorphicPlainButtonStyle())
                .disabled(generateDisabledReason != nil)
                .help(generateDisabledReason
                      ?? "Generate an empty view of this location in the project's art style with Draw Things")
                .accessibilityIdentifier("settingEditor_generateRef")
                if let reason = generateDisabledReason {
                    Text(reason)
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                        .lineLimit(2)
                }
            }
        }
        if let warning = viewModel.referenceWarning, warning.subjectID == setting.id {
            Text(warning.message)
                .font(.caption)
                .foregroundColor(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settingEditor_generateRefWarning")
        }
        if let error = viewModel.referenceError, error.subjectID == setting.id, !isGeneratingThisReference {
            Text(error.message)
                .font(.caption)
                .foregroundColor(.red)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settingEditor_generateRefError")
        }
    }

    /// Why Generate is unavailable right now (nil = available).
    private var generateDisabledReason: String? {
        if viewModel.isGenerating { return "Wait for scene generation to finish" }
        if viewModel.isGeneratingReference {
            return "Wait for the reference image of \(viewModel.referenceSubjectName ?? "another subject") to finish"
        }
        return nil
    }
}

// MARK: - Project Settings Sheet

struct ProjectSettingsSheet: View {
    @Bindable var project: StoryProject
    @ObservedObject var viewModel: StoryStudioViewModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var assetManager = DrawThingsAssetManager.shared
    @Query(sort: \ModelConfig.name) private var modelConfigs: [ModelConfig]

    @State private var isPresetExpanded = false
    @State private var presetSearchText = ""
    @State private var selectedPresetID: String = ""
    @FocusState private var isPresetSearchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Project Settings")
                    .font(.title2)
                    .fontWeight(.semibold)
                Spacer()
                Button("Done") {
                    project.modifiedAt = Date()
                    dismiss()
                }
                .buttonStyle(NeumorphicButtonStyle(isProminent: true))
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("projectSettings_done")
            }
            .padding(20)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // Project identity
                    projectIdentitySection

                    Divider()

                    // Generation defaults
                    generationDefaultsSection

                    Divider()

                    // Negative prompt
                    negativePromptSection

                    Divider()

                    // Comic page settings
                    comicSettingsSection
                }
                .padding(20)
            }
        }
        .frame(minWidth: 560, maxWidth: 560, minHeight: 500, maxHeight: 700)
    }

    // MARK: - Comic Settings

    private var comicSettingsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            NeuSectionHeader("Comic", icon: "rectangle.3.group")

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Page Size")
                        .font(.subheadline)
                        .foregroundColor(.neuTextSecondary)
                    Picker("Page Size", selection: $project.comicPageSize) {
                        Text("US Comic (6.625 × 10.25 in)").tag("usComic")
                        Text("A4 (8.27 × 11.69 in)").tag("a4")
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 230)
                    .accessibilityIdentifier("projectSettings_comicPageSize")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Export DPI")
                        .font(.subheadline)
                        .foregroundColor(.neuTextSecondary)
                    Picker("Export DPI", selection: $project.comicDPI) {
                        ForEach([150, 200, 300, 400, 600], id: \.self) { dpi in
                            Text("\(dpi)").tag(dpi)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 90)
                    .accessibilityIdentifier("projectSettings_comicDPI")
                }
            }

            Toggle("Right-to-left reading (manga)", isOn: $project.comicReadingRTL)
                .accessibilityIdentifier("projectSettings_comicRTL")
            Text("Mirrors page layouts. Re-layout pages to re-flow existing balloons.")
                .font(.caption)
                .foregroundColor(.neuTextSecondary)
        }
    }

    // MARK: - Project Identity

    private var projectIdentitySection: some View {
        VStack(alignment: .leading, spacing: 16) {
            NeuSectionHeader("Project", icon: "book.pages")

            VStack(alignment: .leading, spacing: 4) {
                Text("Name")
                    .font(.subheadline)
                    .foregroundColor(.neuTextSecondary)
                TextField("Project name", text: $project.name)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Description")
                    .font(.subheadline)
                    .foregroundColor(.neuTextSecondary)
                TextField("A brief description", text: $project.projectDescription)
                    .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Genre")
                        .font(.subheadline)
                        .foregroundColor(.neuTextSecondary)
                    TextField("Fantasy, Sci-Fi...", text: Binding(
                        get: { project.genre ?? "" },
                        set: { project.genre = $0.isEmpty ? nil : $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Art Style")
                        .font(.subheadline)
                        .foregroundColor(.neuTextSecondary)
                    ArtStyleField(text: Binding(
                        get: { project.artStyle ?? "" },
                        set: { project.artStyle = $0.isEmpty ? nil : $0 }
                    ), accessibilityID: "projectSettings.artStyle")
                    Text("Prepended to every scene prompt")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                }
            }
        }
    }

    // MARK: - Generation Defaults

    private var generationDefaultsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            NeuSectionHeader("Generation Defaults", icon: "gearshape")
            Text("These settings apply to all scenes unless overridden per-scene.")
                .font(.caption)
                .foregroundColor(.neuTextSecondary)

            // Config preset picker
            configPresetPicker

            // Model selector
            ModelSelectorView(
                availableModels: assetManager.allModels,
                selection: $project.baseModelName,
                isLoading: assetManager.isLoading || assetManager.isCloudLoading,
                localModels: assetManager.models,
                onRefresh: { Task { await assetManager.forceRefresh() } }
            )
            .accessibilityIdentifier("projectSettings_model")

            // Sampler
            VStack(alignment: .leading, spacing: 4) {
                Text("Sampler")
                    .font(.subheadline)
                    .foregroundColor(.neuTextSecondary)
                SimpleSearchableDropdown(
                    title: "Sampler",
                    items: DrawThingsSampler.builtIn.map { $0.name },
                    selection: $project.baseSampler
                )
            }

            // Dimensions
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Width")
                        .font(.subheadline)
                        .foregroundColor(.neuTextSecondary)
                    TextField("1024", value: $project.outputWidth, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 100)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Height")
                        .font(.subheadline)
                        .foregroundColor(.neuTextSecondary)
                    TextField("1024", value: $project.outputHeight, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 100)
                }

                // Quick dimension presets
                VStack(alignment: .leading, spacing: 4) {
                    Text("Presets")
                        .font(.subheadline)
                        .foregroundColor(.neuTextSecondary)
                    HStack(spacing: 6) {
                        Button("1:1") {
                            project.outputWidth = 1024
                            project.outputHeight = 1024
                        }
                        .buttonStyle(NeumorphicPlainButtonStyle())
                        .font(.caption)

                        Button("3:4") {
                            project.outputWidth = 832
                            project.outputHeight = 1216
                        }
                        .buttonStyle(NeumorphicPlainButtonStyle())
                        .font(.caption)

                        Button("4:3") {
                            project.outputWidth = 1216
                            project.outputHeight = 832
                        }
                        .buttonStyle(NeumorphicPlainButtonStyle())
                        .font(.caption)

                        Button("16:9") {
                            project.outputWidth = 1344
                            project.outputHeight = 768
                        }
                        .buttonStyle(NeumorphicPlainButtonStyle())
                        .font(.caption)
                    }
                }
            }

            // Steps, Guidance, Shift
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Steps")
                        .font(.subheadline)
                        .foregroundColor(.neuTextSecondary)
                    TextField("8", value: $project.baseSteps, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Guidance Scale")
                        .font(.subheadline)
                        .foregroundColor(.neuTextSecondary)
                    HStack {
                        Slider(
                            value: Binding(
                                get: { Double(project.baseGuidanceScale) },
                                set: { project.baseGuidanceScale = Float($0) }
                            ),
                            in: 0...30,
                            step: 0.5
                        )
                        Text(String(format: "%.1f", project.baseGuidanceScale))
                            .font(.system(.caption, design: .monospaced))
                            .frame(width: 36)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Shift")
                        .font(.subheadline)
                        .foregroundColor(.neuTextSecondary)
                    HStack {
                        Slider(
                            value: Binding(
                                get: { Double(project.baseShift) },
                                set: { project.baseShift = Float($0) }
                            ),
                            in: 0...10,
                            step: 0.1
                        )
                        Text(String(format: "%.1f", project.baseShift))
                            .font(.system(.caption, design: .monospaced))
                            .frame(width: 36)
                    }
                }

                ClipSkipField(
                    value: Binding(get: { project.baseClipSkip }, set: { project.baseClipSkip = $0 }),
                    accessibilityIdentifier: "projectSettings_clipSkip"
                )
            }

            // Refiner model
            VStack(alignment: .leading, spacing: 4) {
                Text("Refiner Model")
                    .font(.subheadline)
                    .foregroundColor(.neuTextSecondary)
                TextField("Refiner model filename…", text: Binding(
                    get: { project.baseRefinerModel ?? "" },
                    set: { project.baseRefinerModel = $0.isEmpty ? nil : $0 }
                ))
                .textFieldStyle(.roundedBorder)
            }

            if let rm = project.baseRefinerModel, !rm.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Refiner Start")
                        .font(.subheadline)
                        .foregroundColor(.neuTextSecondary)
                    HStack {
                        Slider(
                            value: Binding(
                                get: { Double(project.baseRefinerStart ?? 0.7) },
                                set: { project.baseRefinerStart = Float($0) }
                            ),
                            in: 0...1,
                            step: 0.01
                        )
                        Text(String(format: "%.0f%%", (project.baseRefinerStart ?? 0.7) * 100))
                            .font(.system(.caption, design: .monospaced))
                            .frame(width: 40)
                    }
                }
            }
        }
    }

    // MARK: - Config Preset Picker

    private var filteredPresets: [ModelConfig] {
        if presetSearchText.isEmpty {
            return modelConfigs
        }
        return modelConfigs.filter { $0.name.localizedCaseInsensitiveContains(presetSearchText) }
    }

    private var presetDisplayText: String {
        if selectedPresetID.isEmpty {
            return "Custom"
        }
        if let config = modelConfigs.first(where: { $0.id.uuidString == selectedPresetID }) {
            return config.name
        }
        return "Custom"
    }

    private var configPresetPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Config Preset")
                .font(.subheadline)
                .foregroundColor(.neuTextSecondary)

            // Dropdown button
            Button {
                neuWithAnimation(.spring(response: 0.2, dampingFraction: 0.7)) {
                    isPresetExpanded.toggle()
                    if isPresetExpanded {
                        presetSearchText = ""
                    }
                }
            } label: {
                HStack {
                    Text(presetDisplayText)
                        .foregroundColor(selectedPresetID.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer()

                    Image(systemName: isPresetExpanded ? "chevron.up" : "chevron.down")
                        .foregroundColor(.secondary)
                        .font(.caption)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.neuSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.neuShadowDark.opacity(0.1), lineWidth: 0.5)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("projectSettings_presetPicker")
            .accessibilityLabel("Config Preset: \(presetDisplayText)")

            // Dropdown panel
            if isPresetExpanded {
                VStack(spacing: 0) {
                    // Search field
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                            .font(.caption)

                        TextField("Search presets...", text: $presetSearchText)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .focused($isPresetSearchFocused)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.neuBackground)

                    Divider()

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            // "Custom" option
                            if presetSearchText.isEmpty {
                                Button {
                                    selectedPresetID = ""
                                    neuWithAnimation(.easeInOut(duration: 0.2)) {
                                        isPresetExpanded = false
                                    }
                                } label: {
                                    HStack {
                                        Text("Custom")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        Spacer()
                                        if selectedPresetID.isEmpty {
                                            Image(systemName: "checkmark")
                                                .font(.caption)
                                                .foregroundColor(.accentColor)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(selectedPresetID.isEmpty ? Color.accentColor.opacity(0.1) : Color.clear)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }

                            if filteredPresets.isEmpty && !presetSearchText.isEmpty {
                                Text("No presets found")
                                    .foregroundColor(.secondary)
                                    .font(.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                            } else {
                                ForEach(filteredPresets) { config in
                                    let isSelected = selectedPresetID == config.id.uuidString

                                    Button {
                                        selectedPresetID = config.id.uuidString
                                        loadPreset(config)
                                        neuWithAnimation(.easeInOut(duration: 0.2)) {
                                            isPresetExpanded = false
                                        }
                                    } label: {
                                        HStack {
                                            Text(config.name)
                                                .font(.caption)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Spacer()
                                            if isSelected {
                                                Image(systemName: "checkmark")
                                                    .font(.caption)
                                                    .foregroundColor(.accentColor)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(isSelected ? Color.accentColor.opacity(0.1) : Color.clear)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 200)
                }
                .background(Color.neuSurface)
                .cornerRadius(8)
                .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                .onAppear {
                    isPresetSearchFocused = true
                }
            }

            // Quick preset buttons
            if !modelConfigs.isEmpty && !isPresetExpanded {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(modelConfigs.prefix(4)) { config in
                            Button(config.name) {
                                loadPreset(config)
                                selectedPresetID = config.id.uuidString
                            }
                            .font(.caption)
                            .buttonStyle(NeumorphicPlainButtonStyle())
                        }
                    }
                }
            }
        }
    }

    private func loadPreset(_ config: ModelConfig) {
        project.baseModelName = config.modelName
        project.outputWidth = config.width
        project.outputHeight = config.height
        project.baseSteps = config.steps
        project.baseGuidanceScale = config.guidanceScale
        project.baseSampler = config.samplerName
        if let shift = config.shift {
            project.baseShift = shift
        }
    }

    // MARK: - Negative Prompt

    private var negativePromptSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            NeuSectionHeader("Default Negative Prompt", icon: "minus.circle")
            Text("Applied to all scenes (can be overridden per-scene)")
                .font(.caption)
                .foregroundColor(.neuTextSecondary)

            TextEditor(text: Binding(
                get: { project.baseNegativePrompt ?? "" },
                set: { project.baseNegativePrompt = $0.isEmpty ? nil : $0 }
            ))
            .font(.system(.body, design: .monospaced))
            .frame(minHeight: 60, maxHeight: 100)
            .padding(4)
            .neuInset(cornerRadius: 8)
        }
    }
}
