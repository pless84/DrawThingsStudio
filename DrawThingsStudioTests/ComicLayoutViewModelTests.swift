import XCTest
import SwiftData
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import DrawThingsStudio

@MainActor
final class ComicLayoutViewModelTests: XCTestCase {

    // MARK: - Fixtures

    private var context: ModelContext!
    private var container: ModelContainer!

    override func setUp() async throws {
        let config = ModelConfiguration(schema: AppSchema.schema, isStoredInMemoryOnly: true)
        container = try ModelContainer(for: AppSchema.schema, configurations: [config])
        context = ModelContext(container)
    }

    override func tearDown() async throws {
        context = nil
        container = nil
    }

    /// Project → one chapter → `count` scenes. Scenes listed in `approved` get an approved variant
    /// (nil image path unless `imagePaths` provides one). Each scene has `dialogue` lines.
    private func makeChapter(count: Int, approved: Set<Int>, hint: String? = "quarter",
                             dialogue: [String] = ["Hello there", "General Kenobi"],
                             narration: String? = "Meanwhile…",
                             imagePaths: [Int: String] = [:]) -> (StoryProject, StoryChapter, [StoryScene]) {
        let project = StoryProject(name: "Proj")
        context.insert(project)
        let chapter = StoryChapter(title: "Ch One", sortOrder: 0)
        context.insert(chapter)
        chapter.project = project
        var scenes: [StoryScene] = []
        for i in 0..<count {
            let scene = StoryScene(title: "S\(i)", sortOrder: i)
            context.insert(scene)
            scene.chapter = chapter
            scene.panelSizeHint = hint
            scene.narratorText = narration
            scene.dialogueLines = dialogue.enumerated().map {
                DialogueLine(speakerCharacterId: nil, speakerName: $0.offset.isMultiple(of: 2) ? "Ann" : "Ben",
                             text: $0.element, kind: .speech)
            }
            if approved.contains(i) {
                let v = SceneVariant(prompt: "p", imagePath: imagePaths[i], isSelected: true, isApproved: true)
                context.insert(v)
                v.scene = scene
                scene.isApproved = true
            }
            scenes.append(scene)
        }
        return (project, chapter, scenes)
    }

    private func makeVM(_ chapter: StoryChapter) -> ComicLayoutViewModel {
        let vm = ComicLayoutViewModel(context: context)
        vm.chapter = chapter
        return vm
    }

    private func allPlacements(_ chapter: StoryChapter) -> [ComicPanelPlacement] {
        chapter.sortedPages.flatMap(\.placements)
    }

    // MARK: - Auto-layout

    func testAutoLayoutPlacesOnlyApproved() {
        let (_, chapter, scenes) = makeChapter(count: 4, approved: [0, 1, 3])
        let vm = makeVM(chapter)
        XCTAssertEqual(vm.unplacedApprovedScenes.count, 3)

        vm.autoLayoutChapter()

        let placements = allPlacements(chapter)
        XCTAssertEqual(placements.count, 3)
        XCTAssertFalse(placements.contains { $0.sceneId == scenes[2].id })
        XCTAssertEqual(vm.unplacedApprovedScenes.count, 0)
        // Balloons planned from narration + dialogue.
        XCTAssertTrue(placements.allSatisfy { $0.balloons.count == 3 })
    }

    func testAutoLayoutIsIdempotent() {
        let (_, chapter, _) = makeChapter(count: 5, approved: [0, 1, 2, 3, 4])
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let pages = chapter.pages.count
        let placements = allPlacements(chapter).count
        XCTAssertGreaterThan(pages, 0)

        vm.autoLayoutChapter()

        XCTAssertEqual(chapter.pages.count, pages)
        XCTAssertEqual(allPlacements(chapter).count, placements)
    }

    func testAutoLayoutNeverDeletesUserPagesAndAppendsNewOnes() {
        let (_, chapter, scenes) = makeChapter(count: 3, approved: [0, 1])
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let firstPages = Set(chapter.pages.map(\.id))

        // Approve a third scene later → new page appended, existing pages untouched.
        let v = SceneVariant(prompt: "p", isSelected: true, isApproved: true)
        context.insert(v)
        v.scene = scenes[2]
        scenes[2].isApproved = true
        vm.autoLayoutChapter()

        XCTAssertTrue(firstPages.isSubset(of: Set(chapter.pages.map(\.id))))
        XCTAssertEqual(allPlacements(chapter).count, 3)
        let orders = chapter.sortedPages.map(\.sortOrder)
        XCTAssertEqual(orders, Array(0..<orders.count))
    }

    // MARK: - Balloons

    func testRelayoutKeepsUserEditedBalloons() throws {
        let (_, chapter, _) = makeChapter(count: 1, approved: [0])
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let page = try XCTUnwrap(chapter.sortedPages.first)
        let placement = try XCTUnwrap(page.placements.first)
        let sorted = placement.balloons.sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(sorted.count, 3)
        let edited = sorted[1]
        let otherIds = Set(sorted.filter { $0.id != edited.id }.map(\.id))

        vm.updateBalloon(edited, frame: nil, tail: nil, text: "X")
        XCTAssertTrue(edited.userEdited)

        vm.relayoutPage(page)

        let after = placement.balloons
        XCTAssertEqual(after.count, 3, "edited balloon replaces its planned counterpart, no duplicate")
        XCTAssertTrue(after.contains { $0.id == edited.id && $0.text == "X" })
        let regenerated = after.filter { $0.id != edited.id }
        XCTAssertEqual(regenerated.count, 2)
        XCTAssertTrue(regenerated.allSatisfy { !otherIds.contains($0.id) }, "unedited balloons are rebuilt")
        XCTAssertEqual(Set(regenerated.map(\.text)), ["Meanwhile…", "General Kenobi"])
    }

    func testUpdateBalloonFrameAndTailMarksEdited() throws {
        let (_, chapter, _) = makeChapter(count: 1, approved: [0])
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let b = try XCTUnwrap(allPlacements(chapter).first?.balloons.first)
        vm.updateBalloon(b, frame: CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.1), tail: CGPoint(x: 0.5, y: 0.9), text: nil)
        XCTAssertTrue(b.userEdited)
        XCTAssertEqual(b.x, 0.2, accuracy: 1e-9)
        XCTAssertEqual(b.y, 0.3, accuracy: 1e-9)
        XCTAssertEqual(b.width, 0.4, accuracy: 1e-9)
        XCTAssertEqual(b.height, 0.1, accuracy: 1e-9)
        XCTAssertEqual(b.tailX, 0.5, accuracy: 1e-9)
        XCTAssertEqual(b.tailY, 0.9, accuracy: 1e-9)
    }

    func testSceneDialogueChangeUpdatesOnlyUneditedBalloons() throws {
        let (_, chapter, scenes) = makeChapter(count: 1, approved: [0], narration: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let first = try XCTUnwrap(placement.balloons.sorted { $0.sortOrder < $1.sortOrder }.first)
        vm.updateBalloon(first, frame: nil, tail: nil, text: "Mine")

        scenes[0].dialogueLines = [
            DialogueLine(speakerCharacterId: nil, speakerName: "Ann", text: "New A", kind: .speech),
            DialogueLine(speakerCharacterId: nil, speakerName: "Ben", text: "New B", kind: .shout)
        ]
        vm.sceneDidChange(scenes[0])

        let texts = placement.balloons.sorted { $0.sortOrder < $1.sortOrder }.map(\.text)
        XCTAssertEqual(texts, ["Mine", "New B"])
        XCTAssertEqual(placement.balloons.first { $0.text == "New B" }?.kind, .shout)
    }

    /// Balloon of the placement whose current text is `text`.
    private func balloon(_ placement: ComicPanelPlacement, text: String) throws -> ComicBalloon {
        try XCTUnwrap(placement.balloons.first { $0.text == text })
    }

    private func line(_ speaker: String, _ text: String) -> DialogueLine {
        DialogueLine(speakerCharacterId: nil, speakerName: speaker, text: text, kind: .speech)
    }

    func testNarrationAddedAfterEditDoesNotDuplicateOrDrop() throws {
        let (_, chapter, scenes) = makeChapter(count: 1, approved: [0], narration: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let edited = try balloon(placement, text: "Hello there")
        vm.updateBalloon(edited, frame: nil, tail: nil, text: "Mine")

        scenes[0].narratorText = "Later that day"
        vm.sceneDidChange(scenes[0])

        XCTAssertEqual(placement.balloons.map(\.text).sorted(), ["General Kenobi", "Later that day", "Mine"])
        XCTAssertTrue(placement.balloons.contains { $0.id == edited.id })

        // And back: clearing narration removes only the caption.
        scenes[0].narratorText = nil
        vm.sceneDidChange(scenes[0])
        XCTAssertEqual(placement.balloons.map(\.text).sorted(), ["General Kenobi", "Mine"])
    }

    /// Whitespace-only narration is no narration: no empty caption, and the edited dialogue
    /// balloon stays matched to its line.
    func testWhitespaceNarrationAddsNoCaptionAndKeepsEditedLine() throws {
        let (_, chapter, scenes) = makeChapter(count: 1, approved: [0], narration: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let edited = try balloon(placement, text: "Hello there")
        vm.updateBalloon(edited, frame: nil, tail: nil, text: "Mine")

        scenes[0].narratorText = "  \n "
        vm.sceneDidChange(scenes[0])

        XCTAssertFalse(placement.balloons.contains { $0.kind == .caption })
        XCTAssertEqual(placement.balloons.map(\.text).sorted(), ["General Kenobi", "Mine"])
        XCTAssertEqual(edited.sourceIndex, 0)
        let ordered = placement.balloons.sorted { $0.sortOrder < $1.sortOrder }.map(\.text)
        XCTAssertEqual(ordered, ["Mine", "General Kenobi"])
    }

    /// An auto balloon whose tail the renderer moved below the grown balloon keeps that tail where
    /// it is drawn when the user moves the balloon, and still drawn after a kind change; an
    /// explicit new tail wins.
    func testUserEditKeepsTheDrawnTail() throws {
        let (_, chapter, _) = makeChapter(count: 1, approved: [0], narration: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let auto = placement.balloons.sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(auto.count, 2)
        for b in auto {
            XCTAssertFalse(b.userEdited)
            b.text = String(repeating: "word ", count: 80)
            b.height = 0.05
            b.tailX = b.x + b.width / 2
            b.tailY = b.y + 0.08            // just below the stored frame, inside the grown one
        }

        let moved = auto[0]
        let drawn = try XCTUnwrap(vm.drawnTail(for: moved))
        XCTAssertGreaterThan(drawn.y, moved.tailY, "precondition: the renderer moved the tail")
        vm.updateBalloon(moved, frame: CGRect(x: moved.x + 0.01, y: moved.y, width: moved.width, height: 0.3),
                         tail: nil, text: nil)
        XCTAssertTrue(moved.userEdited)
        XCTAssertEqual(moved.tailX, Double(drawn.x), accuracy: 1e-9)
        XCTAssertEqual(moved.tailY, Double(drawn.y), accuracy: 1e-9)
        XCTAssertNotNil(vm.drawnTail(for: moved), "the tail is still drawn after the move")

        // A kind change leaves the stored tail alone; the renderer still moves it off the balloon.
        let rekinded = auto[1]
        let storedTail = rekinded.tailY
        vm.setBalloonKind(rekinded, kind: .shout)
        XCTAssertEqual(rekinded.tailY, storedTail, accuracy: 1e-9)
        XCTAssertNotNil(vm.drawnTail(for: rekinded))

        // An explicit tail from the user wins over the drawn one.
        vm.updateBalloon(moved, frame: nil, tail: CGPoint(x: 0.9, y: 0.95), text: nil)
        XCTAssertEqual(moved.tailX, 0.9, accuracy: 1e-9)
    }

    /// A user balloon whose text outgrows it keeps its tail (moved below the grown balloon), also
    /// across repeated moves; dragging the tail into the grown balloon hides it there; and the
    /// editor's handle sits on the drawn tail, or on the stored tail when none is drawn.
    func testUserBalloonTailFollowsGrowthAndCanBeHidden() throws {
        let (_, chapter, _) = makeChapter(count: 1, approved: [0], dialogue: [], narration: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let page = try XCTUnwrap(placement.page)
        let panel = vm.slotRects(for: page)[placement.slotIndex].size
        func drawnFrame(_ b: ComicBalloon) -> CGRect {
            ComicPageRenderer.layoutFrame(vm.renderableBalloon(b), panelSize: panel)
        }

        let b = vm.addBalloon(to: placement)
        b.tailY = b.y + b.height + 0.05                 // just below the stored frame
        vm.updateBalloon(b, frame: nil, tail: nil, text: String(repeating: "word ", count: 80))
        XCTAssertTrue(drawnFrame(b).contains(CGPoint(x: b.tailX, y: b.tailY)),
                      "precondition: the longer text grows the balloon over its tail")
        let shown = try XCTUnwrap(vm.drawnTail(for: b), "a tail the text outgrew is still drawn")
        XCTAssertGreaterThan(shown.y, drawnFrame(b).maxY)
        XCTAssertEqual(vm.tailHandlePositions(for: placement)[b.id], shown, "handle on the drawn tail")

        for step in 1...3 {                              // moves start from the drawn frame, as in the editor
            let n = drawnFrame(b)
            vm.updateBalloon(b, frame: n.offsetBy(dx: 0.01, dy: 0), tail: nil, text: nil)
            XCTAssertNotNil(vm.drawnTail(for: b), "move \(step)")
        }

        // A second grown balloon: its tail is dragged into the grown part (outside the stored frame).
        let c = vm.addBalloon(to: placement)
        vm.updateBalloon(c, frame: nil, tail: nil, text: String(repeating: "word ", count: 80))
        let n = drawnFrame(c)
        let inside = CGPoint(x: n.midX, y: n.maxY - 0.02)
        func stored(_ b: ComicBalloon) -> CGRect { CGRect(x: b.x, y: b.y, width: b.width, height: b.height) }
        XCTAssertFalse(stored(c).contains(inside), "precondition: the point is only in the grown part")
        vm.updateBalloon(c, frame: nil, tail: inside, text: nil)
        XCTAssertNil(vm.drawnTail(for: c), "a tail dragged into the drawn balloon hides it")
        XCTAssertTrue(stored(c).contains(inside), "the drawn frame is stored with the hidden tail")
        let handle = try XCTUnwrap(vm.tailHandlePositions(for: placement)[c.id])
        XCTAssertEqual(handle.x, inside.x, accuracy: 1e-9, "hidden tail: handle at the stored point")
        XCTAssertEqual(handle.y, inside.y, accuracy: 1e-9)
    }

    /// Edits don't ratchet the stored tail: text that grows and shrinks again leaves it where it
    /// was, a resize drag stores the drawn tail once (at the start), and a tail dragged through
    /// the grown part of a balloon and out again leaves the balloon's frame as it was.
    func testTailIsNotRatchetedByStepwiseEdits() throws {
        let (_, chapter, _) = makeChapter(count: 1, approved: [0], dialogue: [], narration: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let page = try XCTUnwrap(placement.page)
        let panel = vm.slotRects(for: page)[placement.slotIndex].size
        func drawnFrame(_ b: ComicBalloon) -> CGRect {
            ComicPageRenderer.layoutFrame(vm.renderableBalloon(b), panelSize: panel)
        }
        func stored(_ b: ComicBalloon) -> CGRect { CGRect(x: b.x, y: b.y, width: b.width, height: b.height) }
        let long = String(repeating: "word ", count: 80)

        // Typing a long line and deleting it again: the tail ends where it started.
        let b = vm.addBalloon(to: placement)
        b.tailY = b.y + b.height + 0.05
        let original = CGPoint(x: b.tailX, y: b.tailY)
        for count in [20, 50, 80, 40, 1] {
            vm.updateBalloon(b, frame: nil, tail: nil, text: String(repeating: "word ", count: count))
        }
        XCTAssertEqual(b.tailY, Double(original.y), accuracy: 1e-9)
        XCTAssertEqual(vm.drawnTail(for: b), original, "short text again: the tail is back where it was")

        // A resize drag that narrows the long-text balloon and widens it back.
        vm.updateBalloon(b, frame: nil, tail: nil, text: long)
        let pinned = try XCTUnwrap(vm.drawnTail(for: b))
        let start = drawnFrame(b)
        let g1 = vm.beginBalloonGesture(b)
        for w in [0.9, 0.7, 0.5, 0.7, 1.0] {
            vm.updateBalloon(b, frame: CGRect(x: start.minX, y: start.minY, width: start.width * w,
                                              height: start.height), tail: nil, text: nil)
        }
        vm.endBalloonGesture(g1)
        XCTAssertEqual(b.tailX, Double(pinned.x), accuracy: 1e-9, "stored once, at the drag's start")
        XCTAssertEqual(b.tailY, Double(pinned.y), accuracy: 1e-9)

        // A tail drag through the grown part and out: the frame is unchanged.
        let c = vm.addBalloon(to: placement)
        vm.updateBalloon(c, frame: nil, tail: nil, text: long)
        let before = stored(c), n = drawnFrame(c)
        let inside = CGPoint(x: n.midX, y: n.maxY - 0.02)
        XCTAssertFalse(before.contains(inside), "precondition: the point is only in the grown part")
        let g2 = vm.beginBalloonGesture(c)
        vm.updateBalloon(c, frame: nil, tail: inside, text: nil)
        XCTAssertNil(vm.drawnTail(for: c), "hidden while it is inside the drawn balloon")
        vm.updateBalloon(c, frame: nil, tail: CGPoint(x: n.midX, y: min(n.maxY + 0.05, 1)), text: nil)
        vm.endBalloonGesture(g2)
        XCTAssertEqual(stored(c), before, "passing through doesn't keep the grown frame")

        // Ending the drag inside the grown part still hides the tail.
        let g3 = vm.beginBalloonGesture(c)
        vm.updateBalloon(c, frame: nil, tail: inside, text: nil)
        vm.endBalloonGesture(g3)
        XCTAssertNil(vm.drawnTail(for: c))
        XCTAssertTrue(stored(c).contains(inside))
    }

    /// A tail with no room (a grown balloon at the panel bottom) moves with the balloon when it is
    /// dragged away, so it reappears just below it instead of at its old point.
    func testDroppedTailMovesWithTheBalloon() throws {
        let (_, chapter, _) = makeChapter(count: 1, approved: [0], dialogue: [], narration: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let page = try XCTUnwrap(placement.page)
        let panel = vm.slotRects(for: page)[placement.slotIndex].size
        func drawnFrame(_ b: ComicBalloon) -> CGRect {
            ComicPageRenderer.layoutFrame(vm.renderableBalloon(b), panelSize: panel)
        }

        let b = vm.addBalloon(to: placement)
        vm.updateBalloon(b, frame: CGRect(x: 0.1, y: 0.85, width: 0.5, height: 0.1),
                         tail: CGPoint(x: 0.35, y: 0.97), text: String(repeating: "word ", count: 80))
        let n = drawnFrame(b)
        XCTAssertEqual(n.maxY, 1, accuracy: 1e-9, "precondition: the grown balloon is clamped at the bottom")
        XCTAssertNil(vm.drawnTail(for: b), "precondition: no room for the tail")

        let g4 = vm.beginBalloonGesture(b)                       // moves start from the drawn frame, as in the editor
        for dy in [-0.01, -0.1, -0.25] {
            vm.updateBalloon(b, frame: n.offsetBy(dx: 0, dy: dy), tail: nil, text: nil)
        }
        vm.endBalloonGesture(g4)
        let tail = try XCTUnwrap(vm.drawnTail(for: b), "the tail is back once there is room")
        XCTAssertEqual(tail.x, 0.35, accuracy: 1e-9)
        XCTAssertEqual(tail.y, drawnFrame(b).maxY + 0.03, accuracy: 1e-6, "just below the moved balloon")
    }

    /// A dropped tail moves with the balloon only when the move gives it room: not on a resize, not
    /// past the panel edge, not under another balloon. Otherwise it keeps its stored place.
    func testDroppedTailIsCarriedOnlyWhereItHasRoom() throws {
        let (_, chapter, _) = makeChapter(count: 1, approved: [0], dialogue: [], narration: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let page = try XCTUnwrap(placement.page)
        let panel = vm.slotRects(for: page)[placement.slotIndex].size

        let b = vm.addBalloon(to: placement)
        b.text = String(repeating: "word ", count: 80)
        func reset() {                                  // tail dropped: no room below the grown balloon
            b.x = 0.1; b.y = 0.85; b.width = 0.5; b.height = 0.1; b.tailX = 0.35; b.tailY = 0.97
        }
        reset()
        let n = ComicPageRenderer.layoutFrame(vm.renderableBalloon(b), panelSize: panel)
        XCTAssertNil(vm.drawnTail(for: b), "precondition: no room for the tail")
        func assertStored(_ message: String) {
            XCTAssertEqual(b.tailX, 0.35, accuracy: 1e-9, message)
            XCTAssertEqual(b.tailY, 0.97, accuracy: 1e-9, message)
        }
        /// Not drawn, but kept just outside the moved balloon (not back at its old point).
        func assertKeptOutOfSight(at tip: CGPoint, _ message: String) {
            XCTAssertNil(vm.drawnTail(for: b), message)
            XCTAssertEqual(b.tailX, Double(tip.x), accuracy: 1e-9, message)
            XCTAssertEqual(b.tailY, Double(tip.y), accuracy: 1e-9, message)
        }

        let g5 = vm.beginBalloonGesture(b)                       // resize: the origin stays put
        vm.updateBalloon(b, frame: CGRect(x: n.minX, y: n.minY, width: n.width - 0.05, height: n.height),
                         tail: nil, text: nil)
        vm.endBalloonGesture(g5)
        assertStored("a resize leaves the dropped tail where it was")

        reset()
        let g6 = vm.beginBalloonGesture(b)                       // nudge: the tail would land past the panel
        vm.updateBalloon(b, frame: n.offsetBy(dx: 0, dy: -0.01), tail: nil, text: nil)
        vm.endBalloonGesture(g6)
        assertStored("a nudge doesn't put the tail on the panel edge")

        reset()
        let blocker = vm.addBalloon(to: placement)      // sits where the moved tail would go
        vm.updateBalloon(blocker, frame: CGRect(x: 0.2, y: n.maxY - 0.3 + 0.01, width: 0.3, height: 0.04),
                         tail: CGPoint(x: 0.9, y: 0.05), text: "Hi")
        let g7 = vm.beginBalloonGesture(b)
        vm.updateBalloon(b, frame: n.offsetBy(dx: 0, dy: -0.3), tail: nil, text: nil)
        vm.endBalloonGesture(g7)
        let blockedTip = CGPoint(x: 0.35, y: n.maxY + 0.03 - 0.3)
        assertKeptOutOfSight(at: blockedTip, "the tail isn't drawn under another balloon")
        vm.updateBalloon(blocker, frame: CGRect(x: 0.6, y: 0.05, width: 0.3, height: 0.04), tail: nil, text: nil)
        XCTAssertEqual(vm.drawnTail(for: b), blockedTip, "the tail comes back once the other balloon moves away")
        vm.deleteBalloon(blocker)

        reset()                                         // control: with room, the tail does move
        let g8 = vm.beginBalloonGesture(b)
        vm.updateBalloon(b, frame: n.offsetBy(dx: 0.3, dy: -0.3), tail: nil, text: nil)
        vm.endBalloonGesture(g8)
        XCTAssertEqual(b.tailX, 0.65, accuracy: 1e-9)
        XCTAssertEqual(b.tailY, n.maxY + 0.03 - 0.3, accuracy: 1e-9)

        reset()                                         // moved out and back in one drag
        let g9 = vm.beginBalloonGesture(b)
        vm.updateBalloon(b, frame: n.offsetBy(dx: 0.3, dy: -0.3), tail: nil, text: nil)
        vm.updateBalloon(b, frame: n.offsetBy(dx: 0, dy: -0.01), tail: nil, text: nil)
        vm.endBalloonGesture(g9)
        assertStored("dragged back to no room, the tail returns to its stored place")
    }

    /// A dropped tail isn't drawn where the tail as drawn would run under another balloon (even
    /// with its tip clear); one carried to the panel border is kept just inside it; a balloon drag
    /// is ended only by its own token.
    func testDroppedTailCarryChecksTheTailAndTheGestureToken() throws {
        let (_, chapter, _) = makeChapter(count: 1, approved: [0], dialogue: [], narration: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let page = try XCTUnwrap(placement.page)
        let panel = vm.slotRects(for: page)[placement.slotIndex].size

        let b = vm.addBalloon(to: placement)
        b.text = String(repeating: "word ", count: 80)
        func reset(tailX: Double = 0.35) {             // tail dropped: no room below the grown balloon
            b.x = 0.1; b.y = 0.85; b.width = 0.5; b.height = 0.1; b.tailX = tailX; b.tailY = 0.97
        }
        reset()
        let n = ComicPageRenderer.layoutFrame(vm.renderableBalloon(b), panelSize: panel)
        XCTAssertEqual(n.minX, 0.1, "precondition: growth keeps x")
        XCTAssertNil(vm.drawnTail(for: b), "precondition: no room for the tail")

        // Carried onto the left border (x exactly 0): kept just inside the panel, and drawn there.
        reset(tailX: 0.1)
        let g1 = vm.beginBalloonGesture(b)
        vm.updateBalloon(b, frame: CGRect(x: 0, y: n.minY - 0.3, width: n.width, height: n.height),
                         tail: nil, text: nil)
        vm.endBalloonGesture(g1)
        XCTAssertEqual(b.tailX, Double(ComicPageRenderer.tipInset), accuracy: 1e-9, "kept just inside the panel")
        XCTAssertEqual(b.tailY, n.maxY + 0.03 - 0.3, accuracy: 1e-9)
        XCTAssertEqual(vm.drawnTail(for: b), CGPoint(x: b.tailX, y: b.tailY), "and drawn there")


        // Only the drag's own token ends it: after a stale end the move still carries the tail.
        reset()
        let g2 = vm.beginBalloonGesture(b)
        vm.endBalloonGesture(UUID())
        vm.endBalloonGesture(nil)
        let moved = n.offsetBy(dx: 0.3, dy: -0.3)
        vm.updateBalloon(b, frame: moved, tail: nil, text: nil)
        XCTAssertEqual(b.tailY, moved.maxY + 0.03, accuracy: 1e-9, "the drag is still running")
        vm.endBalloonGesture(g2)
        reset()
        vm.updateBalloon(b, frame: moved, tail: nil, text: nil)
        XCTAssertEqual(b.tailY, 0.97, accuracy: 1e-9, "ended: a move no longer carries the tail")

        // A balloon beside the tip, under the tail's base: not carried, though the tip is clear.
        reset()
        let tip = CGPoint(x: 0.65, y: moved.maxY + 0.03)
        let side = vm.addBalloon(to: placement)
        // Level with the wedge's base, its ellipse starting just right of the tip's x.
        vm.updateBalloon(side, frame: CGRect(x: tip.x + 0.01, y: moved.maxY - 0.02, width: 0.25, height: 0.04),
                         tail: CGPoint(x: 0.95, y: 0.05), text: "Hi")
        let sideFrame = ComicPageRenderer.layoutFrame(vm.renderableBalloon(side), panelSize: panel)
        XCTAssertFalse(sideFrame.contains(tip), "precondition: the tip is clear of the side balloon")
        XCTAssertFalse(ComicPageRenderer.tailIsClear(.speech, frame: moved, tip: tip, others: [(.speech, sideFrame)], panelSize: panel),
                       "precondition: the tail as drawn reaches under it")
        let g3 = vm.beginBalloonGesture(b)
        vm.updateBalloon(b, frame: moved, tail: nil, text: nil)
        vm.endBalloonGesture(g3)
        XCTAssertNil(vm.drawnTail(for: b), "the tail isn't drawn under the side balloon")
        XCTAssertEqual(b.tailY, tip.y, accuracy: 1e-9, "it is kept beside the moved balloon, not at its old point")
        vm.deleteBalloon(side)
        XCTAssertEqual(vm.drawnTail(for: b), tip, "and comes back once the side balloon is gone")

        // A thought tail ends in circles: a balloon just beside its tip blocks it, not a speech tail.
        let near = vm.addBalloon(to: placement)
        // The last circle's radius (as in the renderer), in points; the near balloon starts half of
        // it beside the tip, level with it.
        let r = 0.44 * max(3, min(moved.width * panel.width, moved.height * panel.height) * 0.09)
        vm.updateBalloon(near, frame: CGRect(x: tip.x + r / 2 / panel.width, y: tip.y - 0.02, width: 0.2, height: 0.04),
                         tail: CGPoint(x: 0.95, y: 0.05), text: "Hi")
        let nearFrame = ComicPageRenderer.layoutFrame(vm.renderableBalloon(near), panelSize: panel)
        XCTAssertEqual(nearFrame.midY, tip.y, accuracy: 1e-9, "precondition: its ellipse's left end is level with the tip")
        XCTAssertTrue(ComicPageRenderer.tailIsClear(.speech, frame: moved, tip: tip, others: [(.speech, nearFrame)], panelSize: panel),
                      "precondition: a speech tail clears it")
        XCTAssertFalse(ComicPageRenderer.tailIsClear(.thought, frame: moved, tip: tip, others: [(.speech, nearFrame)], panelSize: panel),
                       "precondition: a thought tail's last circle doesn't")
        b.text = "Hi"                                   // no growth for either kind (thought text sits further in)
        XCTAssertEqual(ComicPageRenderer.layoutFrame(vm.renderableBalloon(b), panelSize: panel), moved)
        XCTAssertEqual(vm.drawnTail(for: b), tip)
        vm.setBalloonKind(b, kind: .thought)
        XCTAssertEqual(ComicPageRenderer.layoutFrame(vm.renderableBalloon(b), panelSize: panel), moved)
        XCTAssertNil(vm.drawnTail(for: b), "the thought tail is left out beside the near balloon")
    }

    /// A tail the user aimed past a later balloon is left out while that balloon covers it, but
    /// moving its own balloon keeps the aim: it is not cut back to the balloon's edge.
    func testBlockedTailKeepsItsAimWhenItsBalloonMoves() throws {
        let (_, chapter, _) = makeChapter(count: 1, approved: [0], dialogue: [], narration: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)

        let b = vm.addBalloon(to: placement)
        vm.updateBalloon(b, frame: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.15),
                         tail: CGPoint(x: 0.35, y: 0.8), text: "Hi")
        XCTAssertEqual(vm.drawnTail(for: b), CGPoint(x: 0.35, y: 0.8), "precondition: drawn without a blocker")
        let blocker = vm.addBalloon(to: placement)
        vm.updateBalloon(blocker, frame: CGRect(x: 0.2, y: 0.45, width: 0.3, height: 0.1),
                         tail: CGPoint(x: 0.9, y: 0.05), text: "Hi")
        XCTAssertNil(vm.drawnTail(for: b), "precondition: the later balloon covers the tail")

        let g = vm.beginBalloonGesture(b)
        vm.updateBalloon(b, frame: CGRect(x: 0.05, y: 0.1, width: 0.5, height: 0.15), tail: nil, text: nil)
        vm.endBalloonGesture(g)
        XCTAssertEqual(b.tailX, 0.35, accuracy: 1e-9, "the aim is kept")
        XCTAssertEqual(b.tailY, 0.8, accuracy: 1e-9)
        vm.deleteBalloon(blocker)
        XCTAssertEqual(vm.drawnTail(for: b), CGPoint(x: 0.35, y: 0.8), "and drawn once the blocker is gone")
    }

    /// A drag's start is reused only by the same drag (same owner and start location), so one left
    /// over from a cancelled drag is replaced.
    func testDragStartIsTiedToItsDrag() {
        let a = UUID(), b = UUID()
        let first = ComicDragStart<Int>.resolve(nil, owner: a, location: CGPoint(x: 1, y: 2)) { 1 }
        XCTAssertTrue(first.isNew)
        let same = ComicDragStart.resolve(first.drag, owner: a, location: CGPoint(x: 1, y: 2)) { 2 }
        XCTAssertFalse(same.isNew)
        XCTAssertEqual(same.drag.id, first.drag.id, "the drag keeps its id (the balloon gesture's token)")
        XCTAssertEqual(same.drag.value, 1)
        let moved = ComicDragStart.resolve(first.drag, owner: a, location: CGPoint(x: 5, y: 2)) { 3 }
        XCTAssertTrue(moved.isNew)
        XCTAssertEqual(moved.drag.value, 3)
        XCTAssertNotEqual(moved.drag.id, first.drag.id, "a new drag gets a new id")
        let other = ComicDragStart.resolve(first.drag, owner: b, location: CGPoint(x: 1, y: 2)) { 4 }
        XCTAssertTrue(other.isNew)
        XCTAssertEqual(other.drag.value, 4)
    }

    func testDecodeImageFallsBackToDataWhenFileIsMissingOrUnreadable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("comic-decode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = dir.appendingPathComponent("ok.png")
        try writePNG(gray: 0.5, width: 8, height: 8, to: png)
        let data = try Data(contentsOf: png)
        let notImage = dir.appendingPathComponent("bad.png")
        try Data("not an image".utf8).write(to: notImage)
        let missing = dir.appendingPathComponent("gone.png").path

        XCTAssertNotNil(ComicLayoutViewModel.decodeImage(path: png.path, data: nil))
        XCTAssertNotNil(ComicLayoutViewModel.decodeImage(path: nil, data: data))
        XCTAssertNotNil(ComicLayoutViewModel.decodeImage(path: missing, data: data), "missing file -> data")
        XCTAssertNotNil(ComicLayoutViewModel.decodeImage(path: notImage.path, data: data), "bad file -> data")
        XCTAssertNil(ComicLayoutViewModel.decodeImage(path: missing, data: nil))
        XCTAssertNil(ComicLayoutViewModel.decodeImage(path: nil, data: nil))
    }

    func testChapterWillBeDeletedClosesItOnlyWhenOpen() throws {
        let (project, chapter, _) = makeChapter(count: 2, approved: [0, 1])
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        vm.selectedPlacement = try XCTUnwrap(allPlacements(chapter).first)
        XCTAssertNotNil(vm.selectedPage)

        let other = StoryChapter(title: "Other", sortOrder: 1)
        context.insert(other)
        other.project = project
        vm.chapterWillBeDeleted(other)
        XCTAssertEqual(vm.chapter?.id, chapter.id, "deleting another chapter leaves the open one")
        XCTAssertNotNil(vm.selectedPlacement)

        vm.chapterWillBeDeleted(chapter)
        XCTAssertNil(vm.chapter)
        XCTAssertNil(vm.selectedPage)
        XCTAssertNil(vm.selectedPlacement)
        XCTAssertNil(vm.selectedBalloon)
    }

    func testProjectWillBeDeletedClearsItsComicState() throws {
        let (project, chapter, _) = makeChapter(count: 1, approved: [0])
        let vm = makeVM(chapter)
        vm.selectedProject = project
        vm.autoLayoutChapter()

        let other = StoryProject(name: "Other")
        context.insert(other)
        vm.projectWillBeDeleted(other)
        XCTAssertEqual(vm.selectedProject?.id, project.id)
        XCTAssertEqual(vm.chapter?.id, chapter.id)

        vm.projectWillBeDeleted(project)
        XCTAssertNil(vm.selectedProject)
        XCTAssertNil(vm.chapter)
        XCTAssertNil(vm.selectedPage)
    }

    func testDialogueInsertedBeforeEditedLineKeepsBoth() throws {
        let (_, chapter, scenes) = makeChapter(count: 1, approved: [0], narration: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let edited = try balloon(placement, text: "General Kenobi")
        vm.updateBalloon(edited, frame: nil, tail: nil, text: "Mine")

        scenes[0].dialogueLines = [line("Cy", "Wait!")] + scenes[0].dialogueLines
        vm.sceneDidChange(scenes[0])

        XCTAssertEqual(placement.balloons.map(\.text).sorted(), ["Hello there", "Mine", "Wait!"])
        XCTAssertTrue(placement.balloons.contains { $0.id == edited.id })
        // Draw order follows the new line order; the edited balloon sits at its line's slot.
        let ordered = placement.balloons.sorted { $0.sortOrder < $1.sortOrder }.map(\.text)
        XCTAssertEqual(ordered, ["Wait!", "Hello there", "Mine"])
    }

    /// A user-edited balloon whose source line was deleted is kept (user edits are never touched
    /// automatically); every remaining line still gets exactly one balloon.
    func testRemovingEditedLinesSourceKeepsUserBalloon() throws {
        let (_, chapter, scenes) = makeChapter(count: 1, approved: [0], narration: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let edited = try balloon(placement, text: "Hello there")
        vm.updateBalloon(edited, frame: nil, tail: nil, text: "Mine")

        scenes[0].dialogueLines = [line("Ben", "General Kenobi")]
        vm.sceneDidChange(scenes[0])

        XCTAssertEqual(placement.balloons.map(\.text).sorted(), ["General Kenobi", "Mine"])
        XCTAssertTrue(placement.balloons.contains { $0.id == edited.id })
    }

    func testEditingTextOfEditedLinesSourceInPlaceDoesNotDuplicate() throws {
        let (_, chapter, scenes) = makeChapter(count: 1, approved: [0])
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let edited = try balloon(placement, text: "Hello there")
        vm.updateBalloon(edited, frame: nil, tail: nil, text: "Mine")

        // Typing into the scene's line one keystroke at a time.
        for text in ["Hello there!", "Hello there!!"] {
            var lines = scenes[0].dialogueLines
            lines[0].text = text
            scenes[0].dialogueLines = lines
            vm.sceneDidChange(scenes[0])
        }
        XCTAssertEqual(placement.balloons.map(\.text).sorted(), ["General Kenobi", "Meanwhile…", "Mine"])
    }

    func testSceneContentChangeIsDebounced() async throws {
        let (_, _, scenes) = makeChapter(count: 1, approved: [0])
        let studio = StoryStudioViewModel()
        var count = 0
        studio.onSceneChanged = { _ in count += 1 }
        for _ in 0..<5 { studio.scheduleSceneContentChanged(scenes[0]) }
        XCTAssertEqual(count, 0)
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(count, 1)
    }

    func testProjectScopeExportWithoutSelectedChapter() throws {
        let (project, chapter, _) = makeChapter(count: 1, approved: [0])
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        vm.chapter = nil
        vm.selectedProject = project
        XCTAssertFalse(vm.canExport(scope: .chapter))
        XCTAssertTrue(vm.canExport(scope: .project))
        XCTAssertEqual(vm.exportPages(scope: .project).count, chapter.pages.count)
        XCTAssertEqual(vm.defaultFileName(format: .cbz, scope: .project), "Proj.cbz")
    }

    func testLivePlacementIsNilAfterRemoval() throws {
        let (_, chapter, _) = makeChapter(count: 1, approved: [0])
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let id = placement.id
        XCTAssertNotNil(vm.livePlacement(id: id))
        vm.removePlacement(placement)
        XCTAssertNil(vm.livePlacement(id: id))
    }

    func testUnapproveKeepsPlacementAndEditedBalloons() throws {
        let (_, chapter, scenes) = makeChapter(count: 2, approved: [0, 1])
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        XCTAssertEqual(allPlacements(chapter).count, 2)
        let placement = try XCTUnwrap(allPlacements(chapter).first { $0.sceneId == scenes[1].id })
        vm.updateCrop(placement, zoom: 2, offset: CGPoint(x: 0.5, y: -0.25))
        let balloon = try XCTUnwrap(placement.balloons.first { $0.sourceRole == ComicLayoutViewModel.dialogueRole })
        vm.updateBalloon(balloon, frame: CGRect(x: 0.6, y: 0.6, width: 0.3, height: 0.1), tail: nil, text: "Edited!")

        scenes[1].approvedVariant?.isApproved = false
        scenes[1].isApproved = false
        vm.sceneDidChange(scenes[1])

        let kept = try XCTUnwrap(allPlacements(chapter).first { $0.sceneId == scenes[1].id })
        XCTAssertEqual(kept.id, placement.id)
        XCTAssertEqual(allPlacements(chapter).count, 2)
        XCTAssertEqual(kept.cropZoom, 2)
        XCTAssertEqual(kept.cropOffsetX, 0.5)
        XCTAssertTrue(kept.balloons.contains { $0.id == balloon.id && $0.text == "Edited!" && $0.userEdited })
        // Not in either tray list while it is still placed.
        XCTAssertFalse(vm.unplacedApprovedScenes.contains { $0.id == scenes[1].id })
        XCTAssertFalse(vm.unapprovedScenes.contains { $0.id == scenes[1].id })
        // Rendered as a placeholder (no image) rather than dropped.
        let page = try XCTUnwrap(kept.page)
        XCTAssertEqual(vm.renderable(page).panels.count, page.placements.count)

        // Auto-layout and re-layout keep it too.
        vm.autoLayoutChapter()
        vm.relayoutPage(page)
        XCTAssertTrue(allPlacements(chapter).contains { $0.id == placement.id })
        XCTAssertTrue(kept.balloons.contains { $0.id == balloon.id })
    }

    func testDeletingApprovedVariantKeepsPlacement() throws {
        let (_, chapter, scenes) = makeChapter(count: 1, approved: [0])
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)

        let studio = StoryStudioViewModel()
        studio.setModelContext(context)
        studio.onSceneChanged = { vm.sceneDidChange($0) }
        studio.selectedScene = scenes[0]
        studio.deleteVariant(try XCTUnwrap(scenes[0].approvedVariant))

        XCTAssertFalse(scenes[0].isApproved)
        XCTAssertEqual(allPlacements(chapter).map(\.id), [placement.id])
    }

    func testAutoLayoutDropsPlacementOfDeletedScene() throws {
        let (_, chapter, scenes) = makeChapter(count: 2, approved: [0, 1])
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        XCTAssertEqual(allPlacements(chapter).count, 2)
        chapter.scenes.removeAll { $0.id == scenes[1].id }
        context.delete(scenes[1])
        vm.autoLayoutChapter()
        XCTAssertEqual(allPlacements(chapter).map(\.sceneId), [scenes[0].id])
    }

    func testStoryStudioApprovalAndEditsNotifyComicLayout() throws {
        let (_, chapter, scenes) = makeChapter(count: 1, approved: [0])
        let comic = makeVM(chapter)
        comic.autoLayoutChapter()
        XCTAssertEqual(allPlacements(chapter).count, 1)

        let studio = StoryStudioViewModel()
        studio.setModelContext(context)
        var notified: [UUID] = []
        studio.onSceneChanged = { scene in
            notified.append(scene.id)
            comic.sceneDidChange(scene)
        }
        studio.selectedScene = scenes[0]
        let variant = try XCTUnwrap(scenes[0].approvedVariant)

        studio.sceneContentChanged(scenes[0])
        studio.unapproveVariant(variant)
        XCTAssertEqual(allPlacements(chapter).count, 1, "unapprove keeps the placement")
        studio.approveVariant(variant)
        XCTAssertEqual(notified, [scenes[0].id, scenes[0].id, scenes[0].id])
        XCTAssertEqual(allPlacements(chapter).count, 1)
        XCTAssertTrue(comic.unplacedApprovedScenes.isEmpty)
    }

    // MARK: - Template / placement editing

    func testSetTemplateWithFewerSlotsReturnsScenesToTray() throws {
        let (_, chapter, _) = makeChapter(count: 4, approved: [0, 1, 2, 3])
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let page = try XCTUnwrap(chapter.sortedPages.max { $0.placements.count < $1.placements.count })
        let before = page.placements.count
        XCTAssertGreaterThanOrEqual(before, 2)
        XCTAssertEqual(vm.unplacedApprovedScenes.count, 0)

        vm.setTemplate("splash", for: page)

        XCTAssertEqual(page.templateId, "splash")
        XCTAssertEqual(page.placements.count, 1)
        XCTAssertEqual(page.placements.first?.slotIndex, 0)
        XCTAssertEqual(vm.unplacedApprovedScenes.count, before - 1)
    }

    func testPlaceFromTraySwapsOccupantBackToTray() throws {
        let (_, chapter, scenes) = makeChapter(count: 2, approved: [0, 1], hint: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        // hint nil = full → one splash page per scene.
        XCTAssertEqual(chapter.pages.count, 2)
        let page0 = chapter.sortedPages[0]
        vm.setTemplate("stack2", for: page0)
        let page1 = chapter.sortedPages[1]
        vm.deletePage(page1)
        XCTAssertEqual(vm.unplacedApprovedScenes.map(\.id), [scenes[1].id])

        // Place scene 1 into page0's occupied slot 0 → scene 0 returns to the tray.
        vm.place(sceneId: scenes[1].id, on: page0, slot: 0)
        XCTAssertEqual(page0.placements.first { $0.slotIndex == 0 }?.sceneId, scenes[1].id)
        XCTAssertEqual(vm.unplacedApprovedScenes.map(\.id), [scenes[0].id])

        // Place scene 0 into empty slot 1, then move scene 1 onto slot 1 → swap.
        vm.place(sceneId: scenes[0].id, on: page0, slot: 1)
        vm.place(sceneId: scenes[1].id, on: page0, slot: 1)
        XCTAssertEqual(page0.placements.first { $0.slotIndex == 1 }?.sceneId, scenes[1].id)
        XCTAssertEqual(page0.placements.first { $0.slotIndex == 0 }?.sceneId, scenes[0].id)
        XCTAssertEqual(page0.placements.count, 2)
    }

    func testStalePlacementSkippedAndCleanedUp() throws {
        let (_, chapter, scenes) = makeChapter(count: 2, approved: [0, 1], hint: "quarter")
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let page = try XCTUnwrap(chapter.sortedPages.first { $0.placements.count == 2 })

        // Delete scene 1 (as StoryStudioViewModel.deleteScene does).
        chapter.scenes.removeAll { $0.id == scenes[1].id }
        context.delete(scenes[1])

        XCTAssertEqual(vm.renderable(page).panels.count, 1)
        vm.relayoutPage(page)
        XCTAssertEqual(page.placements.count, 1)
    }

    // MARK: - Rendering

    func testRTLProjectMirrorsRenderableSlots() throws {
        let (project, chapter, _) = makeChapter(count: 2, approved: [0, 1])
        let vm = makeVM(chapter)
        let page = try XCTUnwrap(vm.addPage(templateId: "grid2x2"))
        vm.place(sceneId: chapter.sortedScenes[0].id, on: page, slot: 0)
        vm.place(sceneId: chapter.sortedScenes[1].id, on: page, slot: 1)

        let ltr = vm.renderable(page)
        project.comicReadingRTL = true
        let rtl = vm.renderable(page)

        XCTAssertEqual(ltr.panels.count, 2)
        XCTAssertEqual(rtl.panels.count, 2)
        let w = ltr.pageSize.width
        for (a, b) in zip(ltr.panels, rtl.panels) {
            XCTAssertEqual(b.slot.minX, w - a.slot.maxX, accuracy: 0.001)
            XCTAssertEqual(b.slot.minY, a.slot.minY, accuracy: 0.001)
        }
        // First reading-order panel sits on the right in RTL.
        XCTAssertGreaterThan(rtl.panels[0].slot.minX, rtl.panels[1].slot.minX)
        XCTAssertEqual(ltr.pageSize, ComicPageRenderer.pageSize(for: project))
    }

    // MARK: - Export helpers

    func testDefaultExportFileNames() {
        let (_, chapter, _) = makeChapter(count: 1, approved: [0])
        let vm = makeVM(chapter)
        XCTAssertEqual(vm.defaultFileName(format: .pdf, scope: .chapter), "Proj - Ch One.pdf")
        XCTAssertEqual(vm.defaultFileName(format: .cbz, scope: .project), "Proj.cbz")
    }

    func testExportMetadata() throws {
        let (_, chapter, _) = makeChapter(count: 1, approved: [0])
        chapter.sortOrder = 2
        let vm = makeVM(chapter)
        let chapterMeta = try XCTUnwrap(vm.exportMetadata(scope: .chapter, pageCount: 4))
        XCTAssertEqual(chapterMeta.title, "Ch One")
        XCTAssertEqual(chapterMeta.series, "Proj")
        XCTAssertEqual(chapterMeta.number, 3)
        XCTAssertEqual(chapterMeta.pageCount, 4)
        let projectMeta = try XCTUnwrap(vm.exportMetadata(scope: .project, pageCount: 1))
        XCTAssertEqual(projectMeta.title, "Proj")
        XCTAssertNil(projectMeta.number)
    }

    func testEndToEndExportProducesValidCBZAndPDF() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("comic-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var paths: [Int: String] = [:]
        for i in 0..<3 {
            let url = dir.appendingPathComponent("panel\(i).png")
            try writePNG(gray: 0.2 + 0.2 * CGFloat(i), width: 64, height: 48, to: url)
            paths[i] = url.path
        }
        let (_, chapter, _) = makeChapter(count: 3, approved: [0, 1, 2], hint: nil, imagePaths: paths)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        // hint nil = full → splash page per scene.
        XCTAssertEqual(chapter.pages.count, 3)

        let pages = vm.exportPages(scope: .chapter)
        XCTAssertEqual(pages.count, 3)
        XCTAssertTrue(pages.allSatisfy { $0.panels.count == 1 && $0.panels[0].image != nil },
                      "approved images load from variant.imagePath")

        let cbz = try await vm.makeExportData(format: .cbz, scope: .chapter)
        let names = zipEntryNames(cbz)
        XCTAssertEqual(names, ["ComicInfo.xml", "0001.jpg", "0002.jpg", "0003.jpg"])

        let pdf = try await vm.makeExportData(format: .pdf, scope: .project)
        let provider = try XCTUnwrap(CGDataProvider(data: pdf as CFData))
        let doc = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertEqual(doc.numberOfPages, 3)
    }

    func testExportWithNoPagesThrows() async {
        let (_, chapter, _) = makeChapter(count: 1, approved: [])
        let vm = makeVM(chapter)
        do {
            _ = try await vm.makeExportData(format: .pdf, scope: .chapter)
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? ComicLayoutError, .nothingToExport)
        }
    }

    // MARK: - Final-review fixes (caches, blank lines)

    func testThumbnailCachedUntilPageChangesThenRefreshedAfterQuiet() async throws {
        let (_, chapter, _) = makeChapter(count: 1, approved: [0])
        let vm = makeVM(chapter)
        vm.thumbnailDebounceNanoseconds = 50_000_000
        vm.autoLayoutChapter()
        let page = try XCTUnwrap(chapter.sortedPages.first)
        let first = try XCTUnwrap(vm.thumbnail(for: page, width: 110))
        XCTAssertTrue(first === vm.thumbnail(for: page, width: 110), "unchanged page reuses its thumbnail")

        let placement = try XCTUnwrap(page.placements.first)
        vm.updateCrop(placement, zoom: 2)
        vm.updateCrop(placement, zoom: 3)
        XCTAssertTrue(first === vm.thumbnail(for: page, width: 110), "edits do not re-render synchronously")

        try await Task.sleep(nanoseconds: 300_000_000)
        let second = try XCTUnwrap(vm.thumbnail(for: page, width: 110))
        XCTAssertFalse(first === second, "re-rendered after the quiet period")
        XCTAssertTrue(second === vm.thumbnail(for: page, width: 110))
    }

    func testImageCacheClearedOnChapterChangeAndAfterExport() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("comic-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("p.png")
        try writePNG(gray: 0.5, width: 32, height: 32, to: url)
        let (project, chapter, scenes) = makeChapter(count: 1, approved: [0], imagePaths: [0: url.path])
        let vm = makeVM(chapter)
        XCTAssertNotNil(vm.image(for: scenes[0]))
        XCTAssertEqual(vm.cachedImageCount, 1)
        vm.chapter = nil
        XCTAssertEqual(vm.cachedImageCount, 0)

        vm.chapter = chapter
        vm.selectedProject = project
        vm.autoLayoutChapter()
        XCTAssertNotNil(vm.image(for: scenes[0]))
        XCTAssertEqual(vm.cachedImageCount, 1)
        _ = try await vm.makeExportData(format: .pdf, scope: .chapter)
        XCTAssertEqual(vm.cachedImageCount, 0)
    }

    func testBlankDialogueLinesGetNoBalloonAndOrdinalsCountAllLines() throws {
        let (_, chapter, scenes) = makeChapter(count: 1, approved: [0], dialogue: ["   ", "Hello", "", "World"],
                                               narration: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let balloons = placement.balloons.sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(balloons.map(\.text), ["Hello", "World"])
        XCTAssertEqual(balloons.map(\.sourceIndex), [1, 3])
        XCTAssertEqual(balloons.map(\.sourceCount), [4, 4])

        // Edit "World", then add another blank line: the edit stays matched, nothing duplicates.
        let world = try XCTUnwrap(balloons.last)
        vm.updateBalloon(world, frame: nil, tail: nil, text: "World!!")
        var lines = scenes[0].dialogueLines
        lines.append(DialogueLine(speakerCharacterId: nil, speakerName: "Ann", text: " ", kind: .speech))
        scenes[0].dialogueLines = lines
        vm.sceneDidChange(scenes[0])
        let after = placement.balloons.sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(after.map(\.text), ["Hello", "World!!"])
    }

    func testEditedBalloonSurvivesLineBlankedThenRetyped() throws {
        let (_, chapter, scenes) = makeChapter(count: 1, approved: [0], dialogue: ["Hello", "World"], narration: nil)
        let vm = makeVM(chapter)
        vm.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first)
        let edited = try XCTUnwrap(placement.balloons.first { $0.text == "Hello" })
        vm.updateBalloon(edited, frame: CGRect(x: 0.5, y: 0.5, width: 0.3, height: 0.1), tail: nil, text: "Hello!!")

        func setLine0(_ text: String) {
            var lines = scenes[0].dialogueLines
            lines[0].text = text
            scenes[0].dialogueLines = lines
            vm.sceneDidChange(scenes[0])
        }
        setLine0("")                 // backspaced to empty, debounce fired
        setLine0("Goodbye")          // retyped
        vm.relayoutPage(try XCTUnwrap(placement.page))

        let balloons = placement.balloons.sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(balloons.count, 2, "no duplicate balloon for the re-typed line")
        XCTAssertEqual(balloons.map(\.text), ["Hello!!", "World"])
        XCTAssertEqual(balloons.first?.id, edited.id)
        XCTAssertEqual(balloons.first?.sourceIndex, 0)
    }

    // MARK: - Follow-up fixes (thumbnails on placement removal, export warning)

    func testDeletingPlacedSceneInvalidatesPageThumbnail() throws {
        let (_, chapter, scenes) = makeChapter(count: 2, approved: [0, 1])
        let comic = makeVM(chapter)
        comic.autoLayoutChapter()
        let placement = try XCTUnwrap(allPlacements(chapter).first { $0.sceneId == scenes[1].id })
        let page = try XCTUnwrap(placement.page)
        let before = comic.thumbnailChangeCount(for: page)

        let studio = StoryStudioViewModel()
        studio.setModelContext(context)
        studio.onSceneWillBeDeleted = { comic.sceneWillBeDeleted($0) }
        studio.deleteScene(scenes[1])

        XCTAssertGreaterThan(comic.thumbnailChangeCount(for: page), before, "page thumbnail marked stale")
        XCTAssertEqual(allPlacements(chapter).map(\.sceneId), [scenes[0].id], "placement of deleted scene removed")

        // Stale-placement cleanup (scene deleted elsewhere) invalidates the page too.
        let other = try XCTUnwrap(allPlacements(chapter).first?.page)
        let mid = comic.thumbnailChangeCount(for: other)
        chapter.scenes.removeAll { $0.id == scenes[0].id }
        context.delete(scenes[0])
        comic.relayoutPage(other)
        XCTAssertGreaterThan(comic.thumbnailChangeCount(for: other), mid)
        XCTAssertTrue(allPlacements(chapter).isEmpty)
    }

    func testPlaceholderPanelCountForChapterAndProject() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("comic-count-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func png(_ name: String) throws -> String {
            let url = dir.appendingPathComponent(name)
            try writePNG(gray: 0.5, width: 32, height: 32, to: url)
            return url.path
        }
        let (project, chapter, scenes) = makeChapter(count: 1, approved: [0], imagePaths: [0: try png("a.png")])
        let comic = makeVM(chapter)
        comic.selectedProject = project
        comic.autoLayoutChapter()
        let n1 = await comic.placeholderPanelCount(scope: .chapter)
        XCTAssertEqual(n1, 0)
        let n2 = await comic.placeholderPanelCount(scope: .project)
        XCTAssertEqual(n2, 0)

        // Un-approved scene keeps its placement → placeholder.
        scenes[0].approvedVariant?.isApproved = false
        scenes[0].isApproved = false
        comic.sceneDidChange(scenes[0])
        let n3 = await comic.placeholderPanelCount(scope: .chapter)
        XCTAssertEqual(n3, 1)

        // Second chapter: approved with an image, approved with a missing file, and one un-approved.
        let ch2 = StoryChapter(title: "Ch Two", sortOrder: 1)
        context.insert(ch2)
        ch2.project = project
        let paths: [String?] = [try png("b.png"), dir.appendingPathComponent("gone.png").path, try png("c.png")]
        var ch2Scenes: [StoryScene] = []
        for i in 0..<3 {
            let s = StoryScene(title: "T\(i)", sortOrder: i)
            context.insert(s)
            s.chapter = ch2
            let v = SceneVariant(prompt: "p", imagePath: paths[i], isSelected: true, isApproved: true)
            context.insert(v)
            v.scene = s
            s.isApproved = true
            ch2Scenes.append(s)
        }
        comic.chapter = ch2
        comic.autoLayoutChapter()
        ch2Scenes[2].approvedVariant?.isApproved = false
        ch2Scenes[2].isApproved = false
        comic.sceneDidChange(ch2Scenes[2])
        let n4 = await comic.placeholderPanelCount(scope: .chapter)
        XCTAssertEqual(n4, 2, "missing file + un-approved")
        let n5 = await comic.placeholderPanelCount(scope: .project)
        XCTAssertEqual(n5, 3)

        // A placement whose scene is gone is not drawn at all, so it is not counted.
        ch2.scenes.removeAll { $0.id == ch2Scenes[2].id }
        context.delete(ch2Scenes[2])
        let n6 = await comic.placeholderPanelCount(scope: .chapter)
        XCTAssertEqual(n6, 1)
        let n7 = await comic.placeholderPanelCount(scope: .project)
        XCTAssertEqual(n7, 2)
    }

    func testPlaceholderCountDecodesImagesOffMainAndWarmsCache() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("comic-async-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var paths: [Int: String] = [:]
        for i in 0..<2 {
            let url = dir.appendingPathComponent("p\(i).png")
            try writePNG(gray: 0.4, width: 32, height: 32, to: url)
            paths[i] = url.path
        }
        let (project, chapter, _) = makeChapter(count: 2, approved: [0, 1], imagePaths: paths)
        let comic = makeVM(chapter)
        comic.selectedProject = project
        comic.autoLayoutChapter()
        _ = try await comic.makeExportData(format: .pdf, scope: .chapter)   // clears the image cache
        XCTAssertEqual(comic.cachedImageCount, 0)

        let decodeThreads = DecodeThreadLog()
        comic.imageDecoder = { path, data in
            decodeThreads.record(Thread.isMainThread)
            return ComicLayoutViewModel.decodeImage(path: path, data: data)
        }
        let count = await comic.placeholderPanelCount(scope: .chapter)
        XCTAssertEqual(count, 0)
        XCTAssertEqual(comic.cachedImageCount, 2, "decoded images are kept for the export that follows")
        XCTAssertEqual(decodeThreads.calls.count, 2)
        XCTAssertFalse(decodeThreads.calls.contains(true), "images must not be decoded on the main thread")
    }

    /// A decode that fails because the file was still being written must not override a retry the
    /// scene asked for while that decode was in flight.
    func testStaleDecodeFailureDoesNotOverrideRetryRequestedMidFlight() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("comic-stale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("late.png")              // not written yet
        let (project, chapter, scenes) = makeChapter(count: 1, approved: [0], imagePaths: [0: url.path])
        let comic = makeVM(chapter)
        comic.selectedProject = project
        comic.autoLayoutChapter()
        comic.releaseExportImages()

        let gate = GatedDecoder(failFirst: true)
        comic.imageDecoder = gate.decode
        let check = Task { await comic.placeholderPanelCount(scope: .chapter) }
        try await gate.waitUntilFirstCallBlocks()
        try writePNG(gray: 0.5, width: 32, height: 32, to: url)         // file finishes writing…
        comic.sceneDidChange(scenes[0])                                  // …and the scene asks for a retry
        gate.release()                                                   // the stale decode now reports failure

        let count = await check.value
        XCTAssertEqual(count, 0, "the retry must load the finished file, not keep the stale failure")
        XCTAssertNotNil(comic.image(for: scenes[0]))
    }

    /// If the approved image changes while the check is loading images, the new image is loaded off
    /// the main thread too.
    func testApprovedImageChangedMidFlightIsStillDecodedOffMain() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("comic-change-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var paths: [Int: String] = [:]
        for i in 0..<2 {
            let url = dir.appendingPathComponent("p\(i).png")
            try writePNG(gray: 0.4, width: 32, height: 32, to: url)
            paths[i] = url.path
        }
        let newURL = dir.appendingPathComponent("new.png")
        try writePNG(gray: 0.6, width: 32, height: 32, to: newURL)
        let (project, chapter, scenes) = makeChapter(count: 2, approved: [0, 1], imagePaths: paths)
        let comic = makeVM(chapter)
        comic.selectedProject = project
        comic.autoLayoutChapter()
        comic.releaseExportImages()

        let gate = GatedDecoder(failFirst: false)
        comic.imageDecoder = gate.decode
        let check = Task { await comic.placeholderPanelCount(scope: .chapter) }
        try await gate.waitUntilFirstCallBlocks()
        // The user approves a different variant for scene 0 while images load.
        scenes[0].approvedVariant?.isApproved = false
        let v2 = SceneVariant(prompt: "p2", imagePath: newURL.path, isSelected: true, isApproved: true)
        context.insert(v2)
        v2.scene = scenes[0]
        comic.sceneDidChange(scenes[0])
        gate.release()

        let count = await check.value
        XCTAssertEqual(count, 0)
        XCTAssertFalse(gate.calls.contains(true), "no image may be decoded on the main thread")
        XCTAssertTrue(gate.paths.contains(newURL.path), "the newly approved image was loaded")
    }

    /// Even if the approved image keeps changing for more passes than a fixed cap would allow, the
    /// check keeps loading in the background until things settle and never decodes on the main thread.
    func testRepeatedChangesDuringCheckNeverDecodeOnMain() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("comic-churn-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func png(_ name: String) throws -> String {
            let url = dir.appendingPathComponent(name)
            try writePNG(gray: 0.5, width: 32, height: 32, to: url)
            return url.path
        }
        let (project, chapter, scenes) = makeChapter(count: 1, approved: [0], imagePaths: [0: try png("v0.png")])
        let comic = makeVM(chapter)
        comic.selectedProject = project
        comic.autoLayoutChapter()
        comic.releaseExportImages()

        let gate = GatedDecoder(failFirst: false, blockEveryCall: true)
        comic.imageDecoder = gate.decode
        let check = Task { await comic.placeholderPanelCount(scope: .chapter) }
        let changes = 7
        for i in 1...changes {
            try await gate.waitUntilBlocked(calls: i)
            scenes[0].approvedVariant?.isApproved = false
            let v = SceneVariant(prompt: "p\(i)", imagePath: try png("v\(i).png"), isSelected: true, isApproved: true)
            context.insert(v)
            v.scene = scenes[0]
            comic.sceneDidChange(scenes[0])
            gate.release()
        }
        try await gate.waitUntilBlocked(calls: changes + 1)
        gate.release()

        let count = await check.value
        XCTAssertEqual(count, 0)
        XCTAssertEqual(gate.calls.count, changes + 1)
        XCTAssertFalse(gate.calls.contains(true), "no image may be decoded on the main thread")
    }

    /// A retry requested while an image is loading must not throw away an image that loaded fine.
    func testRetryMidFlightKeepsSuccessfullyLoadedImage() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("comic-keep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("ok.png")
        try writePNG(gray: 0.5, width: 32, height: 32, to: url)
        let (project, chapter, scenes) = makeChapter(count: 1, approved: [0], imagePaths: [0: url.path])
        let comic = makeVM(chapter)
        comic.selectedProject = project
        comic.autoLayoutChapter()
        comic.releaseExportImages()

        let gate = GatedDecoder(failFirst: false)
        comic.imageDecoder = gate.decode
        let check = Task { await comic.placeholderPanelCount(scope: .chapter) }
        try await gate.waitUntilFirstCallBlocks()
        comic.sceneDidChange(scenes[0])                  // e.g. the user edits dialogue mid-check
        gate.release()

        let count = await check.value
        XCTAssertEqual(count, 0)
        XCTAssertEqual(gate.calls.count, 1, "the good image is kept, not loaded a second time")
    }

    /// A cancelled export frees the images it loaded instead of keeping them until the next clear.
    func testCancelledExportReleasesLoadedImages() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("comic-cancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("p.png")
        try writePNG(gray: 0.5, width: 32, height: 32, to: url)
        let (project, chapter, _) = makeChapter(count: 1, approved: [0], imagePaths: [0: url.path])
        let comic = makeVM(chapter)
        comic.selectedProject = project
        comic.autoLayoutChapter()
        comic.releaseExportImages()

        let gate = GatedDecoder(failFirst: false)
        comic.imageDecoder = gate.decode
        let export = Task { try await comic.makeExportData(format: .pdf, scope: .chapter) }
        try await gate.waitUntilFirstCallBlocks()
        export.cancel()
        gate.release()

        do {
            _ = try await export.value
            XCTFail("a cancelled export must not produce data")
        } catch is CancellationError {
        }
        XCTAssertEqual(comic.cachedImageCount, 0, "images loaded for the cancelled export are released")
    }

    /// A cancelled export check frees the images it loaded.
    func testCancelledCheckReleasesLoadedImages() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("comic-cancelcheck-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("p.png")
        try writePNG(gray: 0.5, width: 32, height: 32, to: url)
        let (project, chapter, _) = makeChapter(count: 1, approved: [0], imagePaths: [0: url.path])
        let comic = makeVM(chapter)
        comic.selectedProject = project
        comic.autoLayoutChapter()
        comic.releaseExportImages()

        let gate = GatedDecoder(failFirst: false)
        comic.imageDecoder = gate.decode
        let check = Task { await comic.placeholderPanelCount(scope: .chapter) }
        try await gate.waitUntilFirstCallBlocks()
        check.cancel()
        gate.release()
        _ = await check.value
        XCTAssertEqual(comic.cachedImageCount, 0, "images loaded for the cancelled check are released")
    }

    // MARK: - Helpers

    private func writePNG(gray: CGFloat, width: Int, height: Int, to url: URL) throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(gray: gray, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(ctx.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    /// Entry names from the ZIP central directory.
    private func zipEntryNames(_ d: Data) -> [String] {
        func u16(_ o: Int) -> Int { Int(d[d.startIndex + o]) | Int(d[d.startIndex + o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        let sig: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
        guard d.count >= 22,
              let eocd = stride(from: d.count - 22, through: 0, by: -1)
                .first(where: { Array(d[(d.startIndex + $0)..<(d.startIndex + $0 + 4)]) == sig }) else { return [] }
        var o = u32(eocd + 16)
        var names: [String] = []
        for _ in 0..<u16(eocd + 10) {
            guard u32(o) == 0x02014B50 else { return names }
            let n = u16(o + 28), e = u16(o + 30), c = u16(o + 32)
            names.append(String(decoding: d[(d.startIndex + o + 46)..<(d.startIndex + o + 46 + n)], as: UTF8.self))
            o += 46 + n + e + c
        }
        return names
    }
}

private nonisolated final class DecodeThreadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [Bool] = []
    func record(_ onMain: Bool) { lock.lock(); _calls.append(onMain); lock.unlock() }
    var calls: [Bool] { lock.lock(); defer { lock.unlock() }; return _calls }
}

/// Image decoder whose first call (or, with `blockEveryCall`, every call) blocks until `release()`,
/// so a test can change state while a background decode is in flight. Records whether each call
/// ran on the main thread.
private nonisolated final class GatedDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private let failFirst: Bool
    private let blockEveryCall: Bool
    private var _calls: [Bool] = []
    private var _paths: [String] = []
    private var blocked = 0

    init(failFirst: Bool, blockEveryCall: Bool = false) {
        self.failFirst = failFirst
        self.blockEveryCall = blockEveryCall
    }

    var calls: [Bool] { lock.lock(); defer { lock.unlock() }; return _calls }
    var paths: [String] { lock.lock(); defer { lock.unlock() }; return _paths }
    private var blockedCount: Int { lock.lock(); defer { lock.unlock() }; return blocked }

    var decode: @Sendable (String?, Data?) -> CGImage? {
        { [self] path, data in
            lock.lock()
            let isFirst = _calls.isEmpty
            // Never block the main thread: a regression that decodes there must fail, not hang.
            let shouldBlock = (isFirst || blockEveryCall) && !Thread.isMainThread
            _calls.append(Thread.isMainThread)
            if let path { _paths.append(path) }
            if shouldBlock { blocked += 1 }
            lock.unlock()
            if shouldBlock { gate.wait() }
            if isFirst && failFirst { return nil }
            return ComicLayoutViewModel.decodeImage(path: path, data: data)
        }
    }

    func release() { gate.signal() }

    func waitUntilFirstCallBlocks() async throws { try await waitUntilBlocked(calls: 1) }

    func waitUntilBlocked(calls n: Int) async throws {
        for _ in 0..<500 {
            if blockedCount >= n { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("decoder call \(n) never happened")
    }
}
