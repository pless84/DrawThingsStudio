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
}
