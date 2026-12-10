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

    /// The chapter a new scene goes into: the selected one, else the project's last chapter.
    static func chapterForNewScene(in viewModel: StoryStudioViewModel) -> StoryChapter? {
        viewModel.selectedChapter ?? viewModel.selectedProject?.sortedChapters.last
    }
}

// MARK: - Focused values

/// Actions a section publishes for the menu bar while it is on screen.
struct CharacterStudioActions {
    let newCharacter: () -> Void
}

struct FocusedActiveSectionKey: FocusedValueKey { typealias Value = SidebarItem }
struct FocusedSidebarSelectionKey: FocusedValueKey { typealias Value = Binding<SidebarItem?> }
struct FocusedStoryStudioKey: FocusedValueKey { typealias Value = StoryStudioViewModel }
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
    var storyStudioViewModel: StoryStudioViewModel? {
        get { self[FocusedStoryStudioKey.self] }
        set { self[FocusedStoryStudioKey.self] = newValue }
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
    @FocusedValue(\.storyStudioViewModel) private var story
    @FocusedValue(\.characterStudioActions) private var characterStudio

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            let newItem = CommandRouting.newItem(in: section)
            Button(newItem?.title ?? "New") { perform(newItem) }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(!canPerform(newItem))

            Button("New Chapter") {
                story?.addChapter(title: "New Chapter")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(section != .storyStudio || story?.selectedProject == nil)

            Divider()

            Button("Open Workflow...") {
                Task { await workflow?.importWithOpenPanel() }
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(!CommandRouting.workflowCommandsEnabled(in: section) || workflow == nil)

            Button("Save Workflow...") {
                Task { await workflow?.exportWithSavePanel() }
            }
            .keyboardShortcut("s", modifiers: .command)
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
