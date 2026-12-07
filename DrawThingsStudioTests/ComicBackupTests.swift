import XCTest
import SwiftData
@testable import DrawThingsStudio

final class ComicBackupTests: XCTestCase {

    private func makeContext() throws -> ModelContext {
        let config = ModelConfiguration(schema: AppSchema.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: AppSchema.schema, configurations: [config])
        return ModelContext(container)
    }

    func testComicDataSurvivesBackupRoundTrip() throws {
        let src = try makeContext()
        let project = StoryProject(name: "P")
        src.insert(project)
        project.comicReadingRTL = true
        project.comicPageSize = "a4"
        project.comicDPI = 600
        let chapter = StoryChapter(title: "C", sortOrder: 0)
        src.insert(chapter)
        chapter.project = project
        let scene = StoryScene(title: "S", sceneDescription: "d")
        src.insert(scene)
        scene.chapter = chapter
        scene.dialogueLinesJSON = "[{\"x\":1}]"
        let page = ComicPage(sortOrder: 2, templateId: "grid-2x2")
        src.insert(page)
        page.chapter = chapter
        let placement = ComicPanelPlacement(slotIndex: 3, sceneId: scene.id, cropZoom: 1.5,
                                            cropOffsetX: 0.25, cropOffsetY: -0.5)
        src.insert(placement)
        placement.page = page
        let balloon = ComicBalloon(kind: .shout, text: "A & B", speakerName: "Mia",
                                   x: 0.1, y: 0.2, width: 0.4, height: 0.25,
                                   tailX: 0.3, tailY: 0.9, userEdited: true, sortOrder: 7)
        src.insert(balloon)
        balloon.placement = placement
        balloon.sourceRole = "dialogue"
        balloon.sourceText = "Original"
        balloon.sourceIndex = 2
        balloon.sourceCount = 3
        try src.save()

        let data = try JSONEncoder().encode(StoryProjectBackup(from: project))
        let decoded = try JSONDecoder().decode(StoryProjectBackup.self, from: data)
        let dst = try makeContext()
        decoded.insert(into: dst)
        try dst.save()

        let p = try XCTUnwrap(dst.fetch(FetchDescriptor<StoryProject>()).first)
        XCTAssertTrue(p.comicReadingRTL)
        XCTAssertEqual(p.comicPageSize, "a4")
        XCTAssertEqual(p.comicDPI, 600)
        let ch = try XCTUnwrap(p.chapters.first)
        XCTAssertEqual(ch.scenes.first?.dialogueLinesJSON, "[{\"x\":1}]")
        let pg = try XCTUnwrap(ch.pages.first)
        XCTAssertEqual(pg.id, page.id)
        XCTAssertEqual(pg.sortOrder, 2)
        XCTAssertEqual(pg.templateId, "grid-2x2")
        let pl = try XCTUnwrap(pg.placements.first)
        XCTAssertEqual(pl.id, placement.id)
        XCTAssertEqual(pl.sceneId, scene.id)
        XCTAssertEqual(pl.slotIndex, 3)
        XCTAssertEqual(pl.cropZoom, 1.5)
        XCTAssertEqual(pl.cropOffsetX, 0.25)
        XCTAssertEqual(pl.cropOffsetY, -0.5)
        let b = try XCTUnwrap(pl.balloons.first)
        XCTAssertEqual(b.id, balloon.id)
        XCTAssertEqual(b.kind, .shout)
        XCTAssertEqual(b.text, "A & B")
        XCTAssertEqual(b.speakerName, "Mia")
        XCTAssertEqual([b.x, b.y, b.width, b.height, b.tailX, b.tailY], [0.1, 0.2, 0.4, 0.25, 0.3, 0.9])
        XCTAssertTrue(b.userEdited)
        XCTAssertEqual(b.sortOrder, 7)
        XCTAssertEqual(b.sourceRole, "dialogue")
        XCTAssertEqual(b.sourceText, "Original")
        XCTAssertEqual(b.sourceIndex, 2)
        XCTAssertEqual(b.sourceCount, 3)
    }

    func testOldBalloonBackupWithoutSourceFieldsDecodes() throws {
        let json = """
        {"id":"\(UUID().uuidString)","kindRaw":"speech","text":"Hi","x":0,"y":0,"width":0.3,"height":0.2,
         "tailX":0,"tailY":0,"userEdited":true,"sortOrder":1}
        """
        let decoded = try JSONDecoder().decode(ComicBalloonBackup.self, from: Data(json.utf8))
        let b = decoded.toModel()
        XCTAssertEqual(b.text, "Hi")
        XCTAssertNil(b.sourceRole)
        XCTAssertNil(b.sourceText)
        XCTAssertNil(b.sourceIndex)
        XCTAssertNil(b.sourceCount)
    }

    func testOldBackupWithoutComicFieldsDecodes() throws {
        let src = try makeContext()
        let project = StoryProject(name: "Old")
        src.insert(project)
        let chapter = StoryChapter(title: "C", sortOrder: 0)
        src.insert(chapter)
        chapter.project = project
        let scene = StoryScene(title: "S", sceneDescription: "d")
        src.insert(scene)
        scene.chapter = chapter

        // Encode, then strip every new key so the fixture truly lacks them.
        let data = try JSONEncoder().encode(StoryProjectBackup(from: project))
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for k in ["comicReadingRTL", "comicPageSize", "comicDPI"] { obj.removeValue(forKey: k) }
        var chapters = try XCTUnwrap(obj["chapters"] as? [[String: Any]])
        for i in chapters.indices {
            chapters[i].removeValue(forKey: "pages")
            var scenes = try XCTUnwrap(chapters[i]["scenes"] as? [[String: Any]])
            for j in scenes.indices { scenes[j].removeValue(forKey: "dialogueLinesJSON") }
            chapters[i]["scenes"] = scenes
        }
        obj["chapters"] = chapters
        let old = try JSONSerialization.data(withJSONObject: obj)
        let text = String(decoding: old, as: UTF8.self)
        XCTAssertFalse(text.contains("comicDPI"))
        XCTAssertFalse(text.contains("\"pages\""))
        XCTAssertFalse(text.contains("dialogueLinesJSON"))

        let decoded = try JSONDecoder().decode(StoryProjectBackup.self, from: old)
        let dst = try makeContext()
        decoded.insert(into: dst)
        try dst.save()
        let p = try XCTUnwrap(dst.fetch(FetchDescriptor<StoryProject>()).first)
        XCTAssertFalse(p.comicReadingRTL)
        XCTAssertEqual(p.comicPageSize, "usComic")
        XCTAssertEqual(p.comicDPI, 300)
        XCTAssertEqual(p.chapters.first?.pages.count, 0)
        XCTAssertNil(p.chapters.first?.scenes.first?.dialogueLinesJSON)
    }
}
