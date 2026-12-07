import XCTest
import AppKit
import SwiftData
@testable import DrawThingsStudio

/// Fake Draw Things connection for the local model list and the model checks.
private final class ModelListProvider: DrawThingsProvider {
    let transport: DrawThingsTransport
    var connected = true
    var models: [DrawThingsModel] = []
    var fetchError: Error?

    init(transport: DrawThingsTransport = .grpc, models: [String] = []) {
        self.transport = transport
        self.models = models.map { DrawThingsModel(filename: $0) }
    }

    func checkConnection() async -> Bool { connected }
    func generateImage(
        prompt: String, sourceImage: NSImage?, mask: NSImage?,
        config: DrawThingsGenerationConfig, onProgress: ((GenerationProgress) -> Void)?
    ) async throws -> [NSImage] { [] }
    func fetchModels() async throws -> [DrawThingsModel] {
        if let fetchError { throw fetchError }
        return models
    }
    func fetchLoRAs() async throws -> [DrawThingsLoRA] { [] }
}

@MainActor
final class AssetManagerLocalModelsTests: XCTestCase {
    private var manager: DrawThingsAssetManager { .shared }

    override func tearDown() async throws {
        // Leave the shared manager without a local list for the other tests.
        let offline = ModelListProvider()
        offline.connected = false
        await manager.fetchAssets(using: offline, endpoint: manager.currentEndpoint)
        try await super.tearDown()
    }

    private func load(_ filenames: [String]) async {
        await manager.fetchAssets(using: ModelListProvider(models: filenames), endpoint: manager.currentEndpoint)
    }

    func testSuccessfulFetchStoresTheLocalList() async {
        await load(["a.ckpt", "b.ckpt"])
        XCTAssertEqual(manager.localModelFilenames, ["a.ckpt", "b.ckpt"])
    }

    func testUnreachableDrawThingsClearsTheOldList() async {
        await load(["a.ckpt"])
        let offline = ModelListProvider()
        offline.connected = false
        await manager.fetchAssets(using: offline, endpoint: manager.currentEndpoint)
        XCTAssertEqual(manager.localModelFilenames, [])
    }

    func testFailedModelFetchClearsTheOldList() async {
        await load(["a.ckpt"])
        let failing = ModelListProvider()
        failing.fetchError = URLError(.timedOut)
        await manager.fetchAssets(using: failing, endpoint: manager.currentEndpoint)
        XCTAssertEqual(manager.localModelFilenames, [])
    }

    func testEmptyModelListClearsTheOldList() async {
        await load(["a.ckpt"])
        await load([])
        XCTAssertEqual(manager.localModelFilenames, [])
    }

    func testEndpointChangeDropsTheListFromTheOldEndpoint() async {
        let original = manager.currentEndpoint
        await load(["a.ckpt"])
        manager.endpointDidChange(to: original)
        XCTAssertEqual(manager.localModelFilenames, ["a.ckpt"], "same endpoint keeps the list")
        manager.endpointDidChange(to: "grpc://other-host:7859")
        XCTAssertEqual(manager.localModelFilenames, [])
        manager.endpointDidChange(to: original)
    }

    func testListFromAnOutdatedEndpointIsNotKept() async {
        await manager.fetchAssets(using: ModelListProvider(models: ["a.ckpt"]), endpoint: "grpc://old-host:7859")
        XCTAssertEqual(manager.localModelFilenames, [])
    }

    func testEndpointKeyUsesThePortOfTheTransport() {
        XCTAssertEqual(
            DrawThingsAssetManager.endpointKey(transport: "grpc", host: "h", httpPort: 7860, grpcPort: 7859),
            "grpc://h:7859"
        )
        XCTAssertEqual(
            DrawThingsAssetManager.endpointKey(transport: "http", host: "h", httpPort: 7860, grpcPort: 7859),
            "http://h:7860"
        )
        XCTAssertNotEqual(
            DrawThingsAssetManager.endpointKey(transport: "grpc", host: "h", httpPort: 7860, grpcPort: 7859),
            DrawThingsAssetManager.endpointKey(transport: "grpc", host: "other", httpPort: 7860, grpcPort: 7859)
        )
    }
}

@MainActor
final class StoryStudioModelCheckTests: XCTestCase {
    private func makeStudio(model: String, refiner: String?, transport: DrawThingsTransport)
        throws -> (StoryStudioViewModel, ModelContainer) {
        let container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(container)
        let project = StoryProject(name: "P", baseModelName: model, baseRefinerModel: refiner); ctx.insert(project)
        let chapter = StoryChapter(title: "C", sortOrder: 0); ctx.insert(chapter)
        chapter.project = project
        let scene = StoryScene(title: "S", sortOrder: 0); ctx.insert(scene)
        scene.chapter = chapter
        let vm = StoryStudioViewModel()
        vm.setModelContext(ctx)
        vm.selectedProject = project
        vm.selectedChapter = chapter
        vm.selectedScene = scene
        vm.client = ModelListProvider(transport: transport)
        vm.localModelFilenames = { ["local.ckpt"] }
        return (vm, container)
    }

    func testCloudRefinerBlocksGenerationOverGRPC() throws {
        let (vm, container) = try makeStudio(model: "local.ckpt", refiner: "flux-2-klein-9b-kv", transport: .grpc)
        _ = container
        vm.generateScene()
        XCTAssertFalse(vm.isGenerating)
        XCTAssertTrue(vm.errorMessage?.hasPrefix("The project refiner model “flux-2-klein-9b-kv”") == true,
                      vm.errorMessage ?? "nil")

        vm.errorMessage = nil
        vm.generateChapter(vm.selectedChapter!)
        XCTAssertFalse(vm.isGenerating)
        XCTAssertTrue(vm.errorMessage?.contains("refiner model") == true, vm.errorMessage ?? "nil")
    }

    func testRefinerIsNotCheckedOverHTTP() throws {
        let (vm, container) = try makeStudio(model: "local.ckpt", refiner: "flux-2-klein-9b-kv", transport: .http)
        _ = container
        vm.generateScene()
        XCTAssertTrue(vm.isGenerating)
        XCTAssertNil(vm.errorMessage)
        vm.cancelGeneration()
    }

    func testCloudProjectModelStillBlocks() throws {
        let (vm, container) = try makeStudio(model: "flux-2-klein-9b-kv", refiner: nil, transport: .http)
        _ = container
        vm.generateScene()
        XCTAssertFalse(vm.isGenerating)
        XCTAssertTrue(vm.errorMessage?.hasPrefix("The project model “flux-2-klein-9b-kv”") == true,
                      vm.errorMessage ?? "nil")
    }
}
