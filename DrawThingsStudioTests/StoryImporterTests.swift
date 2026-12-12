import XCTest
import SwiftData
@testable import DrawThingsStudio

/// Scripted LLM: returns `responses` in order and records every prompt it received.
final class FakeLLMProvider: LLMProvider {
    var responses: [String]
    private(set) var prompts: [String] = []
    /// Options of each `generateText(prompt:model:options:)` call (nil for the plain overload).
    private(set) var options: [LLMGenerationOptions?] = []
    private(set) var models: [String?] = []

    init(responses: [String]) { self.responses = responses }

    func generateText(prompt: String) async throws -> String {
        respond(prompt, model: nil, options: nil)
    }

    func generateText(prompt: String, model: String, options: LLMGenerationOptions) async throws -> String {
        respond(prompt, model: model, options: options)
    }

    private func respond(_ prompt: String, model: String?, options: LLMGenerationOptions?) -> String {
        prompts.append(prompt)
        self.models.append(model)
        self.options.append(options)
        guard !responses.isEmpty else { return "" }
        return responses.removeFirst()
    }

    func generateTextStreaming(prompt: String, onToken: @escaping (String) -> Void) async throws -> String {
        try await generateText(prompt: prompt)
    }

    func listModels() async throws -> [LLMModel] { [] }
    func checkConnection() async -> Bool { true }
    func describeImage(_ imageData: Data, systemPrompt: String, userMessage: String, model: String) async throws -> String { "" }
    var providerName: String { "Fake" }
    var defaultModel: String = "fake"
}

final class StoryImporterTests: XCTestCase {

    private func makeContext() throws -> ModelContext {
        let config = ModelConfiguration(schema: AppSchema.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: AppSchema.schema, configurations: [config])
        return ModelContext(container)
    }

    private let castJSON = """
    {"characters":[{"name":"Mia Chen","promptFragment":"young woman, short black hair, red jacket"}],
     "settings":[{"name":"Cafe","promptFragment":"cozy cafe interior","lighting":"warm"}]}
    """

    // MARK: Chunking

    func testChunksOnChapterHeadings() {
        let text = """
        # Chapter 1
        Mia walked in.

        She sat down.

        Chapter 2: The Storm
        Rain fell hard.
        """
        let chunks = StoryChunker.chunks(text)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0].title, "Chapter 1")
        XCTAssertEqual(chunks[1].title, "Chapter 2: The Storm")
        XCTAssertTrue(chunks[0].text.contains("She sat down."))
        XCTAssertTrue(chunks[1].text.contains("Rain fell hard."))
        XCTAssertFalse(chunks[0].text.contains("Rain"))
    }

    func testMoreHeadingForms() {
        let text = "Chapter Three: The Storm\nRain.\n\nPART II\nMore rain.\n\nChapter 4 — Calm\nSun."
        let chunks = StoryChunker.chunks(text)
        XCTAssertEqual(chunks.map(\.title), ["Chapter Three: The Storm", "PART II", "Chapter 4 — Calm"])
        XCTAssertNil(StoryChunker.headingTitle("Chapter 1: " + String(repeating: "x", count: 80)))
    }

    func testProseStartingWithPartIsNotAHeading() {
        let chunks = StoryChunker.chunks("Part of me wanted to stay.\n\nShe left.")
        XCTAssertEqual(chunks.count, 1)
        XCTAssertNil(chunks[0].title)
        XCTAssertNil(StoryChunker.headingTitle("Chapter and verse, she said."))
    }

    func testChunksLongStoryOnParagraphs() {
        let paragraphs = (0..<20).map { i -> String in
            let prefix = "P\(i) "
            return prefix + String(repeating: "x", count: 1000 - prefix.count)
        }
        let text = paragraphs.joined(separator: "\n\n")
        let chunks = StoryChunker.chunks(text, maxChars: 6000)
        XCTAssertGreaterThan(chunks.count, 1)
        for c in chunks { XCTAssertLessThanOrEqual(c.text.count, 6000) }
        let rejoined = chunks.flatMap { $0.text.components(separatedBy: "\n\n") }
        XCTAssertEqual(rejoined, paragraphs)
    }

    // MARK: JSON

    func testParsesFencedJSON() throws {
        struct A: Decodable { let a: Int }
        let raw = "```json\n{\"a\":1,}\n```"
        XCTAssertEqual(try LLMJSON.decode(A.self, from: raw).a, 1)
        XCTAssertEqual(LLMJSON.extractObject("Sure! {\"b\":{\"c\":2}} hope that helps"), "{\"b\":{\"c\":2}}")
    }

    func testDraftDecodingToleratesMissingFields() throws {
        let raw = """
        {"title":"T","panels":[{"action":"Mia waves","size":"enormous","dialogue":[{"speaker":"Mia","text":"Hi","kind":"whisper"}]}]}
        """
        let ch = try LLMJSON.decode(DraftChapter.self, from: raw)
        XCTAssertEqual(ch.panels.count, 1)
        XCTAssertEqual(ch.panels[0].size, "half")
        XCTAssertEqual(ch.panels[0].dialogue[0].kind, "speech")
        XCTAssertEqual(ch.panels[0].characters, [])
        XCTAssertEqual(ch.sourceText, "")
    }

    func testDialogueAsStringsIsParsed() throws {
        let raw = """
        {"panels":[{"action":"a","dialogue":["Mia: hi there","Just narration",{"speaker":"Tom","text":"yo","kind":"shout"},42,{"speaker":"X"}]}]}
        """
        let ch = try LLMJSON.decode(DraftChapter.self, from: raw)
        let d = ch.panels[0].dialogue
        XCTAssertEqual(d, [
            DraftDialogue(speaker: "Mia", text: "hi there", kind: "speech"),
            DraftDialogue(speaker: "", text: "Just narration", kind: "speech"),
            DraftDialogue(speaker: "Tom", text: "yo", kind: "shout")
        ])
    }

    func testCharactersAsSingleStringIsParsed() throws {
        let raw = """
        {"panels":[{"action":"a","characters":"Mia"},{"action":"b","characters":["Mia",7,"Tom"]}]}
        """
        let ch = try LLMJSON.decode(DraftChapter.self, from: raw)
        XCTAssertEqual(ch.panels[0].characters, ["Mia"])
        XCTAssertEqual(ch.panels[1].characters, ["Mia", "Tom"])
    }

    func testEmptyPanelsTriggersRetry() async {
        let fake = FakeLLMProvider(responses: ["{\"title\":\"T\",\"panels\":[]}", "{\"title\":\"T\"}"])
        let importer = StoryImporter(llm: fake)
        do {
            _ = try await importer.breakdown(chapterTitle: nil, text: "x", characters: [], settings: [], artStyle: "")
            XCTFail("expected throw")
        } catch let error as StoryImportError {
            guard case .invalidJSON = error else { return XCTFail("wrong error \(error)") }
        } catch {
            XCTFail("wrong error type \(error)")
        }
        XCTAssertEqual(fake.prompts.count, 2)
        XCTAssertTrue(fake.prompts[1].contains("not valid JSON"))
    }

    func testRetriesOnceThenThrows() async {
        let fake = FakeLLMProvider(responses: ["garbage", "still garbage"])
        let importer = StoryImporter(llm: fake)
        do {
            _ = try await importer.castPass(story: "Once upon a time.", lorebook: nil)
            XCTFail("expected throw")
        } catch let error as StoryImportError {
            guard case .invalidJSON = error else { return XCTFail("wrong error \(error)") }
        } catch {
            XCTFail("wrong error type \(error)")
        }
        XCTAssertEqual(fake.prompts.count, 2)
        XCTAssertTrue(fake.prompts[1].contains("not valid JSON"))
    }

    func testCastPassPromptIncludesLorebookAndVisualOnlyRule() async throws {
        let fake = FakeLLMProvider(responses: [castJSON])
        let importer = StoryImporter(llm: fake)
        let cast = try await importer.castPass(story: "Mia sits in the cafe.", lorebook: "LOREBOOK-ENTRY")
        XCTAssertEqual(cast.characters.map(\.name), ["Mia Chen"])
        XCTAssertEqual(cast.settings.first?.lighting, "warm")
        XCTAssertEqual(fake.prompts.count, 1)
        let p = fake.prompts[0]
        XCTAssertTrue(p.contains("LOREBOOK-ENTRY"))
        XCTAssertTrue(p.contains("Mia sits in the cafe."))
        XCTAssertFalse(p.contains("ALREADY LISTED"))
        XCTAssertTrue(p.contains("JSON only"))
        XCTAssertTrue(p.lowercased().contains("visual"))
    }

    func testCastPassReadsTheWholeStoryAndMergesWindows() async throws {
        let later = """
        {"characters":[{"name":"mia chen","promptFragment":"dup"},{"name":"Rex Vale","promptFragment":"scar"}],
         "settings":[{"name":"Docks","promptFragment":"wet planks"}]}
        """
        let fake = FakeLLMProvider(responses: [castJSON, later])
        let importer = StoryImporter(llm: fake)
        let limit = StoryImportPrompts.castStoryLimit
        let story = String(repeating: "a", count: limit + 1_000) + "TAILMARKER"
        var done: [Int] = []
        let cast = try await importer.castPass(story: story, lorebook: "LORE") { done.append($0) }
        XCTAssertEqual(fake.prompts.count, 2)
        XCTAssertEqual(done, [1, 2])
        XCTAssertFalse(fake.prompts[0].contains("TAILMARKER"))
        XCTAssertTrue(fake.prompts[1].contains("TAILMARKER"))
        XCTAssertTrue(fake.prompts[1].contains("LORE"))
        XCTAssertTrue(fake.prompts[1].contains("ALREADY LISTED"))
        XCTAssertTrue(fake.prompts[1].contains("Characters: Mia Chen"))
        XCTAssertTrue(fake.prompts[1].contains("Locations: Cafe"))
        XCTAssertEqual(cast.characters.map(\.name), ["Mia Chen", "Rex Vale"])
        XCTAssertEqual(cast.characters[0].promptFragment, "young woman, short black hair, red jacket")
        XCTAssertEqual(cast.settings.map(\.name), ["Cafe", "Docks"])
    }

    func testCastWindowFailureKeepsTheOtherWindows() async throws {
        let limit = StoryImportPrompts.castStoryLimit
        let story = String(repeating: "a", count: limit + 10)
        let fake = FakeLLMProvider(responses: ["garbage", "garbage", castJSON])
        let cast = try await StoryImporter(llm: fake).castPass(story: story, lorebook: nil)
        XCTAssertEqual(fake.prompts.count, 3)
        XCTAssertEqual(cast.characters.map(\.name), ["Mia Chen"])
    }

    func testCastWindowsCoverTheStoryWithinTheLimit() {
        let limit = StoryImportPrompts.castStoryLimit
        let para = String(repeating: "word ", count: 900)            // 4,500 chars
        let giant = String(repeating: "g", count: limit * 2 + 5)
        let story = "# One\n\(para)\n\n\(para)\n\n# Two\n\(para)\n\n\(giant)\n\nEND"
        let windows = StoryImportPrompts.castWindows(story)
        XCTAssertTrue(windows.allSatisfy { $0.count <= limit })
        XCTAssertEqual(windows.joined().filter { $0 == "g" }.count, giant.count, "no text left out")
        XCTAssertEqual(windows.joined().components(separatedBy: "word").count - 1, 900 * 3)
        XCTAssertTrue(windows.joined().contains("Two"), "chapter headings are kept")
        XCTAssertTrue(windows.last!.hasSuffix("END"))
        XCTAssertEqual(StoryImportPrompts.castWindows("Short."), ["Short."])
    }

    func testMalformedPanelsAndCastEntriesAreSkipped() async throws {
        let chapterJSON = """
        {"title":"T","panels":[{"action":"A"}, null, "junk", 3, {"action":"B"}]}
        """
        let fake = FakeLLMProvider(responses: [chapterJSON])
        let chapter = try await StoryImporter(llm: fake)
            .breakdown(chapterTitle: nil, text: "x", characters: [], settings: [], artStyle: "")
        XCTAssertEqual(chapter.panels.map(\.action), ["A", "B"])
        XCTAssertEqual(fake.prompts.count, 1, "no retry needed")

        let castReply = """
        {"characters":["Mara", null, {"name":"Rex","promptFragment":"scar"}, 5, "  ", {"name":""}],
         "settings":["Docks", {"name":"Cafe"}, false]}
        """
        let cast = try await StoryImporter(llm: FakeLLMProvider(responses: [castReply]))
            .castPass(story: "s", lorebook: nil)
        XCTAssertEqual(cast.characters.map(\.name), ["Mara", "Rex"])
        XCTAssertEqual(cast.characters[1].promptFragment, "scar")
        XCTAssertEqual(cast.settings.map(\.name), ["Docks", "Cafe"])
    }

    func testFailureKeyInTheModelsReplyIsIgnored() async throws {
        let reply = "{\"failure\":\"none\",\"panels\":[{\"action\":\"A\"}]}"
        let draft = try await StoryImporter(llm: FakeLLMProvider(responses: [castJSON, reply]))
            .importStory("One chapter.", lorebook: nil, artStyle: "") { _, _ in }
        XCTAssertEqual(draft.chapters.map(\.failure), [nil])
        XCTAssertEqual(draft.chapters[0].panels.map(\.action), ["A"])
    }

    func testImporterAsksForLongRepliesWithTheProvidersModel() async throws {
        let fake = FakeLLMProvider(responses: [castJSON, "garbage", "{\"panels\":[{\"action\":\"A\"}]}"])
        fake.defaultModel = "my-model"
        _ = try await StoryImporter(llm: fake).importStory("One chapter.", lorebook: nil, artStyle: "") { _, _ in }
        XCTAssertEqual(fake.options.count, 3, "cast, breakdown and its retry")
        XCTAssertTrue(fake.options.allSatisfy { ($0?.maxTokens ?? 0) >= 4096 }, "replies must not be cut at 500 tokens")
        XCTAssertEqual(fake.models, ["my-model", "my-model", "my-model"])
    }

    func testCutOffReplySaysSoAndRetries() async throws {
        let cut = "{\"panels\":[{\"action\":\"A\",\"dialogue\":[{\"speaker\":\"M\"}]},{\"action\":\"B is wal"
        let fake = FakeLLMProvider(responses: [cut, "{\"panels\":[{\"action\":\"A\"}]}"])
        let chapter = try await StoryImporter(llm: fake)
            .breakdown(chapterTitle: nil, text: "x", characters: [], settings: [], artStyle: "")
        XCTAssertEqual(chapter.panels.map(\.action), ["A"])
        XCTAssertTrue(fake.prompts[1].contains("cut off"), "the retry tells the model its reply was cut off")

        XCTAssertThrowsError(try LLMJSON.decode(DraftChapter.self, from: cut)) { error in
            guard case StoryImportError.invalidJSON(let detail) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(detail, LLMJSON.cutOffMessage)
        }
        XCTAssertThrowsError(try LLMJSON.decode(DraftChapter.self, from: "{\"panels\": [1 2]}")) { error in
            guard case StoryImportError.invalidJSON(let detail) = error else { return XCTFail("\(error)") }
            XCTAssertNotEqual(detail, LLMJSON.cutOffMessage, "a complete but broken object is not 'cut off'")
        }
        XCTAssertEqual(LLMJSON.scanObject("no braces here")?.object, nil)
    }

    func testPanelsThatAreNotAnArrayRetry() async throws {
        let fake = FakeLLMProvider(responses: ["{\"panels\":{\"action\":\"A\"}}",
                                               "{\"panels\":[{\"action\":\"B\"}]}"])
        let chapter = try await StoryImporter(llm: fake)
            .breakdown(chapterTitle: nil, text: "x", characters: [], settings: [], artStyle: "")
        XCTAssertEqual(chapter.panels.map(\.action), ["B"])
        XCTAssertEqual(fake.prompts.count, 2)
    }

    // MARK: importStory

    func testImportStoryKeepsPanelOrderAcrossChunks() async throws {
        let ch1 = """
        {"title":"Arrival","panels":[{"action":"A1","size":"wide"},{"action":"A2"}]}
        """
        let ch2 = """
        ```json
        {"title":"Storm","panels":[{"action":"B1"},{"action":"B2"},{"action":"B3"}]}
        ```
        """
        let fake = FakeLLMProvider(responses: [castJSON, ch1, ch2])
        let importer = StoryImporter(llm: fake)
        let story = "# One\nMia arrives.\n\n# Two\nA storm."
        var progress: [(Int, Int)] = []
        let draft = try await importer.importStory(story, lorebook: nil, artStyle: "ink") { done, total in
            progress.append((done, total))
        }
        XCTAssertEqual(draft.characters.count, 1)
        XCTAssertEqual(draft.chapters.count, 2)
        XCTAssertEqual(draft.chapters[0].panels.map(\.action), ["A1", "A2"])
        XCTAssertEqual(draft.chapters[1].panels.map(\.action), ["B1", "B2", "B3"])
        XCTAssertTrue(draft.chapters[0].sourceText.contains("Mia arrives."))
        XCTAssertTrue(draft.chapters[1].sourceText.contains("A storm."))
        XCTAssertEqual(progress.map(\.0), [1, 2, 3])
        XCTAssertEqual(progress.map(\.1), [3, 3, 3])
        XCTAssertEqual(fake.prompts.count, 3)
        XCTAssertTrue(fake.prompts[1].contains("Mia Chen"))
    }

    func testFailedChapterIsKeptAndOthersSurvive() async throws {
        let ok1 = "{\"panels\":[{\"action\":\"A1\"}]}"
        let ok3 = "{\"panels\":[{\"action\":\"C1\"}]}"
        let fake = FakeLLMProvider(responses: [castJSON, ok1, "garbage", "garbage", ok3])
        let story = "# One\nFirst.\n\n# Two\nSecond.\n\n# Three\nThird."
        var progress: [Int] = []
        let draft = try await StoryImporter(llm: fake)
            .importStory(story, lorebook: nil, artStyle: "") { done, _ in progress.append(done) }
        XCTAssertEqual(draft.chapters.map(\.title), ["One", "Two", "Three"])
        XCTAssertEqual(draft.chapters.map { $0.panels.map(\.action) }, [["A1"], [], ["C1"]])
        XCTAssertNil(draft.chapters[0].failure)
        XCTAssertNotNil(draft.chapters[1].failure)
        XCTAssertNil(draft.chapters[2].failure)
        XCTAssertTrue(draft.chapters[1].sourceText.contains("Second."), "kept for re-running")
        XCTAssertEqual(progress, [1, 2, 3, 4])
    }

    func testFailedCastPartIsCountedAndProgressSpansAllWindows() async throws {
        let story = String(repeating: "a", count: StoryImportPrompts.castStoryLimit + 1_000)
        let fake = FakeLLMProvider(responses: [castJSON, "garbage", "garbage", "{\"panels\":[{\"action\":\"A\"}]}"])
        var progress: [(Int, Int)] = []
        let draft = try await StoryImporter(llm: fake)
            .importStory(story, lorebook: nil, artStyle: "") { progress.append(($0, $1)) }
        XCTAssertEqual(draft.failedCastParts, 1)
        XCTAssertEqual(draft.characters.map(\.name), ["Mia Chen"])
        XCTAssertEqual(progress.map(\.0), [1, 2, 3])
        XCTAssertEqual(progress.map(\.1), [3, 3, 3])

        let clean = try await StoryImporter(llm: FakeLLMProvider(responses: [castJSON, "{\"panels\":[{\"action\":\"A\"}]}"]))
            .importStory("Short.", lorebook: nil, artStyle: "") { _, _ in }
        XCTAssertEqual(clean.failedCastParts, 0)
    }

    func testDraftRoundTripKeepsFailures() throws {
        var draft = ImportDraft(characters: [], settings: [],
                                chapters: [DraftChapter(title: "T", sourceText: "s", panels: [], failure: "boom")])
        draft.failedCastParts = 2
        let decoded = try JSONDecoder().decode(ImportDraft.self, from: JSONEncoder().encode(draft))
        XCTAssertEqual(decoded.chapters.first?.failure, "boom")
        XCTAssertEqual(decoded.failedCastParts, 2)
    }

    func testUntitledChapterGetsANumberedTitle() async throws {
        let fake = FakeLLMProvider(responses: [castJSON, "{\"panels\":[{\"action\":\"A\"}]}", "x", "x"])
        let draft = try await StoryImporter(llm: fake)
            .importStory("Intro text.\n\n# Two\nSecond.", lorebook: nil, artStyle: "") { _, _ in }
        XCTAssertEqual(draft.chapters.map(\.title), ["Chapter 1", "Two"])
        XCTAssertNotNil(draft.chapters[1].failure)
    }

    func testImportThrowsWhenEveryChapterFails() async {
        let fake = FakeLLMProvider(responses: [castJSON, "garbage", "garbage"])
        do {
            _ = try await StoryImporter(llm: fake).importStory("Just one chapter.", lorebook: nil, artStyle: "") { _, _ in }
            XCTFail("expected throw")
        } catch let error as StoryImportError {
            guard case .invalidJSON = error else { return XCTFail("wrong error \(error)") }
        } catch {
            XCTFail("wrong error type \(error)")
        }
    }

    func testEmptyStoryThrows() async {
        let fake = FakeLLMProvider(responses: [])
        let importer = StoryImporter(llm: fake)
        do {
            _ = try await importer.importStory("  \n\n ", lorebook: nil, artStyle: "") { _, _ in }
            XCTFail("expected throw")
        } catch let error as StoryImportError {
            guard case .emptyStory = error else { return XCTFail("wrong error \(error)") }
        } catch {
            XCTFail("wrong error type \(error)")
        }
        XCTAssertEqual(fake.prompts.count, 0)
    }

    // MARK: makeProject

    private func draft(dialogue: [DraftDialogue], sizes: [String] = ["wide"]) -> ImportDraft {
        let panels = sizes.enumerated().map { i, s in
            DraftPanel(action: "act\(i)", dialogue: i == 0 ? dialogue : [], narration: i == 0 ? "Meanwhile" : nil,
                       characters: ["mia"], setting: "cafe", cameraAngle: "close-up", mood: "tense", size: s)
        }
        return ImportDraft(
            characters: [DraftCharacter(name: "Mia Chen", promptFragment: "short black hair"),
                         DraftCharacter(name: "mia chen", promptFragment: "duplicate")],
            settings: [DraftSetting(name: "Cafe", promptFragment: "cozy cafe")],
            chapters: [DraftChapter(title: "One", sourceText: "src", panels: panels)])
    }

    func testSpeakerMatchingIsLenient() throws {
        let ctx = try makeContext()
        let d = draft(dialogue: [
            DraftDialogue(speaker: "mia", text: "one", kind: "speech"),
            DraftDialogue(speaker: "Mia", text: "two", kind: "thought"),
            DraftDialogue(speaker: "Stranger", text: "three", kind: "shout")
        ])
        let project = d.makeProject(name: "P", artStyle: "ink", defaults: nil, in: ctx)
        XCTAssertEqual(project.characters.count, 1, "duplicate names keep the first")
        let mia = try XCTUnwrap(project.characters.first)
        let scene = try XCTUnwrap(project.sortedChapters.first?.sortedScenes.first)
        let lines = scene.dialogueLines
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0].speakerCharacterId, mia.id)
        XCTAssertEqual(lines[1].speakerCharacterId, mia.id)
        XCTAssertEqual(lines[1].kind, .thought)
        XCTAssertNil(lines[2].speakerCharacterId)
        XCTAssertEqual(lines[2].speakerName, "Stranger")
        XCTAssertEqual(lines[2].kind, .shout)
    }

    func testMakeProjectPutsNewCharactersIntoCharacterStudio() throws {
        let ctx = try makeContext()
        let project = draft(dialogue: []).makeProject(name: "P", artStyle: "", defaults: nil, in: ctx)
        let mia = try XCTUnwrap(project.characters.first)
        let library = CharacterLibrary.libraryCharacters(in: ctx)
        XCTAssertEqual(library.count, 1)
        let copy = try XCTUnwrap(library.first)
        XCTAssertEqual(copy.name, "Mia Chen")
        XCTAssertEqual(copy.promptFragment, "short black hair")
        XCTAssertNil(copy.project)
        XCTAssertEqual(mia.libraryCharacterId, copy.id)
        XCTAssertEqual(project.characters.count, 1, "the Character Studio copy isn't part of the story")
    }

    func testMakeProjectLinksCharactersAlreadyInCharacterStudio() throws {
        let ctx = try makeContext()
        let existing = CharacterLibrary.newLibraryCharacter(name: "MIA CHEN ", in: ctx)
        existing.promptFragment = "library look"
        let project = draft(dialogue: []).makeProject(name: "P", artStyle: "", defaults: nil, in: ctx)
        let mia = try XCTUnwrap(project.characters.first)
        let library = CharacterLibrary.libraryCharacters(in: ctx)
        XCTAssertEqual(library.map(\.id), [existing.id], "no duplicate in Character Studio")
        XCTAssertEqual(mia.libraryCharacterId, existing.id)
        XCTAssertEqual(existing.promptFragment, "library look", "the Character Studio character is unchanged")
        XCTAssertEqual(mia.promptFragment, "short black hair", "the story keeps the imported description")
    }

    func testFullNameMismatchDoesNotUseFirstWordFallback() throws {
        let ctx = try makeContext()
        let d = draft(dialogue: [
            DraftDialogue(speaker: "Mia Rodriguez", text: "one", kind: "speech"),
            DraftDialogue(speaker: "mia", text: "two", kind: "speech")
        ])
        let project = d.makeProject(name: "P", artStyle: "", defaults: nil, in: ctx)
        let mia = try XCTUnwrap(project.characters.first)
        let lines = try XCTUnwrap(project.sortedChapters.first?.sortedScenes.first).dialogueLines
        XCTAssertNil(lines[0].speakerCharacterId)
        XCTAssertEqual(lines[0].speakerName, "Mia Rodriguez")
        XCTAssertEqual(lines[1].speakerCharacterId, mia.id)
    }

    func testMakeProjectBuildsScenes() throws {
        let ctx = try makeContext()
        let d = draft(dialogue: [], sizes: ["wide", "gigantic", "quarter"])
        let defaults = StoryProject(name: "D", outputWidth: 832, outputHeight: 1216, baseModelName: "flux.ckpt",
                                    baseSampler: "Euler A", baseSteps: 20, baseGuidanceScale: 3.5, baseShift: 1.5,
                                    baseNegativePrompt: "blurry")
        let project = d.makeProject(name: "Comic", artStyle: "noir ink", defaults: defaults, in: ctx)
        XCTAssertEqual(project.name, "Comic")
        XCTAssertEqual(project.artStyle, "noir ink")
        XCTAssertEqual(project.baseModelName, "flux.ckpt")
        XCTAssertEqual(project.baseSampler, "Euler A")
        XCTAssertEqual(project.baseSteps, 20)
        XCTAssertEqual(project.baseGuidanceScale, 3.5)
        XCTAssertEqual(project.baseShift, 1.5)
        XCTAssertEqual(project.outputWidth, 832)
        XCTAssertEqual(project.outputHeight, 1216)
        let neg = try XCTUnwrap(project.baseNegativePrompt)
        XCTAssertTrue(neg.contains("speech bubble"))
        XCTAssertTrue(neg.hasPrefix("blurry"))

        XCTAssertEqual(project.settings.count, 1)
        XCTAssertEqual(project.sortedChapters.count, 1)
        let chapter = project.sortedChapters[0]
        XCTAssertEqual(chapter.title, "One")
        let scenes = chapter.sortedScenes
        XCTAssertEqual(scenes.count, 3)
        XCTAssertEqual(scenes.map(\.title), ["Panel 1", "Panel 2", "Panel 3"])
        XCTAssertEqual(scenes.map(\.panelSizeHint), ["wide", "half", "quarter"])
        XCTAssertEqual(scenes[0].actionDescription, "act0")
        XCTAssertEqual(scenes[0].narratorText, "Meanwhile")
        XCTAssertEqual(scenes[0].cameraAngle, "close-up")
        XCTAssertEqual(scenes[0].mood, "tense")
        XCTAssertEqual(scenes[0].settingId, project.settings[0].id)
        XCTAssertEqual(scenes[0].characterPresences.map(\.characterId), [project.characters[0].id])
    }

    func testMakeProjectWithoutDefaultsUsesComicNegative() throws {
        let ctx = try makeContext()
        let project = draft(dialogue: []).makeProject(name: "P", artStyle: "a", defaults: nil, in: ctx)
        XCTAssertEqual(project.baseNegativePrompt, "text, speech bubble, watermark, letters")
    }
}
