import XCTest
import SwiftData
import AppKit
@testable import DrawThingsStudio

/// Fake provider: records requests; optionally waits for the test to release it; then returns
/// an image or throws `failure`.
private final class ReferenceProvider: DrawThingsProvider {
    var transport: DrawThingsTransport { .http }
    var connected = true
    var gated = false
    var failure: Error?
    var prompts: [String] = []
    var configs: [DrawThingsGenerationConfig] = []
    private var gates: [CheckedContinuation<Void, Never>] = []
    var waiting: Int { gates.count }

    func checkConnection() async -> Bool { connected }
    func generateImage(
        prompt: String, sourceImage: NSImage?, mask: NSImage?,
        config: DrawThingsGenerationConfig,
        onProgress: ((GenerationProgress) -> Void)?
    ) async throws -> [NSImage] {
        prompts.append(prompt)
        configs.append(config)
        if gated { await withCheckedContinuation { gates.append($0) } }
        if let failure { throw failure }
        let image = NSImage(size: NSSize(width: 4, height: 6))
        image.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 4, height: 6).fill(); image.unlockFocus()
        return [image]
    }
    func release() { if !gates.isEmpty { gates.removeFirst().resume() } }
    func fetchModels() async throws -> [DrawThingsModel] { [] }
    func fetchLoRAs() async throws -> [DrawThingsLoRA] { [] }
}

@MainActor
private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline { XCTFail("timed out waiting"); return }
        try await Task.sleep(nanoseconds: 5_000_000)
    }
}

final class CharacterReferenceTests: XCTestCase {

    // MARK: - Request

    private func makeCharacter() -> (StoryCharacter, StoryProject) {
        let project = StoryProject(name: "P", artStyle: "Illustrated comic", baseModelName: "model.ckpt")
        project.baseNegativePrompt = "blurry"
        project.outputWidth = 1024
        project.outputHeight = 1024
        let character = StoryCharacter(name: "Mia", promptFragment: "young woman, curly brown hair",
                                       negativePromptFragment: "glasses",
                                       physicalDescription: "freckles", clothingDefault: "blue sweater",
                                       age: "30s", species: "human",
                                       loraFilename: "mia.safetensors", loraWeight: 0.6, preferredSeed: 42)
        return (character, project)
    }

    func testPromptPutsArtStyleAndFramingBeforeTheCharacter() {
        let (character, project) = makeCharacter()
        XCTAssertEqual(
            CharacterReference.prompt(for: character, project: project),
            "Illustrated comic, \(CharacterReference.framing), young woman, curly brown hair, freckles, 30s, human, blue sweater"
        )
    }

    func testPromptSkipsEmptyParts() {
        let project = StoryProject(name: "P")
        let character = StoryCharacter(name: "X", promptFragment: "  ", physicalDescription: "")
        XCTAssertEqual(CharacterReference.prompt(for: character, project: project), CharacterReference.framing)
    }

    func testNegativePromptCombinesProjectAndCharacter() {
        let (character, project) = makeCharacter()
        XCTAssertEqual(CharacterReference.negativePrompt(for: character, project: project),
                       "\(CharacterReference.negativeFraming), blurry, glasses")
        XCTAssertEqual(CharacterReference.negativePrompt(for: StoryCharacter(name: "X"), project: StoryProject(name: "P")),
                       CharacterReference.negativeFraming)
    }

    func testDimensionsAreLandscapeThreeByTwoNearTheProjectArea() {
        let (_, project) = makeCharacter()
        let size = CharacterReference.dimensions(for: project)
        XCTAssertEqual(size.width, 1280)
        XCTAssertEqual(size.height, 832)
        project.outputWidth = 512; project.outputHeight = 512
        let small = CharacterReference.dimensions(for: project)
        XCTAssertEqual(small.width, 640)
        XCTAssertEqual(small.height, 448)
        XCTAssertEqual(small.height % 64, 0)
    }

    func testConfigUsesProjectSettingsAndCharacterLoRAAndSeed() {
        let (character, project) = makeCharacter()
        project.baseSteps = 20
        project.baseSampler = "Euler A"
        project.baseRefinerModel = "refiner.ckpt"
        project.baseRefinerStart = 0.8
        let config = CharacterReference.config(for: character, project: project)
        XCTAssertEqual(config.model, "model.ckpt")
        XCTAssertEqual(config.steps, 20)
        XCTAssertEqual(config.sampler, "Euler A")
        XCTAssertEqual(config.seed, 42)
        XCTAssertEqual(config.loras.map(\.file), ["mia.safetensors"])
        XCTAssertEqual(config.loras.first?.weight, 0.6)
        XCTAssertEqual(config.negativePrompt, "\(CharacterReference.negativeFraming), blurry, glasses")
        XCTAssertEqual(config.refinerModel, "refiner.ckpt")
        XCTAssertEqual(config.refinerStart, 0.8, accuracy: 0.001)
        XCTAssertEqual(config.strength, 1.0)
        XCTAssertEqual(config.batchCount, 1)
        XCTAssertEqual(config.batchSize, 1)
        XCTAssertEqual(config.width, 1280)
        XCTAssertEqual(config.height, 832)
    }

    func testConfigWithoutSeedOrLoRAIsRandomAndPlain() {
        let project = StoryProject(name: "P", baseModelName: "m")
        let config = CharacterReference.config(for: StoryCharacter(name: "X"), project: project)
        XCTAssertEqual(config.seed, -1)
        XCTAssertTrue(config.loras.isEmpty)
        XCTAssertEqual(config.refinerModel, "")
    }

    // MARK: - View model

    @MainActor
    private func makeStudio(model: String = "model.ckpt")
        throws -> (StoryStudioViewModel, StoryCharacter, ReferenceProvider, ModelContainer) {
        let container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(container)
        let project = StoryProject(name: "P", artStyle: "Ink", baseModelName: model); ctx.insert(project)
        let character = StoryCharacter(name: "Mia", promptFragment: "curly hair"); ctx.insert(character)
        character.project = project
        let vm = StoryStudioViewModel()
        vm.setModelContext(ctx)
        vm.localModelFilenames = { ["model.ckpt"] }
        let provider = ReferenceProvider()
        vm.client = provider
        vm.selectedProject = project
        return (vm, character, provider, container)
    }

    @MainActor
    func testGenerateStoresPNGAsReferenceImage() async throws {
        let (vm, character, provider, container) = try makeStudio()
        _ = container
        character.primaryReferenceImageData = Data([1, 2, 3])

        vm.generateReferenceImage(for: character)
        XCTAssertTrue(vm.isGeneratingReference)
        XCTAssertEqual(vm.referenceSubjectID, character.id)
        XCTAssertEqual(vm.referenceSubjectName, "Mia")
        try await waitUntil { !vm.isGeneratingReference }

        XCTAssertEqual(provider.prompts, ["Ink, \(CharacterReference.framing), curly hair"])
        XCTAssertNil(vm.referenceSubjectName)
        let data = try XCTUnwrap(character.primaryReferenceImageData)
        XCTAssertEqual(Array(data.prefix(4)), [0x89, 0x50, 0x4E, 0x47], "stored as PNG")
        XCTAssertNotNil(NSImage(data: data))
        XCTAssertNil(vm.referenceError)
    }

    @MainActor
    func testFailureKeepsOldImageAndReportsErrorInTheOpenEditor() async throws {
        let (vm, character, provider, container) = try makeStudio()
        _ = container
        character.primaryReferenceImageData = Data([1, 2, 3])
        provider.failure = DrawThingsError.requestFailed(500, "boom")
        vm.editingCharacter = character
        vm.showingCharacterEditor = true

        vm.generateReferenceImage(for: character)
        try await waitUntil { !vm.isGeneratingReference }

        XCTAssertEqual(character.primaryReferenceImageData, Data([1, 2, 3]))
        XCTAssertEqual(vm.referenceError, .init(subjectID: character.id,
                                                message: DrawThingsError.requestFailed(500, "boom").localizedDescription))
        XCTAssertNil(vm.errorMessage, "the error is shown in the editor, not behind it")
    }

    @MainActor
    func testFailureAfterTheEditorClosedIsReportedInTheMainView() async throws {
        let (vm, character, provider, container) = try makeStudio()
        _ = container
        provider.failure = DrawThingsError.requestFailed(500, "boom")
        provider.gated = true
        vm.editingCharacter = character
        vm.showingCharacterEditor = true

        vm.generateReferenceImage(for: character)
        try await waitUntil { provider.waiting == 1 }
        vm.showingCharacterEditor = false              // user clicks Done while it runs
        provider.release()
        try await waitUntil { !vm.isGeneratingReference }

        let message = DrawThingsError.requestFailed(500, "boom").localizedDescription
        XCTAssertEqual(vm.errorMessage, "Reference image for Mia failed: \(message)")
        XCTAssertEqual(vm.referenceError, .init(subjectID: character.id, message: message),
                       "kept for when Mia's editor opens again")
    }

    @MainActor
    func testFailureWhileAnotherCharactersEditorIsOpenStaysWithItsCharacter() async throws {
        let (vm, character, provider, container) = try makeStudio()
        _ = container
        let ctx = try XCTUnwrap(character.modelContext)
        let tom = StoryCharacter(name: "Tom"); ctx.insert(tom)
        tom.project = character.project
        provider.failure = DrawThingsError.requestFailed(500, "boom")
        provider.gated = true

        vm.generateReferenceImage(for: character)
        try await waitUntil { provider.waiting == 1 }
        vm.editingCharacter = tom
        vm.showingCharacterEditor = true
        provider.release()
        try await waitUntil { !vm.isGeneratingReference }

        XCTAssertEqual(vm.referenceError?.subjectID, character.id)
        XCTAssertNotEqual(vm.referenceError?.subjectID, tom.id)
        XCTAssertNotNil(vm.errorMessage, "Mia's editor isn't open, so the main view reports it")
    }

    @MainActor
    func testNextRunClearsTheCharactersError() async throws {
        let (vm, character, provider, container) = try makeStudio()
        _ = container
        provider.failure = DrawThingsError.requestFailed(500, "boom")
        vm.generateReferenceImage(for: character)
        try await waitUntil { !vm.isGeneratingReference }
        XCTAssertNotNil(vm.referenceError)

        provider.failure = nil
        vm.generateReferenceImage(for: character)
        XCTAssertNil(vm.referenceError)
        try await waitUntil { !vm.isGeneratingReference }
        XCTAssertNil(vm.referenceError)
    }

    @MainActor
    func testUnverifiableModelWarningGoesToTheCharactersEditor() async throws {
        let (vm, character, _, container) = try makeStudio()
        _ = container
        vm.localModelFilenames = { [] }               // local model list unknown
        var reloads = 0
        vm.reloadLocalModels = { reloads += 1 }

        vm.generateReferenceImage(for: character)
        XCTAssertEqual(vm.referenceWarning?.subjectID, character.id)
        XCTAssertEqual(vm.referenceWarning?.message, vm.modelWarning)
        XCTAssertNotNil(vm.referenceWarning)
        XCTAssertEqual(reloads, 1)
        try await waitUntil { !vm.isGeneratingReference }

        let project = try XCTUnwrap(character.project)
        project.baseModelName = ""
        vm.generateReferenceImage(for: character)     // stops early: no model
        XCTAssertNil(vm.referenceWarning, "an old warning doesn't outlive the next attempt")
        project.baseModelName = "model.ckpt"

        vm.localModelFilenames = { ["model.ckpt"] }
        vm.generateReferenceImage(for: character)
        XCTAssertNil(vm.referenceWarning, "a checked model clears the warning")
        try await waitUntil { !vm.isGeneratingReference }
    }

    @MainActor
    func testUnreachableDrawThingsReportsError() async throws {
        let (vm, character, provider, container) = try makeStudio()
        _ = container
        provider.connected = false

        vm.generateReferenceImage(for: character)
        try await waitUntil { !vm.isGeneratingReference }

        XCTAssertTrue(provider.prompts.isEmpty)
        XCTAssertEqual(vm.referenceError?.message, DrawThingsError.connectionFailed("Draw Things is not reachable").localizedDescription)
    }

    @MainActor
    func testMissingModelIsReportedWithoutARequest() throws {
        let (vm, character, provider, container) = try makeStudio(model: "")
        _ = container
        vm.generateReferenceImage(for: character)
        XCTAssertFalse(vm.isGeneratingReference)
        XCTAssertEqual(vm.referenceError, .init(subjectID: character.id, message: "Please set a model in project settings"))
        XCTAssertTrue(provider.prompts.isEmpty)
    }

    @MainActor
    func testUninstalledModelIsReportedInTheEditor() throws {
        let (vm, character, provider, container) = try makeStudio(model: "missing.ckpt")
        _ = container
        vm.generateReferenceImage(for: character)
        XCTAssertFalse(vm.isGeneratingReference)
        XCTAssertTrue(vm.referenceError?.message.contains("(Project settings)") ?? false, vm.referenceError?.message ?? "nil")
        XCTAssertNil(vm.errorMessage)
        XCTAssertTrue(provider.prompts.isEmpty)
    }

    @MainActor
    func testCancelKeepsOldImageAndIgnoresLateResult() async throws {
        let (vm, character, provider, container) = try makeStudio()
        _ = container
        character.primaryReferenceImageData = Data([1, 2, 3])
        provider.gated = true

        vm.generateReferenceImage(for: character)
        try await waitUntil { provider.waiting == 1 }
        vm.cancelReferenceGeneration()
        XCTAssertFalse(vm.isGeneratingReference)

        provider.release()                       // the client ignores cancellation and returns an image
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(character.primaryReferenceImageData, Data([1, 2, 3]))
        XCTAssertNil(vm.referenceError, "a cancel is not an error")
    }

    @MainActor
    func testStaleRunDoesNotEndANewRun() async throws {
        let (vm, character, provider, container) = try makeStudio()
        _ = container
        provider.gated = true

        vm.generateReferenceImage(for: character)       // run A
        try await waitUntil { provider.waiting == 1 }
        vm.cancelReferenceGeneration()
        vm.generateReferenceImage(for: character)       // run B
        try await waitUntil { provider.waiting == 2 }

        provider.release()                               // stale run A returns
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(vm.isGeneratingReference, "stale run must not end run B")

        provider.release()
        try await waitUntil { !vm.isGeneratingReference }
        XCTAssertNotNil(character.primaryReferenceImageData)
    }

    @MainActor
    func testReferenceAndSceneGenerationDoNotOverlap() async throws {
        let (vm, character, provider, container) = try makeStudio()
        _ = container
        let ctx = try XCTUnwrap(character.modelContext)
        let project = try XCTUnwrap(character.project)
        let chapter = StoryChapter(title: "C", sortOrder: 0); ctx.insert(chapter)
        chapter.project = project
        let scene = StoryScene(title: "S", sortOrder: 0); ctx.insert(scene)
        scene.chapter = chapter
        vm.selectedChapter = chapter
        vm.selectedScene = scene
        provider.gated = true

        vm.generateReferenceImage(for: character)
        try await waitUntil { provider.waiting == 1 }
        vm.generateScene()
        XCTAssertFalse(vm.isGenerating, "no scene generation while the reference image runs")
        vm.generateChapter(chapter)
        XCTAssertFalse(vm.isGenerating)
        XCTAssertEqual(provider.prompts.count, 1)

        vm.cancelReferenceGeneration()
        provider.release()
        try await Task.sleep(nanoseconds: 50_000_000)

        provider.failure = DrawThingsError.requestFailed(500, "fake")
        provider.gated = true
        vm.generateScene()
        XCTAssertTrue(vm.isGenerating)
        try await waitUntil { provider.waiting == 1 }
        vm.generateReferenceImage(for: character)
        XCTAssertFalse(vm.isGeneratingReference, "no reference image while a scene generates")
        provider.release()
        try await waitUntil { !vm.isGenerating }
    }

    @MainActor
    func testDeletedCharacterGetsNoImageAndRunEnds() async throws {
        let (vm, character, provider, container) = try makeStudio()
        _ = container
        let ctx = try XCTUnwrap(character.modelContext)
        provider.gated = true

        vm.generateReferenceImage(for: character)
        try await waitUntil { provider.waiting == 1 }
        ctx.delete(character)
        provider.release()
        try await waitUntil { !vm.isGeneratingReference }
        XCTAssertNil(vm.referenceError)
    }

    @MainActor
    func testDeletingTheProjectCancelsItsCharactersReference() async throws {
        let (vm, character, provider, container) = try makeStudio()
        _ = container
        let ctx = try XCTUnwrap(character.modelContext)
        let project = try XCTUnwrap(character.project)
        let other = StoryProject(name: "Other"); ctx.insert(other)
        provider.gated = true

        vm.generateReferenceImage(for: character)
        try await waitUntil { provider.waiting == 1 }
        vm.deleteProject(other)
        XCTAssertTrue(vm.isGeneratingReference, "deleting another project keeps the run")

        vm.deleteProject(project)
        XCTAssertFalse(vm.isGeneratingReference)
        provider.release()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(vm.referenceError)
        XCTAssertNil(vm.errorMessage)
    }
}

/// A setting's reference image: an empty view of the location in the project's style, generated
/// through the same one-at-a-time reference machinery as character sheets.
final class SettingReferenceTests: XCTestCase {

    func testPromptIsStyleFramingThenSettingDetails() {
        let project = StoryProject(name: "P", artStyle: "Painterly", baseModelName: "m")
        let setting = StorySetting(name: "Lodge", promptFragment: "stone fireplace, timber ceiling",
                                   timeOfDay: "Evening", weather: " ", lighting: "amber lamplight")
        XCTAssertEqual(SettingReference.prompt(for: setting, project: project),
                       "Painterly, \(SettingReference.framing), stone fireplace, timber ceiling, Evening, amber lamplight")
    }

    func testNegativeKeepsPeopleOutBeforeProjectAndSettingNegatives() {
        let project = StoryProject(name: "P", baseModelName: "m", baseNegativePrompt: "watermark")
        let setting = StorySetting(name: "Lodge", negativePromptFragment: "modern furniture")
        XCTAssertEqual(SettingReference.negativePrompt(for: setting, project: project),
                       "\(SettingReference.negativeFraming), watermark, modern furniture")
    }

    func testConfigIsLandscapeProjectModelWithoutLoRAs() {
        let project = StoryProject(name: "P", baseModelName: "flux.ckpt")
        let config = SettingReference.config(for: StorySetting(name: "Lodge"), project: project)
        XCTAssertEqual(config.model, "flux.ckpt")
        XCTAssertGreaterThan(config.width, config.height)
        XCTAssertEqual(config.width % 64, 0)
        XCTAssertTrue(config.loras.isEmpty)
        XCTAssertEqual(config.seed, -1)
        XCTAssertEqual(config.batchCount, 1)
    }

    @MainActor
    private func makeStudio() throws -> (StoryStudioViewModel, StorySetting, StoryCharacter, ReferenceProvider, ModelContainer) {
        let container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(container)
        let project = StoryProject(name: "P", artStyle: "Ink", baseModelName: "model.ckpt"); ctx.insert(project)
        let setting = StorySetting(name: "Lodge", promptFragment: "great room"); ctx.insert(setting)
        setting.project = project
        let character = StoryCharacter(name: "Mia"); ctx.insert(character)
        character.project = project
        let vm = StoryStudioViewModel()
        vm.setModelContext(ctx)
        vm.localModelFilenames = { ["model.ckpt"] }
        let provider = ReferenceProvider()
        vm.client = provider
        vm.selectedProject = project
        return (vm, setting, character, provider, container)
    }

    @MainActor
    func testGenerateStoresPNGAsSettingReference() async throws {
        let (vm, setting, _, provider, container) = try makeStudio()
        _ = container
        vm.generateReferenceImage(for: setting)
        XCTAssertEqual(vm.referenceSubjectID, setting.id)
        XCTAssertEqual(vm.referenceSubjectName, "Lodge")
        try await waitUntil { !vm.isGeneratingReference }

        XCTAssertEqual(provider.prompts, ["Ink, \(SettingReference.framing), great room"])
        let data = try XCTUnwrap(setting.referenceImageData)
        XCTAssertEqual(Array(data.prefix(4)), [0x89, 0x50, 0x4E, 0x47], "stored as PNG")
        XCTAssertNil(vm.referenceError)
    }

    @MainActor
    func testOnlyOneReferenceAtATimeAcrossCharactersAndSettings() async throws {
        let (vm, setting, character, provider, container) = try makeStudio()
        _ = container
        provider.gated = true
        vm.generateReferenceImage(for: character)
        try await waitUntil { provider.waiting == 1 }
        vm.generateReferenceImage(for: setting)
        XCTAssertEqual(vm.referenceSubjectID, character.id, "the setting does not start while a sheet generates")
        provider.release()
        try await waitUntil { !vm.isGeneratingReference }
        XCTAssertEqual(provider.prompts.count, 1)
        XCTAssertNil(setting.referenceImageData)
    }

    @MainActor
    func testFailureKeepsOldImageAndReportsItForTheSetting() async throws {
        let (vm, setting, _, provider, container) = try makeStudio()
        _ = container
        setting.referenceImageData = Data([1, 2, 3])
        provider.failure = DrawThingsError.invalidResponse
        vm.editingSetting = setting
        vm.showingSettingEditor = true
        vm.generateReferenceImage(for: setting)
        try await waitUntil { !vm.isGeneratingReference }
        XCTAssertEqual(setting.referenceImageData, Data([1, 2, 3]))
        XCTAssertEqual(vm.referenceError?.subjectID, setting.id)
        XCTAssertNil(vm.errorMessage, "the open Setting editor shows the error")

        vm.showingSettingEditor = false
        vm.generateReferenceImage(for: setting)
        try await waitUntil { !vm.isGeneratingReference }
        XCTAssertNotNil(vm.errorMessage, "with the editor closed the error is shown in the studio")
    }

    @MainActor
    func testDeletingTheProjectCancelsItsSettingReference() async throws {
        let (vm, setting, _, provider, container) = try makeStudio()
        _ = container
        provider.gated = true
        vm.generateReferenceImage(for: setting)
        try await waitUntil { provider.waiting == 1 }
        vm.deleteProject(try XCTUnwrap(vm.selectedProject))
        XCTAssertFalse(vm.isGeneratingReference)
        provider.release()
    }
}
