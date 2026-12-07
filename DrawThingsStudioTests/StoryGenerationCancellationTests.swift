import XCTest
import SwiftData
import AppKit
@testable import DrawThingsStudio

/// Fake provider whose generateImage cancels the calling task, then still returns an image
/// (as real clients do, since they ignore cancellation).
private final class CancellingProvider: DrawThingsProvider {
    var transport: DrawThingsTransport { .http }
    func checkConnection() async -> Bool { true }
    func generateImage(
        prompt: String, sourceImage: NSImage?, mask: NSImage?,
        config: DrawThingsGenerationConfig,
        onProgress: ((GenerationProgress) -> Void)?
    ) async throws -> [NSImage] {
        withUnsafeCurrentTask { $0?.cancel() }
        return [NSImage(size: NSSize(width: 8, height: 8))]
    }
    func fetchModels() async throws -> [DrawThingsModel] { [] }
    func fetchLoRAs() async throws -> [DrawThingsLoRA] { [] }
}

/// Fake provider whose generateImage suspends until the test releases it, then fails with
/// `failure` (so no image is written to disk). Records every call.
private final class GatedProvider: DrawThingsProvider {
    var transport: DrawThingsTransport { .http }
    var gated = true
    var calls = 0
    var onCall: (() -> Void)?
    private var gates: [CheckedContinuation<Void, Never>] = []
    var waiting: Int { gates.count }

    func checkConnection() async -> Bool { true }
    func generateImage(
        prompt: String, sourceImage: NSImage?, mask: NSImage?,
        config: DrawThingsGenerationConfig,
        onProgress: ((GenerationProgress) -> Void)?
    ) async throws -> [NSImage] {
        calls += 1
        onCall?()
        if gated { await withCheckedContinuation { gates.append($0) } }
        throw DrawThingsError.requestFailed(500, "fake failure")
    }
    func releaseFirst() { if !gates.isEmpty { gates.removeFirst().resume() } }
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

final class StoryGenerationCancellationTests: XCTestCase {
    func testCancelDuringGenerateSavesNoVariant() async throws {
        let container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(container)
        let project = StoryProject(name: "P", baseModelName: "m"); ctx.insert(project)
        let scene = StoryScene(title: "S"); ctx.insert(scene)

        let vm = StoryStudioViewModel()
        vm.setModelContext(ctx)
        vm.client = CancellingProvider()

        let task = Task { @MainActor in
            try await vm.generate(scene: scene, project: project, promptOverride: nil)
        }
        do {
            try await task.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            // expected
        }
        XCTAssertTrue(scene.variants.isEmpty)
        XCTAssertNil(vm.errorMessage)
    }

    @MainActor
    private func makeStudio(scenes count: Int, withVariants: Set<Int> = [])
        throws -> (StoryStudioViewModel, ModelContext, StoryProject, StoryChapter, [StoryScene], ModelContainer) {
        let container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(container)
        let project = StoryProject(name: "P", baseModelName: "m"); ctx.insert(project)
        let chapter = StoryChapter(title: "C", sortOrder: 0); ctx.insert(chapter)
        chapter.project = project
        var scenes: [StoryScene] = []
        for i in 0..<count {
            let scene = StoryScene(title: "S\(i)", sortOrder: i); ctx.insert(scene)
            scene.chapter = chapter
            if withVariants.contains(i) {
                let v = SceneVariant(prompt: "p", isSelected: true); ctx.insert(v)
                v.scene = scene
            }
            scenes.append(scene)
        }
        let vm = StoryStudioViewModel()
        vm.setModelContext(ctx)
        vm.selectedProject = project
        vm.selectedChapter = chapter
        return (vm, ctx, project, chapter, scenes, container)
    }

    @MainActor
    func testStaleCancelledRunDoesNotClearNewRunState() async throws {
        let (vm, _, _, _, scenes, container) = try makeStudio(scenes: 1)
        _ = container
        let provider = GatedProvider()
        vm.client = provider
        vm.selectedScene = scenes[0]

        vm.generateScene()                       // run A
        try await waitUntil { provider.waiting == 1 }
        vm.cancelGeneration()
        XCTAssertFalse(vm.isGenerating)
        XCTAssertNil(vm.errorMessage, "a user cancel is not an error")

        vm.generateScene()                       // run B
        try await waitUntil { provider.waiting == 2 }
        XCTAssertTrue(vm.isGenerating)

        provider.releaseFirst()                  // stale run A finishes (with an error) now
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(vm.isGenerating, "stale run must not clear the new run's state")
        XCTAssertNil(vm.errorMessage, "stale run must not write an error")

        provider.releaseFirst()                  // run B finishes with the fake failure
        try await waitUntil { !vm.isGenerating }
        XCTAssertEqual(vm.errorMessage, DrawThingsError.requestFailed(500, "fake failure").localizedDescription)
    }

    @MainActor
    func testBatchSkipsScenesWithVariantsAndReportsProgress() async throws {
        let (vm, _, _, chapter, _, container) = try makeStudio(scenes: 3, withVariants: [1])
        _ = container
        let provider = GatedProvider()
        provider.gated = false
        var seen: [String] = []
        provider.onCall = { [weak vm] in
            if let p = vm?.batchProgress { seen.append("\(p.done)/\(p.total)") }
        }
        vm.client = provider

        vm.generateChapter(chapter)
        XCTAssertEqual(vm.batchProgress?.total, 2)
        try await waitUntil { !vm.isGenerating }

        XCTAssertEqual(provider.calls, 2, "the scene with a variant is skipped")
        XCTAssertEqual(seen, ["0/2", "1/2"])
        XCTAssertNil(vm.batchProgress)
        XCTAssertEqual(vm.errorMessage?.hasPrefix("2 of 2 panels failed"), true)
    }

    @MainActor
    func testBatchSkipsSceneDeletedMidBatch() async throws {
        let (vm, ctx, _, chapter, scenes, container) = try makeStudio(scenes: 3)
        _ = container
        let provider = GatedProvider()
        provider.gated = false
        provider.onCall = {
            guard provider.calls == 1 else { return }
            chapter.scenes.removeAll { $0.id == scenes[1].id }
            ctx.delete(scenes[1])
        }
        vm.client = provider

        vm.generateChapter(chapter)
        try await waitUntil { !vm.isGenerating }
        XCTAssertEqual(provider.calls, 2, "the deleted scene is not generated")
    }

    @MainActor
    func testBatchWithNothingToGenerateShowsStatus() throws {
        let (vm, _, _, chapter, _, container) = try makeStudio(scenes: 2, withVariants: [0, 1])
        _ = container
        let provider = GatedProvider()
        vm.client = provider
        vm.generateChapter(chapter)
        XCTAssertFalse(vm.isGenerating)
        XCTAssertEqual(provider.calls, 0)
        XCTAssertEqual(vm.statusMessage, "All panels already generated")
        XCTAssertNil(vm.errorMessage)
    }

    @MainActor
    func testDebouncedSceneChangeSkippedForDeletedScene() async throws {
        let (vm, ctx, _, chapter, scenes, container) = try makeStudio(scenes: 1)
        _ = container
        var count = 0
        vm.onSceneChanged = { _ in count += 1 }
        vm.scheduleSceneContentChanged(scenes[0])
        chapter.scenes.removeAll { $0.id == scenes[0].id }
        ctx.delete(scenes[0])
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(count, 0)
    }

    /// The Comic tab must drop a chapter before it is deleted, not later when the view's
    /// selection observer runs.
    @MainActor
    func testDeleteChapterNotifiesBeforeDeleting() throws {
        let (vm, _, project, chapter, _, container) = try makeStudio(scenes: 1)
        _ = container
        var seen: [(UUID, Bool)] = []
        vm.onChapterWillBeDeleted = { ch in seen.append((ch.id, project.chapters.contains { $0.id == ch.id })) }
        vm.deleteChapter(chapter)
        XCTAssertEqual(seen.map(\.0), [chapter.id])
        XCTAssertEqual(seen.map(\.1), [true], "called while the chapter is still in its project")
        XCTAssertNil(vm.selectedChapter)
    }

    @MainActor
    func testDeleteProjectNotifiesBeforeDeleting() throws {
        let (vm, _, project, _, _, container) = try makeStudio(scenes: 1)
        _ = container
        var seen: [UUID] = []
        vm.onProjectWillBeDeleted = { p in
            seen.append(p.id)
            XCTAssertFalse(p.isDeleted)
        }
        vm.deleteProject(project)
        XCTAssertEqual(seen, [project.id])
        XCTAssertNil(vm.selectedProject)
    }

    @MainActor
    func testStatusMessageClearsOnSceneAndProjectSwitch() throws {
        let (vm, ctx, _, chapter, scenes, container) = try makeStudio(scenes: 2, withVariants: [0, 1])
        _ = container
        vm.client = GatedProvider()
        vm.selectScene(scenes[0])
        vm.generateChapter(chapter)
        XCTAssertEqual(vm.statusMessage, "All panels already generated")
        vm.selectScene(scenes[0])
        XCTAssertNotNil(vm.statusMessage, "re-selecting the same scene keeps the status")
        vm.selectScene(scenes[1])
        XCTAssertNil(vm.statusMessage, "switching scene clears the status")

        vm.generateChapter(chapter)
        XCTAssertNotNil(vm.statusMessage)
        let other = StoryProject(name: "Other"); ctx.insert(other)
        vm.selectProject(other)
        XCTAssertNil(vm.statusMessage, "switching project clears the status")
    }
}
