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

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Divider()
            ForEach(SidebarItem.goToItems) { item in
                Button(item.title) { selection?.wrappedValue = item }
                    .keyboardShortcut(KeyEquivalent(item.goToDigit ?? "0"), modifiers: .command)
                    .disabled(selection == nil)
            }
        }
    }
}

// MARK: - File → New

struct FileCommands: Commands {
    @FocusedValue(\.activeSection) private var section
    @FocusedValue(\.workflowViewModel) private var workflow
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
    /// The shortcut while `active`, else none. Several menu items share keys (⌥⌘↑ is Move Up in
    /// StoryFlow, Previous Panel in Story Studio, Previous Page in Comic, Previous Character in
    /// Character Studio), so only the open section's item holds the key equivalent.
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
        Button("Previous Panel") { story?.selectAdjacentScene(by: -1) }
            .keyboardShortcut(.when(scenes, Shortcut.previousPanel))
            .disabled(!scenes || story?.adjacentScene(by: -1) == nil)
        Button("Next Panel") { story?.selectAdjacentScene(by: 1) }
            .keyboardShortcut(.when(scenes, Shortcut.nextPanel))
            .disabled(!scenes || story?.adjacentScene(by: 1) == nil)

        Divider()

        Button("Generate Panel") { story?.generateScene() }
            .keyboardShortcut(.when(scenes, Shortcut.generatePanel))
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
            .keyboardShortcut(.when(active, Shortcut.previousPage))
            .disabled(!active || comic?.adjacentPage(by: -1) == nil)
        Button("Next Page") { comic?.selectAdjacentPage(by: 1) }
            .keyboardShortcut(.when(active, Shortcut.nextPage))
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
            .keyboardShortcut(.when(active, Shortcut.previousCharacter))
            .disabled(previous == nil)
        Button("Next Character") { next?() }
            .keyboardShortcut(.when(active, Shortcut.nextCharacter))
            .disabled(next == nil)

        Divider()

        Button("Generate Reference Image") { generate?() }
            .keyboardShortcut(.when(active, Shortcut.generateReference))
            .disabled(generate == nil)
    }
}
