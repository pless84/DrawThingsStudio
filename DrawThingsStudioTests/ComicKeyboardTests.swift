import XCTest
import SwiftData
@testable import DrawThingsStudio

/// Keyboard helpers of the comic page editor: page stepping, Tab order, nudges, crop zoom.
@MainActor
final class ComicKeyboardTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!

    override func setUp() async throws {
        let config = ModelConfiguration(schema: AppSchema.schema, isStoredInMemoryOnly: true)
        container = try ModelContainer(for: AppSchema.schema, configurations: [config])
        context = ModelContext(container)
    }

    override func tearDown() async throws {
        context = nil
        container = nil
    }

    /// One chapter with `count` approved scenes (one line of dialogue each), laid out.
    private func makeLaidOutChapter(count: Int) -> (ComicLayoutViewModel, StoryChapter) {
        let project = StoryProject(name: "P")
        context.insert(project)
        let chapter = StoryChapter(title: "C", sortOrder: 0)
        context.insert(chapter)
        chapter.project = project
        for i in 0..<count {
            let scene = StoryScene(title: "S\(i)", sortOrder: i)
            context.insert(scene)
            scene.chapter = chapter
            scene.panelSizeHint = "quarter"
            scene.dialogueLines = [DialogueLine(speakerCharacterId: nil, speakerName: "Ann", text: "Hi \(i)", kind: .speech)]
            let v = SceneVariant(prompt: "p", isSelected: true, isApproved: true)
            context.insert(v)
            v.scene = scene
            scene.isApproved = true
        }
        let vm = ComicLayoutViewModel(context: context)
        vm.selectedProject = project
        vm.chapter = chapter
        vm.autoLayoutChapter()
        return (vm, chapter)
    }

    func testPageNavigationStopsAtBothEnds() throws {
        let (vm, chapter) = makeLaidOutChapter(count: 1)
        vm.addPage()
        vm.addPage()
        let pages = chapter.sortedPages
        XCTAssertEqual(pages.count, 3)
        vm.selectedPage = pages[0]
        XCTAssertNil(vm.adjacentPage(by: -1))
        XCTAssertTrue(vm.selectAdjacentPage(by: 1))
        XCTAssertEqual(vm.selectedPage?.id, pages[1].id)
        XCTAssertTrue(vm.selectAdjacentPage(by: 1))
        XCTAssertFalse(vm.selectAdjacentPage(by: 1))
        XCTAssertEqual(vm.selectedPage?.id, pages[2].id)
    }

    func testChangingPageClearsThePanelSelection() throws {
        let (vm, _) = makeLaidOutChapter(count: 1)
        vm.addPage()
        vm.selectedPage = vm.chapter?.sortedPages.first
        XCTAssertTrue(vm.selectNextElement())
        XCTAssertNotNil(vm.selectedPlacement)
        XCTAssertTrue(vm.selectAdjacentPage(by: 1))
        XCTAssertNil(vm.selectedPlacement)
        XCTAssertNil(vm.selectedBalloon)
    }

    func testTabVisitsEachPanelThenItsBalloonsAndLetsFocusLeave() throws {
        let (vm, chapter) = makeLaidOutChapter(count: 2)
        let page = try XCTUnwrap(chapter.sortedPages.first)
        vm.selectedPage = page
        let placements = page.placements.sorted { $0.slotIndex < $1.slotIndex }
        XCTAssertEqual(placements.count, 2)
        let expected: [ComicLayoutViewModel.EditorElement] = placements.flatMap { p in
            [.panel(p.id)] + p.balloons.sorted { $0.sortOrder < $1.sortOrder }.map { .balloon($0.id) }
        }
        XCTAssertGreaterThan(expected.count, 2, "each panel has a balloon")
        XCTAssertEqual(vm.editorElements, expected)

        var visited: [ComicLayoutViewModel.EditorElement] = []
        while vm.selectNextElement() { visited.append(try XCTUnwrap(vm.selectedElement)) }
        XCTAssertEqual(visited, expected)
        XCTAssertNil(vm.selectedElement, "past the end the selection clears")

        XCTAssertTrue(vm.selectNextElement(forward: false))
        XCTAssertEqual(vm.selectedElement, expected.last, "⇧Tab starts at the last element")
    }

    func testArrowNudgesTheSelectedBalloonAndMarksItEdited() throws {
        let (vm, chapter) = makeLaidOutChapter(count: 1)
        let page = try XCTUnwrap(chapter.sortedPages.first)
        vm.selectedPage = page
        let placement = try XCTUnwrap(page.placements.first)
        let balloon = try XCTUnwrap(placement.balloons.first)
        XCTAssertFalse(balloon.userEdited)
        vm.selectPlacement(placement)
        vm.selectedBalloon = balloon
        let slot = vm.slotRects(for: page)[placement.slotIndex]
        let x0 = balloon.x

        XCTAssertTrue(vm.nudgeSelection(by: CGSize(width: 10, height: 0)))
        XCTAssertTrue(balloon.userEdited)
        XCTAssertEqual(balloon.x, x0 + 10 / Double(slot.width), accuracy: 0.02)
    }

    func testArrowWithoutSelectionDoesNothing() throws {
        let (vm, _) = makeLaidOutChapter(count: 1)
        XCTAssertFalse(vm.nudgeSelection(by: CGSize(width: 1, height: 0)))
        XCTAssertFalse(vm.zoomSelectedPanel(by: 1.1))
        XCTAssertFalse(vm.resetSelectedPanelCrop())
        XCTAssertNil(vm.addBalloonToSelectedPanel())
        XCTAssertFalse(vm.deleteSelectedBalloon())
        XCTAssertFalse(vm.deselectElement())
    }

    func testZoomAndResetTheSelectedPanelsCrop() throws {
        let (vm, chapter) = makeLaidOutChapter(count: 1)
        let placement = try XCTUnwrap(chapter.sortedPages.first?.placements.first)
        vm.selectPlacement(placement)
        XCTAssertTrue(vm.zoomSelectedPanel(by: 2))
        XCTAssertEqual(placement.cropZoom, 2, accuracy: 0.0001)
        XCTAssertTrue(vm.zoomSelectedPanel(by: 0.1))
        XCTAssertEqual(placement.cropZoom, 1, accuracy: 0.0001, "never below fit")
        placement.cropZoom = 3
        placement.cropOffsetX = 0.5
        XCTAssertTrue(vm.resetSelectedPanelCrop())
        XCTAssertEqual(placement.cropZoom, 1)
        XCTAssertEqual(placement.cropOffsetX, 0)
        XCTAssertEqual(placement.cropOffsetY, 0)
    }

    func testAddDeleteAndDeselectBalloon() throws {
        let (vm, chapter) = makeLaidOutChapter(count: 1)
        let placement = try XCTUnwrap(chapter.sortedPages.first?.placements.first)
        let before = placement.balloons.count
        vm.selectPlacement(placement)

        let added = try XCTUnwrap(vm.addBalloonToSelectedPanel())
        XCTAssertEqual(placement.balloons.count, before + 1)
        XCTAssertEqual(vm.selectedBalloon?.id, added.id)
        XCTAssertTrue(added.userEdited)

        XCTAssertTrue(vm.deleteSelectedBalloon())
        XCTAssertEqual(placement.balloons.count, before)
        XCTAssertNil(vm.selectedBalloon)

        XCTAssertTrue(vm.deselectElement())
        XCTAssertNil(vm.selectedPlacement)
    }
}
