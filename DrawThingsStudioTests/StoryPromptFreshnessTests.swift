import XCTest
import SwiftData
import AppKit
@testable import DrawThingsStudio

/// Fake provider that records the prompts it is sent and fails, so nothing is written to disk.
private final class RecordingProvider: DrawThingsProvider {
    var transport: DrawThingsTransport { .http }
    var prompts: [String] = []
    func checkConnection() async -> Bool { true }
    func generateImage(
        prompt: String, sourceImage: NSImage?, mask: NSImage?,
        config: DrawThingsGenerationConfig,
        onProgress: ((GenerationProgress) -> Void)?
    ) async throws -> [NSImage] {
        prompts.append(prompt)
        throw DrawThingsError.requestFailed(500, "fake failure")
    }
    func fetchModels() async throws -> [DrawThingsModel] { [] }
    func fetchLoRAs() async throws -> [DrawThingsLoRA] { [] }
}

/// The scene prompt must follow project and character edits made after the scene was selected
/// (e.g. a new art style chosen in Project Settings).
final class StoryPromptFreshnessTests: XCTestCase {
    @MainActor
    private func makeStudio() throws
        -> (StoryStudioViewModel, StoryProject, StoryScene, RecordingProvider, ModelContainer) {
        let container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(container)
        let project = StoryProject(name: "P", artStyle: "Old style", baseModelName: "m"); ctx.insert(project)
        let chapter = StoryChapter(title: "C", sortOrder: 0); ctx.insert(chapter)
        chapter.project = project
        let scene = StoryScene(title: "S", sceneDescription: "a library", sortOrder: 0); ctx.insert(scene)
        scene.chapter = chapter
        let vm = StoryStudioViewModel()
        vm.setModelContext(ctx)
        vm.localModelFilenames = { ["m"] }
        let provider = RecordingProvider()
        vm.client = provider
        vm.selectProject(project)
        return (vm, project, scene, provider, container)
    }

    @MainActor
    private func waitUntilIdle(_ vm: StoryStudioViewModel) async throws {
        let deadline = Date().addingTimeInterval(5)
        while vm.isGenerating {
            if Date() > deadline { XCTFail("timed out waiting"); return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    @MainActor
    func testGenerateUsesArtStyleChangedAfterSelectingTheScene() async throws {
        let (vm, project, scene, provider, container) = try makeStudio()
        _ = container
        XCTAssertEqual(vm.selectedScene?.id, scene.id)

        project.artStyle = "New style"
        vm.generateScene()
        try await waitUntilIdle(vm)

        XCTAssertEqual(provider.prompts.count, 1)
        XCTAssertTrue(provider.prompts[0].hasPrefix("New style"), provider.prompts[0])
        XCTAssertFalse(provider.prompts[0].contains("Old style"))
        XCTAssertTrue(vm.assembledPromptPreview.contains("New style"), "preview shows the prompt that was sent")
    }

    @MainActor
    func testRefreshPromptPicksUpArtStyleChange() throws {
        let (vm, project, _, _, container) = try makeStudio()
        _ = container
        XCTAssertTrue(vm.assembledPromptPreview.contains("Old style"))

        project.artStyle = "New style"
        vm.updateAssembledPrompt()

        XCTAssertTrue(vm.assembledPromptPreview.contains("New style"))
        XCTAssertFalse(vm.assembledPromptPreview.contains("Old style"))
    }
}
