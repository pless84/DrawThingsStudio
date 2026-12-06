import XCTest
import SwiftData
@testable import DrawThingsStudio

final class ComicDataModelTests: XCTestCase {

    private func makeContext() throws -> ModelContext {
        let config = ModelConfiguration(schema: AppSchema.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: AppSchema.schema, configurations: [config])
        return ModelContext(container)
    }

    func testDialogueLinesRoundTrip() {
        let scene = StoryScene(title: "S", sceneDescription: "d")
        let lines = [
            DialogueLine(speakerCharacterId: UUID(), speakerName: "Mia", text: "Hi", kind: .speech),
            DialogueLine(speakerCharacterId: nil, speakerName: "Tom", text: "Hey", kind: .shout)
        ]
        scene.dialogueLines = lines
        XCTAssertEqual(scene.dialogueLines, lines)
        XCTAssertEqual(scene.dialogueText, "Mia: Hi\nTom: Hey")
        scene.dialogueLines = []
        XCTAssertNil(scene.dialogueLinesJSON)
        XCTAssertNil(scene.dialogueText)
    }

    func testParseLegacyDialogueSplitsNameColonLines() {
        let mia = StoryCharacter(name: "Mia", promptFragment: "")
        let lines = DialogueLine.parseLegacy("Mia: Hi there\n\n  tom : Time is 10:30\nJust a line", characters: [mia])
        XCTAssertEqual(lines, [
            DialogueLine(speakerCharacterId: mia.id, speakerName: "Mia", text: "Hi there", kind: .speech),
            DialogueLine(speakerCharacterId: nil, speakerName: "tom", text: "Time is 10:30", kind: .speech),
            DialogueLine(speakerCharacterId: nil, speakerName: "", text: "Just a line", kind: .speech)
        ])
    }

    func testDialogueLinesEmptyWhenNil() {
        let scene = StoryScene(title: "S", sceneDescription: "d")
        XCTAssertEqual(scene.dialogueLines, [])
    }

    func testBalloonKindMapping() {
        let b = ComicBalloon(kind: .thought, text: "x", x: 0, y: 0, width: 0.2, height: 0.1, tailX: 0, tailY: 0)
        XCTAssertEqual(b.kind, .thought)
        b.kindRaw = "bogus"
        XCTAssertEqual(b.kind, .speech)
        b.kind = .caption
        XCTAssertEqual(b.kindRaw, "caption")
    }

    func testChapterDeleteCascadesToPagesPlacementsBalloons() throws {
        let ctx = try makeContext()
        let chapter = StoryChapter(title: "C")
        ctx.insert(chapter)
        let page = ComicPage(sortOrder: 0, templateId: "t")
        ctx.insert(page)
        page.chapter = chapter
        let placement = ComicPanelPlacement(slotIndex: 0, sceneId: UUID())
        ctx.insert(placement)
        placement.page = page
        let balloon = ComicBalloon(kind: .speech, text: "Hi", x: 0.1, y: 0.1, width: 0.3, height: 0.2, tailX: 0.2, tailY: 0.5)
        ctx.insert(balloon)
        balloon.placement = placement
        try ctx.save()
        XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<ComicBalloon>()), 1)
        XCTAssertEqual(chapter.sortedPages.count, 1)

        ctx.delete(chapter)
        try ctx.save()
        XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<ComicPage>()), 0)
        XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<ComicPanelPlacement>()), 0)
        XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<ComicBalloon>()), 0)
    }

    func testProjectComicDefaults() {
        let p = StoryProject(name: "P")
        XCTAssertEqual(p.comicPageSize, "usComic")
        XCTAssertEqual(p.comicDPI, 300)
        XCTAssertFalse(p.comicReadingRTL)
    }
}
