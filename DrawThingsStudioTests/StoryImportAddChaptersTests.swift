import XCTest
import SwiftData
@testable import DrawThingsStudio

/// "Add Chapters from Story…": importing a story into an existing project.
@MainActor
final class StoryImportAddChaptersTests: XCTestCase {

    private func makeContext() throws -> ModelContext {
        let config = ModelConfiguration(schema: AppSchema.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: AppSchema.schema, configurations: [config])
        return ModelContext(container)
    }

    /// A project with Sofie, the Lodge and one chapter with one scene. Inserted before relationships are set.
    private func makeExistingProject(in ctx: ModelContext) -> (StoryProject, StoryCharacter, StorySetting) {
        let project = StoryProject(name: "Aspen Grove", artStyle: "painterly")
        ctx.insert(project)
        let sofie = StoryCharacter(name: "Sofie Albrecht", promptFragment: "long blonde hair", sortOrder: 0)
        ctx.insert(sofie)
        sofie.project = project
        let lodge = StorySetting(name: "Lodge", promptFragment: "timber lodge", sortOrder: 0)
        ctx.insert(lodge)
        lodge.project = project
        let chapter = StoryChapter(title: "Arrival", sortOrder: 0)
        ctx.insert(chapter)
        chapter.project = project
        let scene = StoryScene(title: "Panel 1", actionDescription: "Sofie on the patio", sortOrder: 0)
        ctx.insert(scene)
        scene.chapter = chapter
        return (project, sofie, lodge)
    }

    // MARK: importStory with a known cast

    func testKnownCastIsShownToTheModelAndNotReturnedAsNew() async throws {
        // The model lists Sofie again (different case) and one new character / location.
        let cast = """
        {"characters":[{"name":"sofie albrecht","promptFragment":"other look"},
                       {"name":"Jack Holden","promptFragment":"salt-and-pepper hair"}],
         "settings":[{"name":"LODGE","promptFragment":"x"},{"name":"Silver Basin","promptFragment":"ski slope"}]}
        """
        let chapter = "{\"panels\":[{\"action\":\"They ski\",\"characters\":[\"Sofie Albrecht\",\"Jack Holden\"]}]}"
        let fake = FakeLLMProvider(responses: [cast, chapter])
        let known: StoryImporter.Cast = ([DraftCharacter(name: "Sofie Albrecht", promptFragment: "long blonde hair")],
                                         [DraftSetting(name: "Lodge", promptFragment: "timber lodge")])
        let draft = try await StoryImporter(llm: fake).importStory(
            "Sofie and Jack ski on Silver Basin.", lorebook: nil, artStyle: "painterly",
            known: known, firstChapterNumber: 2) { _, _ in }

        XCTAssertEqual(draft.characters.map(\.name), ["Jack Holden"])
        XCTAssertEqual(draft.settings.map(\.name), ["Silver Basin"])
        XCTAssertEqual(draft.chapters.map(\.title), ["Chapter 2"], "an untitled chapter is numbered after the existing ones")

        XCTAssertTrue(fake.prompts[0].contains("ALREADY LISTED"))
        XCTAssertTrue(fake.prompts[0].contains("Sofie Albrecht"))
        XCTAssertTrue(fake.prompts[0].contains("Lodge"))
        // The breakdown sees both the existing and the new cast.
        XCTAssertTrue(fake.prompts[1].contains("- Sofie Albrecht: long blonde hair"))
        XCTAssertTrue(fake.prompts[1].contains("- Jack Holden: salt-and-pepper hair"))
        XCTAssertTrue(fake.prompts[1].contains("- Lodge: timber lodge"))
    }

    // MARK: appendChapters

    func testAppendChaptersReusesTheCastAndAddsAfterExistingChapters() throws {
        let ctx = try makeContext()
        let (project, sofie, lodge) = makeExistingProject(in: ctx)
        let before = project.modifiedAt
        let panel = DraftPanel(action: "They ski", dialogue: [DraftDialogue(speaker: "Sofie", text: "Wait!", kind: "shout"),
                                                              DraftDialogue(speaker: "Jack Holden", text: "Lean in.", kind: "speech")],
                               narration: nil, characters: ["sofie albrecht", "Jack Holden"], setting: "lodge",
                               cameraAngle: nil, mood: nil, size: "half")
        let draft = ImportDraft(
            characters: [DraftCharacter(name: "SOFIE ALBRECHT", promptFragment: "must not replace"),
                         DraftCharacter(name: "Jack Holden", promptFragment: "salt-and-pepper hair")],
            settings: [DraftSetting(name: "Lodge", promptFragment: "must not replace"),
                       DraftSetting(name: "Silver Basin", promptFragment: "ski slope")],
            chapters: [DraftChapter(title: "Ski Day", sourceText: "src", panels: [panel])])

        draft.appendChapters(to: project, in: ctx)

        XCTAssertEqual(project.sortedChapters.map(\.title), ["Arrival", "Ski Day"])
        XCTAssertEqual(project.sortedChapters.map(\.sortOrder), [0, 1])
        XCTAssertEqual(project.sortedChapters[0].sortedScenes.map(\.actionDescription), ["Sofie on the patio"],
                       "existing chapters are untouched")

        let characters = project.characters.sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(characters.map(\.name), ["Sofie Albrecht", "Jack Holden"])
        XCTAssertEqual(characters.map(\.sortOrder), [0, 1])
        XCTAssertEqual(sofie.promptFragment, "long blonde hair", "an existing character is not overwritten")
        let jack = characters[1]

        let settings = project.settings.sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(settings.map(\.name), ["Lodge", "Silver Basin"])
        XCTAssertEqual(lodge.promptFragment, "timber lodge")

        let scene = try XCTUnwrap(project.sortedChapters[1].sortedScenes.first)
        XCTAssertEqual(scene.settingId, lodge.id)
        XCTAssertEqual(Set(scene.characterPresences.map(\.characterId)), [sofie.id, jack.id])
        XCTAssertEqual(scene.dialogueLines.map(\.speakerCharacterId), [sofie.id, jack.id])

        XCTAssertEqual(CharacterLibrary.libraryCharacters(in: ctx).map(\.name), ["Jack Holden"],
                       "only new characters go into Character Studio")
        XCTAssertGreaterThanOrEqual(project.modifiedAt, before)
    }

    // MARK: View model

    func testViewModelForATargetUsesTheProjectsArtStyleAndCast() throws {
        let ctx = try makeContext()
        let (project, _, _) = makeExistingProject(in: ctx)
        let vm = StoryImportViewModel(target: project, llmFactory: { FakeLLMProvider(responses: []) })
        XCTAssertTrue(vm.isAddingChapters)
        XCTAssertEqual(vm.artStyle, "painterly")
        let cast = StoryImportViewModel.cast(of: project)
        XCTAssertEqual(cast.characters.map(\.name), ["Sofie Albrecht"])
        XCTAssertEqual(cast.characters.first?.promptFragment, "long blonde hair")
        XCTAssertEqual(cast.settings.map(\.name), ["Lodge"])

        XCTAssertFalse(StoryImportViewModel(llmFactory: { FakeLLMProvider(responses: []) }).isAddingChapters)
    }

    func testAddChaptersAppendsTheReviewedDraft() async throws {
        let ctx = try makeContext()
        let (project, _, _) = makeExistingProject(in: ctx)
        let cast = "{\"characters\":[],\"settings\":[]}"
        let chapter = "{\"panels\":[{\"action\":\"Lift ride\"}]}"
        let vm = StoryImportViewModel(target: project, llmFactory: { FakeLLMProvider(responses: [cast, chapter]) })
        vm.storyText = "# Chapter 2: Ski Day\nThey ride the lift."
        vm.run()
        for _ in 0..<200 where vm.draft == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNotNil(vm.draft)

        let result = vm.addChapters(in: ctx)
        XCTAssertTrue(result === project)
        XCTAssertEqual(project.sortedChapters.map(\.title), ["Arrival", "Chapter 2: Ski Day"])
        XCTAssertEqual(project.sortedChapters[1].sortedScenes.map(\.actionDescription), ["Lift ride"])
    }
}
