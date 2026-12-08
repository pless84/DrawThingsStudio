import XCTest
import SwiftData
import AppKit
@testable import DrawThingsStudio

/// Fake provider whose generateImage waits until the test releases it, then fails.
private final class GatedProvider: DrawThingsProvider {
    var transport: DrawThingsTransport { .http }
    private var gates: [CheckedContinuation<Void, Never>] = []
    var waiting: Int { gates.count }
    func checkConnection() async -> Bool { true }
    func generateImage(
        prompt: String, sourceImage: NSImage?, mask: NSImage?,
        config: DrawThingsGenerationConfig,
        onProgress: ((GenerationProgress) -> Void)?
    ) async throws -> [NSImage] {
        await withCheckedContinuation { gates.append($0) }
        throw DrawThingsError.requestFailed(500, "fake failure")
    }
    func releaseAll() { while !gates.isEmpty { gates.removeFirst().resume() } }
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

final class DeleteProjectTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeleteProjectTests-\(UUID().uuidString)/StoryStudioImages", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir.deletingLastPathComponent())
    }

    private func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

    // MARK: - Which files

    func testImageFilesIncludeSidecarsAndOnlyFilesInsideTheFolder() {
        let sibling = dir.deletingLastPathComponent().appendingPathComponent("StoryStudioImagesOld/x.png").path
        let files = StoryStudioViewModel.imageFiles(
            paths: [path("a.png"), "/tmp/elsewhere/b.png", path("../c.png"), sibling],
            directory: dir
        )
        let resolved = dir.resolvingSymlinksInPath()
        XCTAssertEqual(files.map(\.lastPathComponent), ["a.png", "a.json"])
        XCTAssertTrue(files.allSatisfy { $0.deletingLastPathComponent().path == resolved.path })
    }

    // MARK: - deleteProject

    @MainActor
    private func makeContext() throws -> (ModelContext, ModelContainer) {
        let container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return (ModelContext(container), container)
    }

    @MainActor
    @discardableResult
    private func addProject(_ name: String, to ctx: ModelContext, imagePaths: [String?]) -> StoryProject {
        let project = StoryProject(name: name, baseModelName: "m"); ctx.insert(project)
        let chapter = StoryChapter(title: "C", sortOrder: 0); ctx.insert(chapter)
        chapter.project = project
        let scene = StoryScene(title: "S", sortOrder: 0); ctx.insert(scene)
        scene.chapter = chapter
        for p in imagePaths {
            let v = SceneVariant(prompt: "p", imagePath: p); ctx.insert(v)
            v.scene = scene
        }
        let character = StoryCharacter(name: "Mia"); ctx.insert(character)
        character.project = project
        return project
    }

    @MainActor
    private func makeVM(_ ctx: ModelContext, removed: @escaping ([URL]) -> Void) -> StoryStudioViewModel {
        let vm = StoryStudioViewModel()
        vm.setModelContext(ctx)
        vm.storyImagesDirectory = { [dir] in dir! }
        vm.removeFiles = removed
        vm.localModelFilenames = { ["m"] }
        return vm
    }

    @MainActor
    func testDeleteRemovesRecordsAndTheProjectsImages() throws {
        let (ctx, container) = try makeContext()
        _ = container
        let project = addProject("P", to: ctx, imagePaths: [path("a.png"), path("b.png"), nil])
        addProject("Other", to: ctx, imagePaths: [path("other.png")])
        var removed: [URL] = []
        let vm = makeVM(ctx) { removed += $0 }
        vm.selectProject(project)
        var hooked: UUID?
        vm.onProjectWillBeDeleted = { hooked = $0.id }

        vm.deleteProject(project)
        try ctx.save()

        XCTAssertEqual(Set(removed.map(\.lastPathComponent)), ["a.png", "a.json", "b.png", "b.json"])
        XCTAssertEqual(hooked, project.id)
        XCTAssertNil(vm.selectedProject)
        XCTAssertNil(vm.selectedChapter)
        XCTAssertNil(vm.selectedScene)
        let projects = try ctx.fetch(FetchDescriptor<StoryProject>())
        XCTAssertEqual(projects.map(\.name), ["Other"])
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<StoryChapter>()).count, 1)
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<StoryScene>()).count, 1)
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<SceneVariant>()).map(\.imagePath), [path("other.png")])
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<StoryCharacter>()).count, 1)
    }

    @MainActor
    func testImageUsedByAnotherProjectIsKept() throws {
        let (ctx, container) = try makeContext()
        _ = container
        let project = addProject("P", to: ctx, imagePaths: [path("shared.png"), path("own.png")])
        addProject("Restored copy", to: ctx, imagePaths: [path("shared.png")])
        var removed: [URL] = []
        let vm = makeVM(ctx) { removed += $0 }

        vm.deleteProject(project)

        XCTAssertEqual(Set(removed.map(\.lastPathComponent)), ["own.png", "own.json"])
    }

    @MainActor
    func testDeletingAnotherProjectKeepsTheSelection() throws {
        let (ctx, container) = try makeContext()
        _ = container
        let open = addProject("Open", to: ctx, imagePaths: [])
        let other = addProject("Other", to: ctx, imagePaths: [])
        let vm = makeVM(ctx) { _ in }
        vm.selectProject(open)

        vm.deleteProject(other)

        XCTAssertEqual(vm.selectedProject?.id, open.id)
        XCTAssertNotNil(vm.selectedScene)
    }

    @MainActor
    func testDeleteCancelsTheProjectsGeneration() async throws {
        let (ctx, container) = try makeContext()
        _ = container
        let project = addProject("P", to: ctx, imagePaths: [])
        let vm = makeVM(ctx) { _ in }
        let provider = GatedProvider()
        vm.client = provider
        vm.selectProject(project)
        vm.generateScene()
        try await waitUntil { provider.waiting == 1 }

        vm.deleteProject(project)

        XCTAssertFalse(vm.isGenerating)
        provider.releaseAll()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(vm.isGenerating)
        XCTAssertNil(vm.errorMessage, "the cancelled run's late failure is ignored")
    }

    @MainActor
    func testDeletingAnotherProjectKeepsTheRunningGeneration() async throws {
        let (ctx, container) = try makeContext()
        _ = container
        let open = addProject("Open", to: ctx, imagePaths: [])
        let other = addProject("Other", to: ctx, imagePaths: [])
        let vm = makeVM(ctx) { _ in }
        let provider = GatedProvider()
        vm.client = provider
        vm.selectProject(open)
        vm.generateScene()
        try await waitUntil { provider.waiting == 1 }

        vm.deleteProject(other)

        XCTAssertTrue(vm.isGenerating)
        provider.releaseAll()
        try await waitUntil { !vm.isGenerating }
    }

    @MainActor
    func testDefaultRemoverDeletesTheFilesFromDisk() async throws {
        let (ctx, container) = try makeContext()
        _ = container
        for name in ["a.png", "a.json", "keep.png"] {
            try Data([1]).write(to: dir.appendingPathComponent(name))
        }
        let project = addProject("P", to: ctx, imagePaths: [path("a.png")])
        let vm = StoryStudioViewModel()
        vm.setModelContext(ctx)
        vm.storyImagesDirectory = { [dir] in dir! }

        vm.deleteProject(project)

        let fm = FileManager.default
        try await waitUntil { !fm.fileExists(atPath: self.path("a.png")) && !fm.fileExists(atPath: self.path("a.json")) }
        XCTAssertTrue(fm.fileExists(atPath: path("keep.png")))
    }

    // MARK: - Confirmation text

    @MainActor
    func testConfirmationMessageCountsWhatGoes() throws {
        let (ctx, container) = try makeContext()
        _ = container
        let project = addProject("Moon", to: ctx, imagePaths: [path("a.png"), path("b.png")])
        XCTAssertEqual(
            StoryStudioViewModel.deleteConfirmationMessage(for: project),
            "\"Moon\" will be deleted with its 1 chapter, 1 scene, 1 character, 0 settings, "
            + "comic pages and 2 generated images (removed from disk). This can't be undone."
        )
    }
}
