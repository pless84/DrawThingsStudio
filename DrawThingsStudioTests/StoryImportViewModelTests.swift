import XCTest
import SwiftData
@testable import DrawThingsStudio

/// LLM whose calls suspend until released, then fail with a network error.
private final class GatedLLM: LLMProvider {
    private var gates: [CheckedContinuation<Void, Never>] = []
    var waiting: Int { gates.count }
    func releaseFirst() { if !gates.isEmpty { gates.removeFirst().resume() } }

    func generateText(prompt: String) async throws -> String {
        await withCheckedContinuation { gates.append($0) }
        throw URLError(.timedOut)
    }
    func generateText(prompt: String, model: String, options: LLMGenerationOptions) async throws -> String {
        try await generateText(prompt: prompt)
    }
    func generateTextStreaming(prompt: String, onToken: @escaping (String) -> Void) async throws -> String {
        try await generateText(prompt: prompt)
    }
    func listModels() async throws -> [LLMModel] { [] }
    func checkConnection() async -> Bool { true }
    func describeImage(_ imageData: Data, systemPrompt: String, userMessage: String, model: String) async throws -> String { "" }
    var providerName: String { "Gated" }
    var defaultModel: String = "gated"
}

@MainActor
final class StoryImportViewModelTests: XCTestCase {

    private func makeVM() -> (StoryImportViewModel, ImportDraft) {
        let mira = DraftCharacter(name: "Mira", promptFragment: "red hair")
        let tomas = DraftCharacter(name: "Tomas", promptFragment: "tall")
        let cafe = DraftSetting(name: "Cafe", promptFragment: "cozy cafe")
        let panel = DraftPanel(action: "Mira talks",
                               dialogue: [DraftDialogue(speaker: "mira", text: "Hi", kind: "speech"),
                                          DraftDialogue(speaker: "Tomas", text: "Yo", kind: "speech")],
                               narration: nil, characters: ["Mira", "Tomas"], setting: "cafe",
                               cameraAngle: nil, mood: nil, size: "full")
        let chapter = DraftChapter(title: "One", sourceText: "x", panels: [panel])
        let draft = ImportDraft(characters: [mira, tomas], settings: [cafe], chapters: [chapter])
        let vm = StoryImportViewModel(llmFactory: { fatalError("unused") })
        vm.phase = .review(draft)
        return (vm, draft)
    }

    func testRenameCharacterRewritesPanelReferences() {
        let (vm, d) = makeVM()
        vm.renameCharacter(id: d.characters[0].id, to: "  Captain Vex ")
        let out = vm.draft!
        XCTAssertEqual(out.characters[0].name, "Captain Vex")
        let panel = out.chapters[0].panels[0]
        XCTAssertEqual(panel.characters, ["Captain Vex", "Tomas"])
        XCTAssertEqual(panel.dialogue[0].speaker, "Captain Vex")
        XCTAssertEqual(panel.dialogue[1].speaker, "Tomas")
    }

    func testRenameSettingRewritesPanelSetting() {
        let (vm, d) = makeVM()
        vm.renameSetting(id: d.settings[0].id, to: "Night Cafe")
        XCTAssertEqual(vm.draft!.settings[0].name, "Night Cafe")
        XCTAssertEqual(vm.draft!.chapters[0].panels[0].setting, "Night Cafe")
    }

    func testDeleteCharacterRemovesFromPanels() {
        let (vm, d) = makeVM()
        vm.deleteCharacter(id: d.characters[0].id)
        let out = vm.draft!
        XCTAssertEqual(out.characters.map(\.name), ["Tomas"])
        XCTAssertEqual(out.chapters[0].panels[0].characters, ["Tomas"])
        XCTAssertEqual(out.chapters[0].panels[0].dialogue.count, 2)
    }

    // MARK: - Final-review fixes

    func testLoadTextFromFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let utf8 = dir.appendingPathComponent("story.md")
        try Data("# Chapter 1\nCafé – 夜".utf8).write(to: utf8)
        XCTAssertEqual(try StoryImportViewModel.loadText(from: utf8), "# Chapter 1\nCafé – 夜")

        // Not valid UTF-8 (UTF-16 with BOM) → falls back to encoding detection.
        let utf16 = dir.appendingPathComponent("lore.txt")
        try XCTUnwrap("Lore: Café".data(using: .utf16)).write(to: utf16)
        XCTAssertEqual(try StoryImportViewModel.loadText(from: utf16), "Lore: Café")

        XCTAssertThrowsError(try StoryImportViewModel.loadText(from: dir.appendingPathComponent("missing.txt")))
    }

    func testStaleCancelledRerunDoesNotClearNewRerun() async throws {
        let llm = GatedLLM()
        let one = DraftChapter(title: "One", sourceText: "a", panels: [])
        let two = DraftChapter(title: "Two", sourceText: "b", panels: [])
        let vm = StoryImportViewModel(llmFactory: { llm })
        vm.phase = .review(ImportDraft(characters: [], settings: [], chapters: [one, two]))

        vm.rerunChapter(id: one.id)
        try await waitFor { llm.waiting == 1 }
        vm.cancel()
        XCTAssertNil(vm.rerunningChapterID)

        vm.rerunChapter(id: two.id)
        try await waitFor { llm.waiting == 2 }
        XCTAssertEqual(vm.rerunningChapterID, two.id)

        llm.releaseFirst()                      // stale re-run of chapter one ends
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(vm.rerunningChapterID, two.id, "stale re-run must not clear the new one")
        XCTAssertTrue(vm.isBusy)
        XCTAssertNil(vm.rerunError)

        llm.releaseFirst()                      // current re-run fails
        try await waitFor { vm.rerunningChapterID == nil }
        XCTAssertNotNil(vm.rerunError)
        XCTAssertFalse(vm.isBusy)
    }

    func testMergeAndDeleteIgnoredWhileBusy() {
        let (vm, d) = makeVM()
        vm.rerunningChapterID = d.chapters[0].id
        vm.mergeCharacter(d.characters[1].id, into: d.characters[0].id)
        vm.deleteCharacter(id: d.characters[0].id)
        XCTAssertEqual(vm.draft, d)
        vm.rerunningChapterID = nil
        vm.deleteCharacter(id: d.characters[0].id)
        XCTAssertEqual(vm.draft?.characters.map(\.name), ["Tomas"])
    }

    func testSuccessfulRerunClearsChapterFailure() async throws {
        let failed = DraftChapter(title: "One", sourceText: "a", panels: [], failure: "boom")
        let fake = FakeLLMProvider(responses: ["{\"panels\":[{\"action\":\"A\"}]}"])
        let vm = StoryImportViewModel(llmFactory: { fake })
        vm.phase = .review(ImportDraft(characters: [], settings: [], chapters: [failed]))
        vm.rerunChapter(id: failed.id)
        try await waitFor { !vm.isBusy }
        XCTAssertEqual(vm.draft?.chapters[0].panels.map(\.action), ["A"])
        XCTAssertNil(vm.draft?.chapters[0].failure)
    }

    func testReviewEditsAreDetectedAfterAnImport() async throws {
        let fake = FakeLLMProvider(responses: [
            "{\"characters\":[{\"name\":\"Mia\",\"promptFragment\":\"red hair\"}]}",
            "{\"panels\":[{\"action\":\"A\"},{\"action\":\"B\"}]}"])
        let vm = StoryImportViewModel(llmFactory: { fake })
        vm.storyText = "Mia walks in."
        XCTAssertFalse(vm.hasReviewEdits, "nothing to lose before a review")
        vm.run()
        try await waitFor { vm.draft != nil }
        XCTAssertFalse(vm.hasReviewEdits)

        let d = vm.draft!
        vm.stageCharacterRename(id: d.characters[0].id, to: "Mira")
        XCTAssertTrue(vm.hasReviewEdits, "a staged rename counts")
        vm.startOver()
        XCTAssertFalse(vm.hasReviewEdits)

        vm.phase = .review(d)
        XCTAssertTrue(vm.hasReviewEdits, "a draft not produced by this import counts as edited")
    }

    func testDeletingAPanelCountsAsAReviewEdit() async throws {
        let fake = FakeLLMProvider(responses: ["{}", "{\"panels\":[{\"action\":\"A\"},{\"action\":\"B\"}]}"])
        let vm = StoryImportViewModel(llmFactory: { fake })
        vm.storyText = "Text."
        vm.run()
        try await waitFor { vm.draft != nil }
        let chapter = vm.draft!.chapters[0]
        vm.deletePanel(chapterID: chapter.id, panelID: chapter.panels[0].id)
        XCTAssertTrue(vm.hasReviewEdits)
    }

    func testRenamesIgnoredWhileBusy() {
        let (vm, d) = makeVM()
        vm.rerunningChapterID = d.chapters[0].id
        vm.renameCharacter(id: d.characters[0].id, to: "Other")
        vm.renameSetting(id: d.settings[0].id, to: "Other Place")
        XCTAssertEqual(vm.draft!.characters[0].name, "Mira")
        XCTAssertEqual(vm.draft!.settings[0].name, "Cafe")
    }

    func testCreateCommitsPendingRenames() throws {
        let container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(container)
        let (vm, d) = makeVM()
        // Typed into the name fields but not committed (field still focused when Create is clicked).
        vm.stageCharacterRename(id: d.characters[0].id, to: "Captain Vex")
        vm.stageSettingRename(id: d.settings[0].id, to: "Night Cafe")
        let project = try XCTUnwrap(vm.create(in: ctx))
        XCTAssertEqual(Set(project.characters.map(\.name)), ["Captain Vex", "Tomas"])
        XCTAssertEqual(project.settings.map(\.name), ["Night Cafe"])
    }

    private func waitFor(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out waiting"); return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    // MARK: - File loading hardening

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testLoadTextRejectsBOMlessUTF16() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("story.txt")
        try XCTUnwrap("Once upon a time".data(using: .utf16LittleEndian)).write(to: url)
        XCTAssertThrowsError(try StoryImportViewModel.loadText(from: url)) { error in
            XCTAssertTrue(error.localizedDescription.contains("plain text"), error.localizedDescription)
        }
    }

    func testLoadTextAcceptsUTF16WithBOM() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("story.txt")
        var data = Data([0xFF, 0xFE])
        data.append(try XCTUnwrap("Once upon a time – Café".data(using: .utf16LittleEndian)))
        try data.write(to: url)
        XCTAssertEqual(try StoryImportViewModel.loadText(from: url), "Once upon a time – Café")
    }

    func testSuccessfulLoadClearsPreviousFileError() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vm = StoryImportViewModel(llmFactory: { fatalError("unused") })

        vm.loadFile(from: dir.appendingPathComponent("missing.txt"), into: .story)
        XCTAssertNotNil(vm.fileError)
        XCTAssertEqual(vm.storyText, "")

        let lore = dir.appendingPathComponent("lore.md")
        try Data("Lore".utf8).write(to: lore)
        vm.loadFile(from: lore, into: .lorebook)
        XCTAssertNil(vm.fileError, "a successful load clears the earlier file error")
        XCTAssertEqual(vm.lorebookText, "Lore")

        vm.loadFile(from: dir.appendingPathComponent("missing.txt"), into: .lorebook)
        XCTAssertNotNil(vm.fileError)
        XCTAssertEqual(vm.lorebookText, "Lore", "a failed load keeps the field")
        let story = dir.appendingPathComponent("story.txt")
        try Data("Story".utf8).write(to: story)
        vm.loadFile(from: story, into: .story)
        XCTAssertNil(vm.fileError)
        XCTAssertEqual(vm.storyText, "Story")
        if case .input = vm.phase {} else { XCTFail("file errors do not change the phase") }
    }
}
