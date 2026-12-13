import XCTest
import SwiftData
@testable import DrawThingsStudio

/// The chapter's original script: kept on import, carried through backups, shown in the Script column.
@MainActor
final class ChapterScriptTests: XCTestCase {

    private func makeContext() throws -> ModelContext {
        let config = ModelConfiguration(schema: AppSchema.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: AppSchema.schema, configurations: [config])
        return ModelContext(container)
    }

    private func draft(chapters: [DraftChapter]) -> ImportDraft {
        ImportDraft(characters: [DraftCharacter(name: "Mia", promptFragment: "short black hair")],
                    settings: [], chapters: chapters)
    }

    private func panel() -> DraftPanel {
        DraftPanel(action: "act", dialogue: [], narration: nil, characters: ["Mia"], setting: nil,
                   cameraAngle: nil, mood: nil, size: "half")
    }

    func testImportKeepsEachChaptersSourceText() throws {
        let ctx = try makeContext()
        let d = draft(chapters: [
            DraftChapter(title: "One", sourceText: "Mia walks in.\n\n\"Hi,\" she says.", panels: [panel()]),
            DraftChapter(title: "Two", sourceText: "  \n ", panels: [panel()])
        ])
        let project = d.makeProject(name: "P", artStyle: "", defaults: nil, in: ctx)
        let chapters = project.sortedChapters
        XCTAssertEqual(chapters[0].scriptText, "Mia walks in.\n\n\"Hi,\" she says.")
        XCTAssertNil(chapters[1].scriptText, "blank source text is not stored")
    }

    func testScriptSurvivesBackupRoundTrip() throws {
        let src = try makeContext()
        let project = StoryProject(name: "P")
        src.insert(project)
        let chapter = StoryChapter(title: "C", sortOrder: 0)
        src.insert(chapter)
        chapter.project = project
        chapter.scriptText = "Once upon a time."
        try src.save()

        let data = try JSONEncoder().encode(StoryProjectBackup(from: project))
        let decoded = try JSONDecoder().decode(StoryProjectBackup.self, from: data)
        let dst = try makeContext()
        decoded.insert(into: dst)
        try dst.save()

        let p = try XCTUnwrap(dst.fetch(FetchDescriptor<StoryProject>()).first)
        XCTAssertEqual(p.chapters.first?.scriptText, "Once upon a time.")
    }

    func testOldBackupWithoutScriptDecodes() throws {
        let src = try makeContext()
        let project = StoryProject(name: "Old")
        src.insert(project)
        let chapter = StoryChapter(title: "C", sortOrder: 0)
        src.insert(chapter)
        chapter.project = project
        chapter.scriptText = "to be stripped"

        let data = try JSONEncoder().encode(StoryProjectBackup(from: project))
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var chapters = try XCTUnwrap(obj["chapters"] as? [[String: Any]])
        for i in chapters.indices { chapters[i].removeValue(forKey: "scriptText") }
        obj["chapters"] = chapters
        let old = try JSONSerialization.data(withJSONObject: obj)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("scriptText"))

        let decoded = try JSONDecoder().decode(StoryProjectBackup.self, from: old)
        let dst = try makeContext()
        decoded.insert(into: dst)
        let p = try XCTUnwrap(dst.fetch(FetchDescriptor<StoryProject>()).first)
        XCTAssertEqual(p.chapters.count, 1)
        XCTAssertNil(p.chapters.first?.scriptText)
    }

    func testScriptChapterFollowsSelection() throws {
        let ctx = try makeContext()
        let project = StoryProject(name: "P")
        ctx.insert(project)
        let one = StoryChapter(title: "One", sortOrder: 0)
        let two = StoryChapter(title: "Two", sortOrder: 1)
        ctx.insert(one); ctx.insert(two)
        one.project = project; two.project = project
        let scene = StoryScene(title: "S", sceneDescription: "")
        ctx.insert(scene)
        scene.chapter = two

        let vm = StoryStudioViewModel()
        XCTAssertNil(vm.scriptChapter)
        vm.selectedProject = project
        XCTAssertEqual(vm.scriptChapter?.id, one.id, "falls back to the first chapter")
        vm.selectedChapter = one
        XCTAssertEqual(vm.scriptChapter?.id, one.id)
        vm.selectedScene = scene
        XCTAssertEqual(vm.scriptChapter?.id, two.id, "the selected scene's chapter wins")
    }
}
