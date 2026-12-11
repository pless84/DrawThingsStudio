import XCTest
import SwiftUI
import SwiftData
@testable import DrawThingsStudio

final class KeyboardCommandTests: XCTestCase {

    // MARK: - Go to (⌘1…⌘9)

    func testGoToFollowsSidebarOrder() {
        XCTAssertEqual(SidebarItem.goToItems, [
            .imageInspector, .workflow, .generateImage, .storyStudio, .characterStudio,
            .projectBrowser, .imageBrowser, .savedPipelines, .library,
        ])
        XCTAssertEqual(SidebarItem.goToItems, Array((SidebarItem.createItems + SidebarItem.libraryItems).prefix(9)))
    }

    func testGoToDigits() {
        XCTAssertEqual(SidebarItem.imageInspector.goToDigit, "1")
        XCTAssertEqual(SidebarItem.storyStudio.goToDigit, "4")
        XCTAssertEqual(SidebarItem.library.goToDigit, "9")
        XCTAssertNil(SidebarItem.templates.goToDigit)
        XCTAssertNil(SidebarItem.storyProjects.goToDigit)
        XCTAssertNil(SidebarItem.settings.goToDigit)
    }

    func testEverySidebarItemHasATitleAndIcon() {
        for item in SidebarItem.createItems + SidebarItem.libraryItems + [.settings] {
            XCTAssertFalse(item.title.isEmpty)
            XCTAssertFalse(item.icon.isEmpty)
        }
    }

    // MARK: - Section-aware File commands

    func testNewItemFollowsTheOpenSection() {
        XCTAssertEqual(CommandRouting.newItem(in: .workflow), .workflow)
        XCTAssertEqual(CommandRouting.newItem(in: .storyStudio), .scene)
        XCTAssertEqual(CommandRouting.newItem(in: .characterStudio), .character)
        XCTAssertNil(CommandRouting.newItem(in: .imageInspector))
        XCTAssertNil(CommandRouting.newItem(in: .generateImage))
        XCTAssertNil(CommandRouting.newItem(in: nil))
    }

    func testWorkflowCommandsOnlyInStoryFlow() {
        XCTAssertTrue(CommandRouting.workflowCommandsEnabled(in: .workflow))
        for section: SidebarItem? in [.storyStudio, .characterStudio, .imageInspector, .library, .templates, nil] {
            XCTAssertFalse(CommandRouting.workflowCommandsEnabled(in: section), "\(String(describing: section))")
        }
    }

    // MARK: - Story Studio navigation

    @MainActor
    private func makeStory(scenesPerChapter: [Int]) throws -> (StoryStudioViewModel, StoryProject, ModelContainer) {
        let container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(container)
        let project = StoryProject(name: "P", baseModelName: "m"); ctx.insert(project)
        for (c, count) in scenesPerChapter.enumerated() {
            let chapter = StoryChapter(title: "C\(c + 1)", sortOrder: c); ctx.insert(chapter)
            chapter.project = project
            for s in 0..<count {
                let scene = StoryScene(title: "C\(c + 1)S\(s + 1)", sortOrder: s); ctx.insert(scene)
                scene.chapter = chapter
            }
        }
        let vm = StoryStudioViewModel()
        vm.setModelContext(ctx)
        vm.localModelFilenames = { ["m"] }
        vm.selectProject(project)
        return (vm, project, container)
    }

    @MainActor
    func testNextSceneCrossesIntoTheNextChapter() throws {
        let (vm, _, container) = try makeStory(scenesPerChapter: [2, 2])
        _ = container
        XCTAssertEqual(vm.selectedScene?.title, "C1S1")

        XCTAssertTrue(vm.selectAdjacentScene(by: 1))
        XCTAssertEqual(vm.selectedScene?.title, "C1S2")
        XCTAssertTrue(vm.selectAdjacentScene(by: 1))
        XCTAssertEqual(vm.selectedScene?.title, "C2S1")
        XCTAssertEqual(vm.selectedChapter?.title, "C2")
    }

    @MainActor
    func testSceneNavigationStopsAtBothEnds() throws {
        let (vm, _, container) = try makeStory(scenesPerChapter: [1, 0, 1])
        _ = container
        XCTAssertNil(vm.adjacentScene(by: -1))
        XCTAssertFalse(vm.selectAdjacentScene(by: -1))
        XCTAssertEqual(vm.selectedScene?.title, "C1S1")

        XCTAssertTrue(vm.selectAdjacentScene(by: 1), "skips the empty chapter")
        XCTAssertEqual(vm.selectedScene?.title, "C3S1")
        XCTAssertFalse(vm.selectAdjacentScene(by: 1))
        XCTAssertEqual(vm.selectedScene?.title, "C3S1")
    }

    @MainActor
    func testNextSceneWithNothingSelectedStartsAtTheFirst() throws {
        let (vm, _, container) = try makeStory(scenesPerChapter: [2])
        _ = container
        vm.selectedScene = nil
        XCTAssertNil(vm.adjacentScene(by: -1))
        XCTAssertEqual(vm.adjacentScene(by: 1)?.title, "C1S1")
    }

    @MainActor
    func testVariantNavigationFollowsGenerationOrder() throws {
        let (vm, _, container) = try makeStory(scenesPerChapter: [1])
        _ = container
        let scene = try XCTUnwrap(vm.selectedScene)
        let context = try XCTUnwrap(scene.modelContext)
        var variants: [SceneVariant] = []
        for i in [2, 0, 1] {  // inserted out of order
            let v = SceneVariant(prompt: "v\(i)")
            v.generatedAt = Date(timeIntervalSince1970: TimeInterval(i))
            context.insert(v)
            v.scene = scene
            variants.append(v)
        }
        // Nothing selected: forward starts at the oldest, backward goes nowhere.
        XCTAssertNil(vm.adjacentVariant(by: -1))
        XCTAssertTrue(vm.selectAdjacentVariant(by: 1))
        XCTAssertEqual(scene.variants.filter(\.isSelected).map(\.prompt), ["v0"])

        XCTAssertTrue(vm.selectAdjacentVariant(by: 1))
        XCTAssertTrue(vm.selectAdjacentVariant(by: 1))
        XCTAssertEqual(scene.variants.filter(\.isSelected).map(\.prompt), ["v2"])
        XCTAssertFalse(vm.selectAdjacentVariant(by: 1))
        XCTAssertEqual(scene.variants.filter(\.isSelected).map(\.prompt), ["v2"])

        XCTAssertTrue(vm.selectAdjacentVariant(by: -1))
        XCTAssertEqual(scene.variants.filter(\.isSelected).map(\.prompt), ["v1"])
    }

    @MainActor
    func testNewSceneGoesIntoTheSelectedChapterElseTheLast() throws {
        let (vm, _, container) = try makeStory(scenesPerChapter: [1, 1])
        _ = container
        vm.selectScene(try XCTUnwrap(vm.orderedScenes.first))
        XCTAssertEqual(CommandRouting.chapterForNewScene(in: vm)?.title, "C1")
        vm.selectedChapter = nil
        XCTAssertEqual(CommandRouting.chapterForNewScene(in: vm)?.title, "C2")
        vm.selectedProject = nil
        XCTAssertNil(CommandRouting.chapterForNewScene(in: vm))
    }

    // MARK: - Phase 2: Story, Comic and Character menus

    @MainActor
    func testStoryCommandsFollowSectionProjectAndMode() throws {
        let (vm, _, container) = try makeStory(scenesPerChapter: [1])
        _ = container
        XCTAssertEqual(CommandRouting.storyMode(in: .storyStudio, story: vm), .scenes)
        vm.studioMode = .comic
        XCTAssertEqual(CommandRouting.storyMode(in: .storyStudio, story: vm), .comic)
        XCTAssertNil(CommandRouting.storyMode(in: .characterStudio, story: vm), "hidden Story Studio stays out")
        XCTAssertNil(CommandRouting.storyMode(in: .storyStudio, story: nil))
        vm.selectedProject = nil
        XCTAssertNil(CommandRouting.storyMode(in: .storyStudio, story: vm), "no project, no Story commands")
    }

    func testSharedKeysAreBoundOnlyWhileActive() {
        XCTAssertNil(KeyboardShortcut.when(false, .upArrow, [.option, .command]))
        let bound = KeyboardShortcut.when(true, .upArrow, [.option, .command])
        XCTAssertEqual(bound?.key, .upArrow)
        XCTAssertEqual(bound?.modifiers, [.option, .command])
    }

    func testSharedKeysRouteToTheOpenSection() {
        func route(_ key: SharedKey, _ section: SidebarItem?,
                   _ mode: StoryStudioViewModel.StudioMode? = nil) -> SharedKeyAction? {
            CommandRouting.sharedKeyAction(key, in: section, storyMode: mode)
        }
        XCTAssertEqual(route(.previous, .workflow), .moveUp)
        XCTAssertEqual(route(.next, .workflow), .moveDown)
        XCTAssertNil(route(.generate, .workflow))
        XCTAssertEqual(route(.generate, .generateImage), .generateImage)
        XCTAssertNil(route(.next, .generateImage))
        XCTAssertEqual(route(.previous, .storyStudio, .scenes), .previousPanel)
        XCTAssertEqual(route(.next, .storyStudio, .scenes), .nextPanel)
        XCTAssertEqual(route(.generate, .storyStudio, .scenes), .generatePanel)
        XCTAssertEqual(route(.previous, .storyStudio, .comic), .previousPage)
        XCTAssertEqual(route(.next, .storyStudio, .comic), .nextPage)
        XCTAssertNil(route(.generate, .storyStudio, .comic))
        XCTAssertNil(route(.next, .storyStudio), "no project open")
        XCTAssertEqual(route(.previous, .characterStudio), .previousCharacter)
        XCTAssertEqual(route(.next, .characterStudio), .nextCharacter)
        XCTAssertEqual(route(.generate, .characterStudio), .generateReference)
        for key in SharedKey.allCases {
            XCTAssertNil(route(key, .imageInspector))
            XCTAssertNil(route(key, nil))
        }
    }

    func testEachRoutedActionUsesItsSharedKey() {
        let sections: [SidebarItem] = [.workflow, .generateImage, .storyStudio, .characterStudio]
        for key in SharedKey.allCases {
            for section in sections {
                for mode in [nil, StoryStudioViewModel.StudioMode.scenes, .comic] {
                    guard let action = CommandRouting.sharedKeyAction(key, in: section, storyMode: mode) else { continue }
                    XCTAssertEqual(action.shortcut.keyboardShortcut, key.shortcut.keyboardShortcut,
                                   "\(action) is on another key than its routed item")
                }
            }
        }
    }

    func testAdjacentCharacterIDStopsAtTheEnds() {
        let ids = [UUID(), UUID(), UUID()]
        XCTAssertEqual(CommandRouting.adjacentID(in: ids, from: ids[0], by: 1), ids[1])
        XCTAssertEqual(CommandRouting.adjacentID(in: ids, from: ids[2], by: -1), ids[1])
        XCTAssertNil(CommandRouting.adjacentID(in: ids, from: ids[2], by: 1))
        XCTAssertNil(CommandRouting.adjacentID(in: ids, from: ids[0], by: -1))
        XCTAssertEqual(CommandRouting.adjacentID(in: ids, from: nil, by: 1), ids[0])
        XCTAssertNil(CommandRouting.adjacentID(in: ids, from: nil, by: -1))
        XCTAssertEqual(CommandRouting.adjacentID(in: ids, from: UUID(), by: 1), ids[0], "filtered out → first")
        XCTAssertNil(CommandRouting.adjacentID(in: [], from: nil, by: 1))
    }

    @MainActor
    func testToggleApprovalMatchesTheContextMenu() throws {
        let (vm, _, container) = try makeStory(scenesPerChapter: [1])
        _ = container
        let scene = try XCTUnwrap(vm.selectedScene)
        XCTAssertFalse(vm.toggleApprovalOfSelectedVariant(), "no variant yet")

        let context = try XCTUnwrap(scene.modelContext)
        let variant = SceneVariant(prompt: "v", isSelected: true)
        context.insert(variant)
        variant.scene = scene
        var changed: [UUID] = []
        vm.onSceneChanged = { changed.append($0.id) }

        XCTAssertTrue(vm.toggleApprovalOfSelectedVariant())
        XCTAssertTrue(variant.isApproved)
        XCTAssertTrue(scene.isApproved)
        XCTAssertTrue(vm.toggleApprovalOfSelectedVariant())
        XCTAssertFalse(variant.isApproved)
        XCTAssertFalse(scene.isApproved)
        XCTAssertEqual(changed, [scene.id, scene.id], "comic balloons hear about both changes")
    }

    @MainActor
    func testGeneratePanelNeedsASceneAndNoRunningGeneration() throws {
        let (vm, _, container) = try makeStory(scenesPerChapter: [1])
        _ = container
        XCTAssertTrue(vm.canGenerateSelectedScene)
        vm.isGenerating = true
        XCTAssertFalse(vm.canGenerateSelectedScene)
        vm.isGenerating = false
        vm.selectedScene = nil
        XCTAssertFalse(vm.canGenerateSelectedScene)
    }

    // MARK: - Phase 3

    func testNewChapterUsesTheTypedTitleElseANumberedOne() {
        XCTAssertEqual(StoryStudioViewModel.chapterTitle("  The Final Whistle \n", existing: 2), "The Final Whistle")
        XCTAssertEqual(StoryStudioViewModel.chapterTitle("", existing: 2), "Chapter 3")
        XCTAssertEqual(StoryStudioViewModel.chapterTitle("   ", existing: 0), "Chapter 1")
    }

    // MARK: - Workflow → Validate

    /// The menu item and the toolbar button share the view model's result, so ⇧⌘V shows the panel.
    @MainActor
    func testValidateStoresAndShowsTheResult() {
        let viewModel = WorkflowBuilderViewModel()
        viewModel.addInstruction(.prompt("A lighthouse"))
        XCTAssertNil(viewModel.validationResult)
        XCTAssertFalse(viewModel.showValidation)

        let result = viewModel.validate()

        XCTAssertTrue(viewModel.showValidation)
        XCTAssertEqual(viewModel.validationResult?.errors.count, result.errors.count)
        XCTAssertEqual(viewModel.validationResult?.warnings.count, result.warnings.count)
    }
}
