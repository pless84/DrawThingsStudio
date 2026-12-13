//
//  AppCommands.swift
//  DrawThingsStudio
//
//  Menu commands that depend on which sidebar section is open: View → Go to (⌘1…⌘9) and
//  the section-aware File → New commands. The workflow-only commands live in
//  `WorkflowCommands` (DrawThingsStudioApp.swift) and are enabled only in StoryFlow.
//

import SwiftUI

// MARK: - Sidebar sections

extension SidebarItem {
    /// Title shown in the sidebar and in View → Go to.
    var title: String {
        switch self {
        case .imageInspector: return "Image Inspector"
        case .workflow: return "StoryFlow"
        case .generateImage: return "Generate Image"
        case .storyStudio: return "Story Studio"
        case .characterStudio: return "Character Studio"
        case .projectBrowser: return "DT Projects"
        case .imageBrowser: return "Image Browser"
        case .savedPipelines: return "Saved Pipelines"
        case .library: return "Saved Workflows"
        case .templates: return "Templates"
        case .storyProjects: return "Story Projects"
        case .settings: return "Preferences"
        }
    }

    var icon: String {
        switch self {
        case .imageInspector: return "doc.text.magnifyingglass"
        case .workflow: return "hammer"
        case .generateImage: return "photo.badge.plus"
        case .storyStudio: return "book.pages"
        case .characterStudio: return "person.crop.rectangle.stack"
        case .projectBrowser: return "cylinder.split.1x2"
        case .imageBrowser: return "photo.stack"
        case .savedPipelines: return "list.number.reverse"
        case .library: return "folder"
        case .templates: return "doc.on.doc"
        case .storyProjects: return "book.closed"
        case .settings: return "gearshape"
        }
    }

    /// Sidebar "Create" section, in order.
    static let createItems: [SidebarItem] = [.imageInspector, .workflow, .generateImage, .storyStudio, .characterStudio]
    /// Sidebar "Library" section, in order.
    static let libraryItems: [SidebarItem] = [.projectBrowser, .imageBrowser, .savedPipelines, .library, .templates, .storyProjects]

    /// Sections reachable with ⌘1…⌘9: the first nine sidebar items, in sidebar order.
    static let goToItems: [SidebarItem] = Array((createItems + libraryItems).prefix(9))

    /// The ⌘-digit that opens this section, if it has one.
    var goToDigit: Character? {
        guard let index = Self.goToItems.firstIndex(of: self) else { return nil }
        return Character(String(index + 1))
    }
}

// MARK: - Routing

/// What File → New (⌘N) does in the open section.
enum NewItemCommand: Equatable {
    case workflow
    case scene
    case character

    var title: String {
        switch self {
        case .workflow: return "New Workflow"
        case .scene: return "New Scene"
        case .character: return "New Character"
        }
    }
}

/// Keys several sections use for their own command. Each has one menu item (View menu) whose key
/// never changes and which acts on the open section. SwiftUI updates a menu item's key equivalent
/// only when its menu opens, and AppKit stops at the first item holding a key, even a disabled one:
/// with the key moved between section items, a stale copy in an unopened menu swallowed it.
enum SharedKey: CaseIterable {
    case previous   // ⌥⌘↑
    case next       // ⌥⌘↓
    case generate   // ⌘↩

    /// The item's title where the key does nothing.
    var idleTitle: String {
        switch self {
        case .previous: return "Previous"
        case .next: return "Next"
        case .generate: return "Generate"
        }
    }

    var shortcut: ShortcutEntry {
        switch self {
        case .previous: return Shortcut.previousPanel
        case .next: return Shortcut.nextPanel
        case .generate: return Shortcut.generatePanel
        }
    }
}

enum SharedKeyAction: Equatable {
    case moveUp, moveDown
    case previousPanel, nextPanel, generatePanel
    case previousPage, nextPage
    case previousCharacter, nextCharacter, generateReference
    case generateImage

    /// The catalog entry: its title names the menu item.
    var shortcut: ShortcutEntry {
        switch self {
        case .moveUp: return Shortcut.moveUp
        case .moveDown: return Shortcut.moveDown
        case .previousPanel: return Shortcut.previousPanel
        case .nextPanel: return Shortcut.nextPanel
        case .generatePanel: return Shortcut.generatePanel
        case .previousPage: return Shortcut.previousPage
        case .nextPage: return Shortcut.nextPage
        case .previousCharacter: return Shortcut.previousCharacter
        case .nextCharacter: return Shortcut.nextCharacter
        case .generateReference: return Shortcut.generateReference
        case .generateImage: return Shortcut.generateImage
        }
    }
}

enum CommandRouting {
    static func newItem(in section: SidebarItem?) -> NewItemCommand? {
        switch section {
        case .workflow: return .workflow
        case .storyStudio: return .scene
        case .characterStudio: return .character
        default: return nil
        }
    }

    /// Open/Save Workflow and the Edit and Workflow menu items act on StoryFlow only.
    static func workflowCommandsEnabled(in section: SidebarItem?) -> Bool {
        section == .workflow
    }

    /// Which Story Studio commands apply: the open mode while Story Studio shows a project, else nil.
    static func storyMode(in section: SidebarItem?, story: StoryStudioViewModel?) -> StoryStudioViewModel.StudioMode? {
        guard section == .storyStudio, let story, story.selectedProject != nil else { return nil }
        return story.studioMode
    }

    /// The id `offset` places from `current` in `ids`; nil past either end. With no current id
    /// (or one not in the list), moving forward starts at the first.
    static func adjacentID(in ids: [UUID], from current: UUID?, by offset: Int) -> UUID? {
        guard let current, let index = ids.firstIndex(of: current) else { return offset > 0 ? ids.first : nil }
        let target = index + offset
        return ids.indices.contains(target) ? ids[target] : nil
    }

    /// What a shared key does in the open section, nil where it does nothing.
    static func sharedKeyAction(_ key: SharedKey, in section: SidebarItem?,
                                storyMode: StoryStudioViewModel.StudioMode?) -> SharedKeyAction? {
        switch (key, section) {
        case (.previous, .workflow): return .moveUp
        case (.next, .workflow): return .moveDown
        case (.generate, .generateImage): return .generateImage
        case (.previous, .characterStudio): return .previousCharacter
        case (.next, .characterStudio): return .nextCharacter
        case (.generate, .characterStudio): return .generateReference
        case (_, .storyStudio):
            switch (key, storyMode) {
            case (.previous, .scenes): return .previousPanel
            case (.next, .scenes): return .nextPanel
            case (.generate, .scenes): return .generatePanel
            case (.previous, .comic): return .previousPage
            case (.next, .comic): return .nextPage
            default: return nil
            }
        default: return nil
        }
    }

    /// The chapter a new scene goes into: the selected one, else the project's last chapter.
    static func chapterForNewScene(in viewModel: StoryStudioViewModel) -> StoryChapter? {
        viewModel.selectedChapter ?? viewModel.selectedProject?.sortedChapters.last
    }
}

// MARK: - Focused values

/// Actions a section publishes for the menu bar while it is on screen.
struct CharacterStudioActions {
    let newCharacter: () -> Void
    /// Selects the character `offset` rows away in the list; nil when there is none.
    let adjacentCharacter: (Int) -> (() -> Void)?
    /// Generates the selected character's reference image; nil when it can't start now.
    let generateReference: (() -> Void)?
}

struct FocusedActiveSectionKey: FocusedValueKey { typealias Value = SidebarItem }
struct FocusedSidebarSelectionKey: FocusedValueKey { typealias Value = Binding<SidebarItem?> }
struct FocusedCharacterStudioKey: FocusedValueKey { typealias Value = CharacterStudioActions }

extension FocusedValues {
    var activeSection: SidebarItem? {
        get { self[FocusedActiveSectionKey.self] }
        set { self[FocusedActiveSectionKey.self] = newValue }
    }
    var sidebarSelection: Binding<SidebarItem?>? {
        get { self[FocusedSidebarSelectionKey.self] }
        set { self[FocusedSidebarSelectionKey.self] = newValue }
    }
    var characterStudioActions: CharacterStudioActions? {
        get { self[FocusedCharacterStudioKey.self] }
        set { self[FocusedCharacterStudioKey.self] = newValue }
    }
}

// MARK: - View → Go to

struct NavigationCommands: Commands {
    @FocusedValue(\.sidebarSelection) private var selection
    @FocusedValue(\.activeSection) private var section
    @FocusedObject private var workflow: WorkflowBuilderViewModel?
    @FocusedObject private var story: StoryStudioViewModel?
    @FocusedObject private var comic: ComicLayoutViewModel?
    @FocusedObject private var imageGeneration: ImageGenerationViewModel?
    @FocusedValue(\.characterStudioActions) private var characters

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Divider()
            ForEach(SidebarItem.goToItems) { item in
                Button(item.title) { selection?.wrappedValue = item }
                    .keyboardShortcut(KeyEquivalent(item.goToDigit ?? "0"), modifiers: .command)
                    .disabled(selection == nil)
            }
            Divider()
            ForEach(SharedKey.allCases, id: \.self) { key in
                let action = CommandRouting.sharedKeyAction(
                    key, in: section, storyMode: CommandRouting.storyMode(in: section, story: story))
                let perform = action.flatMap(handler)
                Button(action?.shortcut.title ?? key.idleTitle) { perform?() }
                    .keyboardShortcut(key.shortcut.keyboardShortcut)
                    .disabled(perform == nil)
            }
        }
    }

    /// What `action` does now, nil when it can't.
    private func handler(for action: SharedKeyAction) -> (() -> Void)? {
        switch action {
        case .moveUp, .moveDown:
            guard let workflow, workflow.hasSelection else { return nil }
            return action == .moveUp ? { workflow.moveSelectedUp() } : { workflow.moveSelectedDown() }
        case .previousPanel, .nextPanel:
            let offset = action == .nextPanel ? 1 : -1
            guard let story, story.adjacentScene(by: offset) != nil else { return nil }
            return { _ = story.selectAdjacentScene(by: offset) }
        case .generatePanel:
            guard let story, story.canGenerateSelectedScene else { return nil }
            return { story.generateScene() }
        case .previousPage, .nextPage:
            let offset = action == .nextPage ? 1 : -1
            guard let comic, comic.adjacentPage(by: offset) != nil else { return nil }
            return { _ = comic.selectAdjacentPage(by: offset) }
        case .previousCharacter:
            return characters?.adjacentCharacter(-1)
        case .nextCharacter:
            return characters?.adjacentCharacter(1)
        case .generateReference:
            return characters?.generateReference
        case .generateImage:
            guard let imageGeneration, imageGeneration.canGenerate else { return nil }
            return { imageGeneration.generateOrRunPipeline() }
        }
    }
}

// MARK: - File → New

struct FileCommands: Commands {
    @FocusedValue(\.activeSection) private var section
    @FocusedObject private var workflow: WorkflowBuilderViewModel?
    @FocusedObject private var story: StoryStudioViewModel?
    @FocusedValue(\.characterStudioActions) private var characterStudio

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            let newItem = CommandRouting.newItem(in: section)
            Button(newItem?.title ?? "New") { perform(newItem) }
                .keyboardShortcut(Shortcut.newItem.keyboardShortcut)
                .disabled(!canPerform(newItem))

            Button("New Chapter") {
                guard let story, let project = story.selectedProject else { return }
                story.addChapter(title: StoryStudioViewModel.chapterTitle("", existing: project.chapters.count))
            }
            .keyboardShortcut(Shortcut.newChapter.keyboardShortcut)
            .disabled(section != .storyStudio || story?.selectedProject == nil)

            Button("Add Chapters from Story…") { story?.showingChapterImport = true }
                .disabled(section != .storyStudio || story?.selectedProject == nil)

            Divider()

            Button("Open Workflow...") {
                Task { await workflow?.importWithOpenPanel() }
            }
            .keyboardShortcut(Shortcut.openWorkflow.keyboardShortcut)
            .disabled(!CommandRouting.workflowCommandsEnabled(in: section) || workflow == nil)

            Button("Save Workflow...") {
                Task { await workflow?.exportWithSavePanel() }
            }
            .keyboardShortcut(Shortcut.saveWorkflow.keyboardShortcut)
            .disabled(!CommandRouting.workflowCommandsEnabled(in: section) || (workflow?.instructions.isEmpty ?? true))
        }
    }

    private func canPerform(_ command: NewItemCommand?) -> Bool {
        switch command {
        case .workflow: return workflow != nil
        case .scene: return story.map { CommandRouting.chapterForNewScene(in: $0) != nil } ?? false
        case .character: return characterStudio != nil
        case nil: return false
        }
    }

    private func perform(_ command: NewItemCommand?) {
        switch command {
        case .workflow:
            workflow?.clearAllInstructions()
            workflow?.workflowName = "Untitled Workflow"
        case .scene:
            guard let story, let chapter = CommandRouting.chapterForNewScene(in: story) else { return }
            story.selectedChapter = chapter
            story.addScene(title: "New Scene", to: chapter)
        case .character:
            characterStudio?.newCharacter()
        case nil:
            break
        }
    }
}

// MARK: - Shared key equivalents

extension KeyboardShortcut {
    /// The shortcut while `active`, else none. Not for keys several sections share: an unopened
    /// menu keeps a stale key equivalent, which swallows the key (see `SharedKey`).
    static func when(_ active: Bool, _ key: KeyEquivalent, _ modifiers: EventModifiers = .command) -> KeyboardShortcut? {
        active ? KeyboardShortcut(key, modifiers: modifiers) : nil
    }
}

// MARK: - Story, Comic and Character menus

struct StoryCommands: Commands {
    @FocusedValue(\.activeSection) private var section
    @FocusedObject private var story: StoryStudioViewModel?
    @FocusedObject private var comic: ComicLayoutViewModel?
    @FocusedValue(\.characterStudioActions) private var characters

    var body: some Commands {
        CommandMenu("Story") { storyItems }
        CommandMenu("Comic") { comicItems }
        CommandMenu("Character") { characterItems }
    }

    private var mode: StoryStudioViewModel.StudioMode? { CommandRouting.storyMode(in: section, story: story) }

    @ViewBuilder private var storyItems: some View {
        let scenes = mode == .scenes
        let generating = story?.isGenerating ?? false
        // ⌥⌘↑/↓ and ⌘↩ live on the View menu's routed items (`SharedKey`).
        Button("Previous Panel") { story?.selectAdjacentScene(by: -1) }
            .disabled(!scenes || story?.adjacentScene(by: -1) == nil)
        Button("Next Panel") { story?.selectAdjacentScene(by: 1) }
            .disabled(!scenes || story?.adjacentScene(by: 1) == nil)

        Divider()

        Button("Generate Panel") { story?.generateScene() }
            .disabled(!scenes || !(story?.canGenerateSelectedScene ?? false))
        Button("Generate Chapter") {
            if let chapter = story?.selectedChapter { story?.generateChapter(chapter) }
        }
        .keyboardShortcut(.when(scenes, Shortcut.generateChapter))
        .disabled(!scenes || story?.selectedChapter == nil || generating)
        Button("Cancel Generation") { story?.cancelGeneration() }
            .keyboardShortcut(.when(mode != nil && generating, Shortcut.cancelGeneration))
            .disabled(mode == nil || !generating)

        Divider()

        Button("Previous Variant") { story?.selectAdjacentVariant(by: -1) }
            .keyboardShortcut(.when(scenes, Shortcut.previousVariant))
            .disabled(!scenes || story?.adjacentVariant(by: -1) == nil)
        Button("Next Variant") { story?.selectAdjacentVariant(by: 1) }
            .keyboardShortcut(.when(scenes, Shortcut.nextVariant))
            .disabled(!scenes || story?.adjacentVariant(by: 1) == nil)
        let variant = story?.selectedScene?.selectedVariant
        Button(variant?.isApproved == true ? "Unapprove Variant" : "Approve Variant") {
            story?.toggleApprovalOfSelectedVariant()
        }
        .keyboardShortcut(.when(scenes, Shortcut.approveVariant))
        .disabled(!scenes || variant == nil)

        Divider()

        Button(mode == .comic ? "Show Scenes" : "Show Comic Layout") {
            guard let story else { return }
            story.studioMode = story.studioMode == .comic ? .scenes : .comic
        }
        .keyboardShortcut(.when(mode != nil, Shortcut.switchMode))
        .disabled(mode == nil)
    }

    @ViewBuilder private var comicItems: some View {
        let active = mode == .comic && comic != nil
        let hasPanel = active && comic?.selectedPlacement != nil
        let canExport = active && !(comic?.isExporting ?? true) && (comic?.canExport(scope: .chapter) ?? false)
        Button("Previous Page") { comic?.selectAdjacentPage(by: -1) }
            .disabled(!active || comic?.adjacentPage(by: -1) == nil)
        Button("Next Page") { comic?.selectAdjacentPage(by: 1) }
            .disabled(!active || comic?.adjacentPage(by: 1) == nil)

        Divider()

        Button("Auto-Layout Chapter") { comic?.autoLayoutChapter() }
            .keyboardShortcut(.when(active, Shortcut.autoLayout))
            .disabled(!active || comic?.chapter == nil)

        Divider()

        Button("Zoom In Panel") { comic?.zoomSelectedPanel(by: 1.1) }
            .keyboardShortcut(.when(active, Shortcut.zoomIn))
            .disabled(!hasPanel)
        Button("Zoom Out Panel") { comic?.zoomSelectedPanel(by: 1 / 1.1) }
            .keyboardShortcut(.when(active, Shortcut.zoomOut))
            .disabled(!hasPanel)
        Button("Reset Panel Crop") { comic?.resetSelectedPanelCrop() }
            .keyboardShortcut(.when(active, Shortcut.resetCrop))
            .disabled(!hasPanel)

        Divider()

        Button("Export PDF…") { comic?.exportRequest = .pdf }
            .keyboardShortcut(.when(active, Shortcut.exportPDF))
            .disabled(!canExport)
        Button("Export CBZ…") { comic?.exportRequest = .cbz }
            .keyboardShortcut(.when(active, Shortcut.exportCBZ))
            .disabled(!canExport)
    }

    @ViewBuilder private var characterItems: some View {
        let active = section == .characterStudio && characters != nil
        let previous = active ? characters?.adjacentCharacter(-1) : nil
        let next = active ? characters?.adjacentCharacter(1) : nil
        let generate = active ? characters?.generateReference : nil
        Button("Previous Character") { previous?() }
            .disabled(previous == nil)
        Button("Next Character") { next?() }
            .disabled(next == nil)

        Divider()

        Button("Generate Reference Image") { generate?() }
            .disabled(generate == nil)
    }
}
